import CryptoKit
import XCTest
import Observation
@testable import TheTin

// MARK: - Fakes

/// The Worker, in memory: what `workers/tin-backup/src/sync.ts` does, minus auth and quotas
/// (those are pinned by the Worker's own tests). Shared by several "devices".
@MainActor
final class FakeSyncServer {
    var objects: [String: (blob: Data, etag: String)] = [:]
    private var n = 0
    /// Next put is stored but reported as a network failure: the lost-response case.
    var loseNextPutResponse = false
    var puts = 0

    func put(_ name: String, _ blob: Data) throws {
        if name.hasPrefix("seg/"), objects[name] != nil { throw SyncTransportError.exists }
        n += 1; puts += 1
        objects[name] = (blob, "e\(n)")
        if loseNextPutResponse { loseNextPutResponse = false; throw URLError(.networkConnectionLost) }
    }
}

@MainActor
struct FakeSyncTransport: SyncTransport {
    let server: FakeSyncServer
    func list() async throws -> [SyncRemoteObject] {
        server.objects.map { SyncRemoteObject(name: $0.key, size: $0.value.blob.count, etag: $0.value.etag) }
    }
    func get(_ name: String) async throws -> Data {
        guard let o = server.objects[name] else { throw SyncTransportError.notFound }
        return o.blob
    }
    func put(_ name: String, _ blob: Data) async throws { try server.put(name, blob) }
    func delete(_ name: String) async throws { server.objects[name] = nil }
    func deleteSpace() async throws { server.objects = [:] }
}

/// A tin as a flat `kind/id → value` map. `duringRun` fires on the second read of a run (the
/// re-check before applying), to simulate an edit landing mid-sync.
@MainActor
final class FakeSyncLocal: SyncLocal {
    var data: [String: String] = [:]
    var writes = 0
    /// Fires just before the read the engine does right before applying (its second read of a
    /// run), to simulate an edit landing mid-sync.
    var duringRun: (() -> Void)? { didSet { readsSinceArmed = 0 } }
    private var readsSinceArmed = 0
    func read() async -> [String: String] {
        readsSinceArmed += 1
        if readsSinceArmed == 2, let hook = duringRun { duringRun = nil; hook() }
        return data
    }
    func write(_ live: [SyncKind: [String: String]]) async throws {
        writes += 1
        data = [:]
        for (kind, values) in live { for (id, v) in values { data["\(kind.rawValue)/\(id)"] = v } }
    }
}

// MARK: - Crypto and recovery code

final class SyncCryptoTests: XCTestCase {
    let root = Data((0..<32).map { UInt8($0) })

    func testDerivationIsDeterministicAndSeparatesSubkeys() {
        let a = SyncCrypto.derive(root: root), b = SyncCrypto.derive(root: root)
        XCTAssertEqual(a.space, b.space)
        XCTAssertEqual(a.auth, b.auth)
        XCTAssertEqual(a.space.count, 43)
        XCTAssertEqual(a.auth.count, 43)
        XCTAssertNotEqual(a.space, a.auth)
        let enc = a.enc.withUnsafeBytes { Base64URL.encode(Data($0)) }
        XCTAssertNotEqual(enc, a.space)
        XCTAssertNotEqual(enc, a.auth)
        XCTAssertNotEqual(SyncCrypto.derive(root: Data(repeating: 9, count: 32)).space, a.space)
    }

    func testSealOpensOnlyUnderTheSameNameAndKey() throws {
        let keys = SyncCrypto.derive(root: root)
        let plain = Data("{\"cardId\":\"base1-4\"}".utf8)
        let blob = try SyncCrypto.seal(plain, name: "seg/AAAAAAAAAAAAAAAAAAAAAA/0000000001", keys: keys)
        XCTAssertEqual(blob.first, 0x01)
        XCTAssertNil(blob.range(of: Data("base1-4".utf8)), "ciphertext must not contain the card id")
        XCTAssertEqual(try SyncCrypto.open(blob, name: "seg/AAAAAAAAAAAAAAAAAAAAAA/0000000001", keys: keys), plain)
        // Moved to another slot by the server → the tag fails.
        XCTAssertThrowsError(try SyncCrypto.open(blob, name: "seg/AAAAAAAAAAAAAAAAAAAAAA/0000000002", keys: keys))
        XCTAssertThrowsError(try SyncCrypto.open(blob, name: "seg/AAAAAAAAAAAAAAAAAAAAAA/0000000001",
                                                 keys: SyncCrypto.derive(root: Data(repeating: 1, count: 32))))
        var future = blob; future[0] = 0x02
        XCTAssertThrowsError(try SyncCrypto.open(future, name: "x", keys: keys)) {
            XCTAssertEqual($0 as? SyncCrypto.SyncCryptoError, .unknownFormat)
        }
    }

    func testRecoveryCodeRoundTripsAndForgivesHandCopying() {
        let code = RecoveryCode.encode(root: root)
        XCTAssertEqual(code.split(separator: "-").count, 11)
        XCTAssertEqual(code.replacingOccurrences(of: "-", with: "").count, RecoveryCode.symbolCount)
        XCTAssertEqual(RecoveryCode.decode(code), root)
        // Lowercase, spaces instead of dashes, and the classic misreadings all still decode.
        let sloppy = code.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
        XCTAssertEqual(RecoveryCode.decode(sloppy), root)
        for _ in 0..<20 {
            let r = SyncCrypto.newRootKey()
            XCTAssertEqual(RecoveryCode.decode(RecoveryCode.encode(root: r)), r)
        }
    }

    func testRecoveryCodeRejectsTyposAndWrongLengths() {
        var chars = Array(RecoveryCode.encode(root: root))
        chars[3] = chars[3] == "A" ? "B" : "A"
        XCTAssertNil(RecoveryCode.decode(String(chars)), "a single-symbol typo must fail the checksum")
        XCTAssertNil(RecoveryCode.decode(String(RecoveryCode.encode(root: root).dropLast())))
        XCTAssertNil(RecoveryCode.decode(RecoveryCode.encode(root: root) + "0"))
        XCTAssertNil(RecoveryCode.decode(String(repeating: "U", count: 55)), "U is not in the alphabet")
        XCTAssertNil(RecoveryCode.decode(""))
    }
}

// MARK: - Merge

final class SyncMergeTests: XCTestCase {
    func rec(_ id: String, t: Int64, c: Int = 0, d: String = "A", v: String? = "{}", del: Bool? = nil) -> SyncRecord {
        SyncRecord(k: .entry, id: id, clk: SyncClock(t: t, c: c, d: d), del: del, v: del == true ? nil : v)
    }

    func testLastWriterWinsAndIsOrderIndependent() {
        let recs = [rec("x", t: 1, v: "a"), rec("x", t: 3, v: "c"), rec("x", t: 2, v: "b"),
                    rec("y", t: 5, d: "A", v: "p"), rec("y", t: 5, d: "B", v: "q"),
                    rec("z", t: 1), rec("z", t: 2, del: true)]
        var forward = SyncMerge(), backward = SyncMerge(), twice = SyncMerge()
        recs.forEach { forward.fold($0) }
        recs.reversed().forEach { backward.fold($0) }
        (recs + recs).forEach { twice.fold($0) }
        XCTAssertEqual(forward.records, backward.records)
        XCTAssertEqual(forward.records, twice.records)
        XCTAssertEqual(forward.live()[.entry], ["x": "c", "y": "q"])   // z deleted; y tie → device B
    }

    func testHLCNeverGoesBackwardsAndOutranksWhatItObserved() {
        var hlc = SyncHLC()
        let a = hlc.tick(device: "A", nowMs: 100)
        let b = hlc.tick(device: "A", nowMs: 90)      // wall clock stepped back
        XCTAssertLessThan(a, b)
        hlc.observe(SyncClock(t: 500, c: 4, d: "B"))   // another device is ahead
        let c = hlc.tick(device: "A", nowMs: 200)
        XCTAssertGreaterThan(c, SyncClock(t: 500, c: 4, d: "B"))
    }

    func testDocumentRoundTripsAndIsCanonical() throws {
        let doc = SyncDocument(kind: "seg", dev: "D", seq: 1, recs: [rec("x", t: 1), rec("y", t: 2, del: true)])
        XCTAssertEqual(try SyncDocument.decode(doc.encoded()), doc)
        XCTAssertEqual(try doc.encoded(), try doc.encoded())
        let json = String(data: try doc.encoded().gunzipped(), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"del\":null"), "tombstone flag is omitted on live records")
    }
}

// MARK: - Engine: two devices, one server

@MainActor
final class SyncEngineTests: XCTestCase {
    let keys = SyncCrypto.derive(root: Data(repeating: 7, count: 32))
    var server: FakeSyncServer!
    var clock: Int64 = 1_000

    override func setUp() async throws { server = FakeSyncServer(); clock = 1_000 }

    func device(_ id: String, _ local: FakeSyncLocal, compactAfter: Int = 20) -> SyncEngine {
        SyncEngine(state: SyncState(device: String(repeating: id, count: 22)), keys: keys,
                   transport: FakeSyncTransport(server: server), local: local, compactAfter: compactAfter,
                   nowMs: { [unowned self] in self.clock += 1; return self.clock })
    }

    func testAnAddReachesTheOtherDeviceAndNothingEchoesBack() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "{\"q\":1}", "want/base1-4": "{}"]
        let da = device("A", a), db = device("B", b)
        var r = try await da.run()
        XCTAssertEqual(r.uploaded, 2)
        r = try await db.run()
        XCTAssertEqual(b.data, a.data)
        XCTAssertEqual(r.received, 2)
        XCTAssertEqual(r.uploaded, 0, "applying remote changes must not produce local ones")
        r = try await da.run()
        XCTAssertEqual(r.uploaded, 0)
        XCTAssertFalse(r.appliedLocally)
        XCTAssertEqual(server.puts, 1)
    }

    func testADeleteTravelsAsATombstone() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "x", "entry/2": "y"]
        let da = device("A", a), db = device("B", b)
        try await da.run(); try await db.run()
        b.data["entry/1"] = nil
        try await db.run()
        try await da.run()
        XCTAssertEqual(a.data, ["entry/2": "y"])
        XCTAssertEqual(da.state.records["entry/1"]?.isDeleted, true)
    }

    func testConcurrentEditsConvergeOnTheLaterOne() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "v0"]
        let da = device("A", a), db = device("B", b)
        try await da.run(); try await db.run()
        a.data["entry/1"] = "from A"
        b.data["entry/1"] = "from B"
        try await da.run()          // A's edit stamped first
        try await db.run()          // B's later stamp wins, B keeps its own
        try await da.run()
        XCTAssertEqual(a.data, ["entry/1": "from B"])
        XCTAssertEqual(b.data, ["entry/1": "from B"])
    }

    func testEditAfterSeeingAChangeOutranksItEvenWithASlowClock() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        b.data = ["entry/1": "v0"]
        let da = device("A", a)
        let db = SyncEngine(state: SyncState(device: String(repeating: "B", count: 22)), keys: keys,
                            transport: FakeSyncTransport(server: server), local: b,
                            nowMs: { 10_000_000 })   // B's clock is far ahead
        try await db.run(); try await da.run()
        a.data["entry/1"] = "A edited after seeing B"   // A's wall clock is behind B's stamp
        try await da.run(); try await db.run()
        XCTAssertEqual(b.data["entry/1"], "A edited after seeing B")
    }

    func testJoiningWithExistingDataMergesRatherThanReplaces() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "a1", "goal/sv1": "{}"]
        b.data = ["entry/2": "b2"]
        let da = device("A", a), db = device("B", b)
        try await da.run(); try await db.run(); try await da.run()
        let expected = ["entry/1": "a1", "entry/2": "b2", "goal/sv1": "{}"]
        XCTAssertEqual(a.data, expected)
        XCTAssertEqual(b.data, expected)
    }

    func testALocalEditDuringTheRunDefersTheApplyAndLosesNothing() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "remote"]
        try await device("A", a).run()
        let db = device("B", b)
        b.data = ["entry/9": "mine"]
        b.duringRun = { b.data["entry/10"] = "typed while syncing" }
        let r = try await db.run()
        XCTAssertTrue(r.deferred)
        XCTAssertEqual(b.writes, 0)
        XCTAssertEqual(b.data["entry/10"], "typed while syncing")
        try await db.run()
        XCTAssertEqual(b.data, ["entry/1": "remote", "entry/9": "mine", "entry/10": "typed while syncing"])
        try await device("A", a).run()
    }

    func testALostUploadResponseNeverDropsLaterEdits() async throws {
        let a = FakeSyncLocal(), b = FakeSyncLocal()
        a.data = ["entry/1": "x"]
        let da = device("A", a)
        server.loseNextPutResponse = true
        do { try await da.run(); XCTFail("expected the network error") } catch {}
        XCTAssertEqual(server.objects.count, 1, "the server did store it")
        a.data["entry/2"] = "y"     // edited before the retry
        let r = try await da.run()  // seq 1 → 409 → seq 2 carries both
        XCTAssertEqual(r.uploaded, 2)
        XCTAssertEqual(server.objects.count, 2)
        try await device("B", b).run()
        XCTAssertEqual(b.data, ["entry/1": "x", "entry/2": "y"])
    }

    func testCompactionLeavesOneSnapshotThatANewDeviceCanStartFrom() async throws {
        let a = FakeSyncLocal()
        let da = device("A", a, compactAfter: 3)
        for i in 1...3 { a.data["entry/\(i)"] = "v\(i)"; try await da.run() }
        a.data["entry/1"] = nil; try await da.run()
        let names = server.objects.keys.sorted()
        XCTAssertEqual(names.filter { $0.hasPrefix("snap/") }.count, 1)
        XCTAssertEqual(names.filter { $0.hasPrefix("seg/") }.count, 1, "only the post-snapshot segment remains")
        let c = FakeSyncLocal()
        try await device("C", c).run()
        XCTAssertEqual(c.data, ["entry/2": "v2", "entry/3": "v3"])
    }

    func testTheServerHoldsNothingReadable() async throws {
        let a = FakeSyncLocal()
        a.data = ["entry/charizard-uuid": "{\"cardId\":\"base1-4\",\"pricePaid\":420}"]
        try await device("A", a).run()
        for (name, obj) in server.objects {
            XCTAssertFalse(name.contains("charizard"))
            XCTAssertNil(obj.blob.range(of: Data("base1-4".utf8)))
            XCTAssertNil(obj.blob.range(of: Data("charizard".utf8)))
        }
    }

    func testAnUndecryptableObjectFailsTheRunAndIsRetried() async throws {
        server.objects["seg/\(String(repeating: "Z", count: 22))/0000000001"] = (Data([1] + Array(repeating: 0, count: 40)), "bad")
        let a = FakeSyncLocal(); a.data = ["entry/1": "x"]
        let da = device("A", a)
        do { try await da.run(); XCTFail("expected a decrypt failure") } catch {}
        XCTAssertNil(da.state.seen["seg/\(String(repeating: "Z", count: 22))/0000000001"], "not marked seen")
        XCTAssertEqual(da.state.pending.count, 1, "the local change is kept for the next run")
    }
}

// MARK: - The real local adapter over the repositories

@MainActor
final class RepositorySyncLocalTests: XCTestCase {
    func entry(_ id: String, card: String, at: TimeInterval) -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: "", qty: 1, condition: "nm", grade: nil, pricePaid: 3.5,
                        acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: at))
    }

    func testReadWriteRoundTripsEveryKindAndKeepsLocalOrder() async throws {
        let repo = InMemoryCollectionRepository(), wants = InMemoryWantsRepository()
        let goalsURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let goals = SetGoalsModel(paths: SetGoalPaths(fileURL: goalsURL))
        let local = RepositorySyncLocal(collection: repo, wants: wants, setGoals: goals, uid: "u")
        try await repo.replaceAll(groups: [CardGroup(id: "g", name: "Binder", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 1))],
                                  entries: [entry("b", card: "base1-2", at: 50), entry("a", card: "base1-4", at: 10)],
                                  sealed: [])
        try await wants.save(uid: "u", entries: ["sv1-1": WantEntry(priority: .grail, targetUsd: 12, addedAt: Date(timeIntervalSince1970: 5))])
        goals.replaceAll(["sv1"])

        let flat = await local.read()
        XCTAssertEqual(Set(flat.keys), ["group/g", "entry/a", "entry/b", "want/sv1-1", "goal/sv1"])

        // Apply a merged state that adds an entry and edits one, as if from another device.
        var live: [SyncKind: [String: String]] = [:]
        for (key, v) in flat {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            live[SyncKind(rawValue: parts[0])!, default: [:]][parts[1]] = v
        }
        var edited = entry("a", card: "base1-4", at: 10); edited.qty = 3
        live[.entry]!["a"] = SyncCodec.string(edited)
        live[.entry]!["c"] = SyncCodec.string(entry("c", card: "base1-6", at: 1))
        try await local.write(live)

        XCTAssertEqual(repo.entries.map(\.id), ["b", "a", "c"], "existing order kept, arrivals appended")
        XCTAssertEqual(repo.entries.first { $0.id == "a" }?.qty, 3)
        XCTAssertEqual(wants.stored["sv1-1"]?.priority, .grail)
        XCTAssertEqual(goals.setIds, ["sv1"])
        // Values are canonical: reading back gives the same strings that were written.
        let again = await local.read()
        XCTAssertEqual(again["entry/a"], live[.entry]!["a"])
    }

    func testAValueThisBuildCannotDecodeKeepsTheLocalCopy() async throws {
        let repo = InMemoryCollectionRepository(), wants = InMemoryWantsRepository()
        let local = RepositorySyncLocal(collection: repo, wants: wants, setGoals: nil, uid: "u")
        try await repo.replaceAll(groups: [], entries: [entry("a", card: "base1-4", at: 10)], sealed: [])
        try await local.write([.entry: ["a": "{\"not\":\"an entry\"}"]])
        XCTAssertEqual(repo.entries.map(\.cardId), ["base1-4"])
    }

    func testTwoRealTinsConvergeThroughTheEngine() async throws {
        let server = FakeSyncServer()
        let keys = SyncCrypto.derive(root: Data(repeating: 3, count: 32))
        func tin() -> (InMemoryCollectionRepository, InMemoryWantsRepository, SyncEngine, String) {
            let repo = InMemoryCollectionRepository(), wants = InMemoryWantsRepository()
            let dev = SyncState.fresh()
            let engine = SyncEngine(state: dev, keys: keys, transport: FakeSyncTransport(server: server),
                                    local: RepositorySyncLocal(collection: repo, wants: wants, setGoals: nil, uid: "u"))
            return (repo, wants, engine, dev.device)
        }
        let (repoA, wantsA, a, _) = tin()
        let (repoB, wantsB, b, _) = tin()
        try await repoA.addEntry(entry("1", card: "base1-4", at: 1))
        try await wantsA.save(uid: "u", entries: ["base1-2": WantEntry(addedAt: Date(timeIntervalSince1970: 2))])
        try await a.run(); try await b.run()
        XCTAssertEqual(repoB.entries.map(\.cardId), ["base1-4"])
        XCTAssertEqual(Set(wantsB.stored.keys), ["base1-2"])
        try await repoB.deleteEntry(id: "1")
        try await b.run(); try await a.run()
        XCTAssertTrue(repoA.entries.isEmpty)
    }
}

// MARK: - Service

@MainActor
final class SyncServiceTests: XCTestCase {
    func testEnableJoinAndTurnOffWithCloudDeletion() async throws {
        let server = FakeSyncServer()
        let stateURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("state.json")
        let localA = FakeSyncLocal(); localA.data = ["entry/1": "x"]
        let keysA = InMemorySyncKeyStore()
        let a = SyncService(keyStore: keysA, local: { localA }, transport: { _ in FakeSyncTransport(server: server) },
                            stateURL: stateURL)
        XCTAssertEqual(a.status, .off)
        let code = a.enable()
        XCTAssertNotNil(RecoveryCode.decode(code))
        await a.syncNow()
        guard case .idle(let at) = a.status else { return XCTFail("\(a.status)") }
        XCTAssertNotNil(at)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.path))

        let localB = FakeSyncLocal()
        let b = SyncService(keyStore: InMemorySyncKeyStore(), local: { localB },
                            transport: { _ in FakeSyncTransport(server: server) },
                            stateURL: stateURL.deletingLastPathComponent().appendingPathComponent("b.json"))
        XCTAssertFalse(b.join(code: "not a code"))
        XCTAssertFalse(b.isOn)
        XCTAssertTrue(b.join(code: code))
        await b.syncNow()
        XCTAssertEqual(localB.data, ["entry/1": "x"])

        try await a.turnOff(deleteCloudData: true)
        XCTAssertTrue(server.objects.isEmpty)
        XCTAssertNil(keysA.root)
        XCTAssertEqual(a.status, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    func testFailuresBecomeAStatusNotACrash() async {
        struct Down: SyncTransport {
            func list() async throws -> [SyncRemoteObject] { throw SyncTransportError.status(503) }
            func get(_ name: String) async throws -> Data { Data() }
            func put(_ name: String, _ blob: Data) async throws {}
            func delete(_ name: String) async throws {}
            func deleteSpace() async throws {}
        }
        let s = SyncService(keyStore: InMemorySyncKeyStore(Data(repeating: 1, count: 32)), local: { FakeSyncLocal() },
                            transport: { _ in Down() },
                            stateURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await s.syncNow()
        XCTAssertEqual(s.status, .failed("Sync isn't available yet."))
    }
    // TestFlight 57: Settings drew "Turn On Sync" from `isOn`, a keychain read SwiftUI couldn't
    // observe, so after turning sync on the row stayed and a second tap replaced the key.
    private func observedChange(of service: SyncService, _ change: () async throws -> Void) async rethrows -> Bool {
        var fired = false
        withObservationTracking { _ = service.isOn } onChange: { fired = true }
        try await change()
        return fired
    }

    private func makeService(_ keys: InMemorySyncKeyStore) -> SyncService {
        SyncService(keyStore: keys, local: { FakeSyncLocal() },
                    transport: { _ in FakeSyncTransport(server: FakeSyncServer()) },
                    stateURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    func testIsOnIsObservedThroughEnableJoinAndTurnOff() async throws {
        let s = makeService(InMemorySyncKeyStore())
        XCTAssertFalse(s.isOn)
        let enabled = await observedChange(of: s) { _ = s.enable() }
        XCTAssertTrue(enabled, "enable() must tell observers isOn changed")
        XCTAssertTrue(s.isOn)

        let off = try await observedChange(of: s) { try await s.turnOff(deleteCloudData: false) }
        XCTAssertTrue(off, "turnOff must tell observers isOn changed")
        XCTAssertFalse(s.isOn)

        let code = RecoveryCode.encode(root: SyncCrypto.newRootKey())
        let joined = await observedChange(of: s) { XCTAssertTrue(s.join(code: code)) }
        XCTAssertTrue(joined, "join must tell observers isOn changed")
        XCTAssertTrue(s.isOn)
    }

    func testIsOnStartsTrueWhenAKeyIsAlreadyStored() {
        XCTAssertTrue(makeService(InMemorySyncKeyStore(Data(repeating: 1, count: 32))).isOn)
    }

    func testEnablingTwiceKeepsTheFirstKeyAndCode() {
        let keys = InMemorySyncKeyStore()
        let s = makeService(keys)
        let first = s.enable()
        let root = keys.root
        let second = s.enable()
        XCTAssertEqual(second, first, "a second enable() must not replace the key behind the shown code")
        XCTAssertEqual(keys.root, root)
    }

    /// The key is ONE keychain item shared by every device on the person's Apple account. Turning
    /// sync off on a phone used to delete it, which turned it off on the iPad too.
    func testTurningSyncOffHereLeavesTheOtherDevicesSyncing() async throws {
        let server = FakeSyncServer(), shared = InMemorySyncKeyStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func device(_ name: String, _ local: FakeSyncLocal) -> SyncService {
            SyncService(keyStore: shared, local: { local }, transport: { _ in FakeSyncTransport(server: server) },
                        stateURL: dir.appendingPathComponent("\(name).json"))
        }
        let phoneTin = FakeSyncLocal(), padTin = FakeSyncLocal()
        phoneTin.data = ["entry/1": "x"]
        let phone = device("phone", phoneTin)
        _ = phone.enable()
        await phone.syncNow()
        let root = shared.root

        try await phone.turnOff(deleteCloudData: false)
        XCTAssertFalse(phone.isOn)
        XCTAssertEqual(shared.root, root, "the other devices sync with this same key")
        XCTAssertFalse(server.objects.isEmpty)

        let pad = device("pad", padTin)
        XCTAssertTrue(pad.isOn)
        await pad.syncNow()
        XCTAssertEqual(padTin.data, ["entry/1": "x"])

        // Still off on the phone after a relaunch, and nothing it does reaches the server.
        let relaunched = device("phone", phoneTin)
        XCTAssertFalse(relaunched.isOn)
        phoneTin.data["entry/2"] = "y"
        await relaunched.syncNow()
        await pad.syncNow()
        XCTAssertEqual(padTin.data, ["entry/1": "x"])

        // Turning it on again joins the same sync, under the same code, with both tins merged.
        let code = relaunched.enable()
        XCTAssertEqual(code, RecoveryCode.encode(root: try XCTUnwrap(root)))
        await relaunched.syncNow()
        await pad.syncNow()
        XCTAssertEqual(padTin.data, ["entry/1": "x", "entry/2": "y"])
        XCTAssertTrue(device("phone", phoneTin).isOn)
    }
}
