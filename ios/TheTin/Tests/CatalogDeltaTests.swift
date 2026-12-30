import XCTest
import CryptoKit
import GRDB
import Gzip
@testable import TheTin

/// The delta files here (`catalog-delta-1-2`, `-2-3`) were built by the server's own code from the
/// catalog fixture (`functions/scripts/build-delta-fixture.ts`), so these tests hold the Swift
/// applier to what the server really sends.
final class CatalogDeltaTests: XCTestCase {
    private var dir: URL!
    private var paths: CatalogPaths!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = CatalogPaths(directory: dir)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: - Which way to update

    private func link(_ from: Int, _ to: Int, _ size: Int = 10) -> CatalogDelta {
        CatalogDelta(from: from, to: to, path: "average-d\(from)-\(to).sqlite.gz", sha256: "", sizeBytes: size)
    }

    func testChainWalksEveryMissedNight() {
        let all = [link(4, 5), link(5, 6), link(6, 7)]
        XCTAssertEqual(CatalogDelta.chain(all, from: 5, to: 7, fullSize: 100), [link(5, 6), link(6, 7)])
        XCTAssertEqual(CatalogDelta.chain(all, from: 6, to: 7, fullSize: 100), [link(6, 7)])
    }

    func testChainIsNilWhenTheFullFileIsTheWay() {
        let all = [link(4, 5), link(5, 6), link(6, 7)]
        XCTAssertNil(CatalogDelta.chain(all, from: 3, to: 7, fullSize: 100), "away longer than the list reaches")
        XCTAssertNil(CatalogDelta.chain([link(4, 5), link(6, 7)], from: 4, to: 7, fullSize: 100), "a missing night")
        XCTAssertNil(CatalogDelta.chain(all, from: 4, to: 7, fullSize: 59), "over half the full download")
        XCTAssertNotNil(CatalogDelta.chain(all, from: 4, to: 7, fullSize: 60))
        XCTAssertNil(CatalogDelta.chain(all, from: 7, to: 7, fullSize: 100), "a tier switch at the same version")
        XCTAssertNil(CatalogDelta.chain([link(5, 5), link(5, 4)], from: 5, to: 7, fullSize: 100), "a list that loops")
        XCTAssertNil(CatalogDelta.chain([], from: 6, to: 7, fullSize: 100))
    }

    // MARK: - Applying

    private func fixtureDelta(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "sqlite"))
    }

    private func baseCatalog(version: Int = 1) throws -> String {
        let path = try FixtureCatalog.copyToTemp()
        let q = try DatabaseQueue(path: path)
        try q.writeWithoutTransaction { try $0.execute(sql: "PRAGMA user_version = \(version)") }
        try q.close()
        return path
    }

    private func query<T>(_ path: String, _ read: (Database) throws -> T) throws -> T {
        let q = try DatabaseQueue(path: path)
        defer { try? q.close() }
        return try q.read(read)
    }

    func testAppliesTwoServerBuiltNightsInOrder() throws {
        let path = try baseCatalog()
        try CatalogDelta.apply([try fixtureDelta("catalog-delta-1-2"), try fixtureDelta("catalog-delta-2-3")], to: path)
        try query(path) { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 3)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM price_latest WHERE card_id = 'swsh7-215'"))
            XCTAssertEqual(row["raw_usd"] as Double?, 101.25)
            XCTAssertNil(row["raw_eur"] as Double?, "a price that went away must not linger")
            XCTAssertEqual(row["psa10"] as Double?, 505, "a column nobody touched keeps its value")
            // Rows that only changed date are not in the delta; the re-date is what moves them.
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT DISTINCT as_of FROM price_latest"), ["2026-07-06"])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM price_latest WHERE card_id = 'sv1-1'"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM card"), 8)
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT card_id FROM card_text WHERE card_text MATCH 'thunderous'"), ["sv1-25"])
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT card_id FROM card_text WHERE card_text MATCH 'splashdown'"), ["sv1-99"])
            XCTAssertEqual(try String.fetchOne(db, sql: "PRAGMA integrity_check"), "ok")
        }
    }

    func testRefusesACatalogItDoesNotStartFrom() throws {
        let first = try fixtureDelta("catalog-delta-1-2")
        for version in [0, 2] { // 0: downloaded before the server stamped versions
            XCTAssertThrowsError(try CatalogDelta.apply([first], to: try baseCatalog(version: version))) {
                XCTAssertEqual($0 as? CatalogDeltaError, .wrongBase(installed: version, expected: 1))
            }
        }
    }

    func testRefusesACatalogWhoseContentsDrifted() throws {
        let first = try fixtureDelta("catalog-delta-1-2")
        let short = try baseCatalog(), off = try baseCatalog()
        try DatabaseQueue(path: short).write { try $0.execute(sql: "DELETE FROM price_history WHERE rowid = (SELECT MIN(rowid) FROM price_history)") }
        try DatabaseQueue(path: off).write { try $0.execute(sql: "UPDATE price_latest SET raw_usd = 0.21 WHERE card_id = 'sv1-1'") }
        XCTAssertThrowsError(try CatalogDelta.apply([first], to: short)) {
            XCTAssertEqual($0 as? CatalogDeltaError, .wrongRowCount(table: "price_history"))
        }
        XCTAssertThrowsError(try CatalogDelta.apply([first], to: off)) {
            XCTAssertEqual($0 as? CatalogDeltaError, .contentMismatch(table: "price_latest"))
        }
    }

    // MARK: - The whole update

    /// A server holding v1 to v3 of one tier, with the real delta files. `full` stands in for the
    /// v3 catalog: it is only downloaded when deltas aren't used.
    private func server(at version: Int, tier: String = "average") throws -> StubRemote {
        func packed(_ data: Data) throws -> (Data, String) {
            let gz = try data.gzipped()
            return (gz, SHA256.hash(data: gz).map { String(format: "%02x", $0) }.joined())
        }
        let (full, fullSha) = try packed(Data(contentsOf: URL(fileURLWithPath: try baseCatalog(version: version))))
        var files = ["average-v\(version).sqlite.gz": full]
        var deltas: [CatalogDelta] = []
        for from in 1..<max(version, 1) {
            let (gz, sha) = try packed(Data(contentsOf: try fixtureDelta("catalog-delta-\(from)-\(from + 1)")))
            let path = "average-d\(from)-\(from + 1).sqlite.gz"
            files[path] = gz
            deltas.append(CatalogDelta(from: from, to: from + 1, path: path, sha256: sha, sizeBytes: gz.count))
        }
        // sizeBytes is inflated so that a seven-card fixture doesn't trip the half-the-size rule.
        let r = StubRemote(manifest: CatalogManifest(version: version, path: "average-v\(version).sqlite.gz", sha256: fullSha,
                                                     sizeBytes: 10_000_000, generatedAt: "2026-07-06T09:00:00.000Z",
                                                     tier: tier, deltas: deltas.isEmpty ? nil : deltas))
        r.files = files
        return r
    }

    private func price(_ store: CatalogStore) throws -> Double? { try store.price(cardId: "swsh7-215")?.rawUsd }

    /// With the catalog open, as it always is in the app: the pool's log must come along too.
    func testCatchesUpTwoNightsWhileTheAppIsReading() async throws {
        _ = try await CatalogUpdater(remote: try server(at: 1), paths: paths).ensureLatest(desiredTier: "average")
        let store = try CatalogStore(path: paths.databaseURL.path)
        XCTAssertEqual(try price(store), 92.5)

        let r = try server(at: 3)
        let outcome = try await CatalogUpdater(remote: r, paths: paths).ensureLatest(desiredTier: "average")
        XCTAssertEqual(outcome, .installed(version: 3))
        XCTAssertEqual(r.artifactFetches, 0, "the full file must not be downloaded")
        XCTAssertEqual(CatalogUpdater(remote: r, paths: paths).installedState()?.version, 3)
        try store.reopen()
        XCTAssertEqual(try price(store), 101.25)
        try store.close()
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("incoming") || $0 == "deltas" }
        XCTAssertEqual(left, [])
    }

    /// Damaged, missing, or not matching: one fallback for all of them, and it is the old path.
    func testAnythingWrongWithADeltaFallsBackToTheFullFile() async throws {
        let breakages: [(String, (StubRemote) -> Void)] = [
            ("damaged", { $0.files["average-d2-3.sqlite.gz"] = Data("junk".utf8) }),
            ("missing", { $0.files["average-d2-3.sqlite.gz"] = nil }),
        ]
        for (name, damage) in breakages {
            let p = CatalogPaths(directory: dir.appendingPathComponent(name))
            _ = try await CatalogUpdater(remote: try server(at: 1), paths: p).ensureLatest(desiredTier: "average")
            let r = try server(at: 3)
            damage(r)
            let outcome = try await CatalogUpdater(remote: r, paths: p).ensureLatest(desiredTier: "average")
            XCTAssertEqual(outcome, .installed(version: 3), name)
            XCTAssertEqual(r.artifactFetches, 1, name)
        }
    }

    func testACatalogFromBeforeVersionStampsTakesTheFullFileOnce() async throws {
        _ = try await CatalogUpdater(remote: try server(at: 1), paths: paths).ensureLatest(desiredTier: "average")
        let q = try DatabaseQueue(path: paths.databaseURL.path)
        try await q.writeWithoutTransaction { try $0.execute(sql: "PRAGMA user_version = 0") }
        try q.close()
        let r = try server(at: 3)
        _ = try await CatalogUpdater(remote: r, paths: paths).ensureLatest(desiredTier: "average")
        XCTAssertEqual(r.artifactFetches, 1)
    }

    func testATierSwitchNeverUsesDeltas() async throws {
        _ = try await CatalogUpdater(remote: try server(at: 1, tier: "casual"), paths: paths).ensureLatest(desiredTier: "casual")
        let r = try server(at: 3)
        _ = try await CatalogUpdater(remote: r, paths: paths).ensureLatest(desiredTier: "average")
        XCTAssertEqual(r.artifactFetches, 1)
    }

    // MARK: - Manifest

    private struct OneFile: HTTPClient {
        let body: Data
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func manifest(deltas: String) async throws -> CatalogManifest {
        let json = """
        {"version": 3, "generatedAt": "2026-07-06T09:00:00.000Z",
         "tiers": {"average": {"path": "average-v3.sqlite.gz", "sha256": "abc", "sizeBytes": 9\(deltas)}}}
        """
        return try await OriginCatalogRemote(baseURL: URL(string: "https://example.com")!, authorize: { _, _ in },
                                             http: OneFile(body: Data(json.utf8)), tier: "average").fetchManifest()
    }

    func testManifestCarriesTheChosenTiersDeltas() async throws {
        let with = try await manifest(deltas: #", "deltas": [{"from": 2, "to": 3, "path": "average-d2-3.sqlite.gz", "sha256": "d", "sizeBytes": 4}]"#)
        XCTAssertEqual(with.deltas, [CatalogDelta(from: 2, to: 3, path: "average-d2-3.sqlite.gz", sha256: "d", sizeBytes: 4)])
        let without = try await manifest(deltas: "")
        XCTAssertNil(without.deltas)
        let unreadable = try await manifest(deltas: #", "deltas": [{"kind": "something newer"}]"#)
        XCTAssertNil(unreadable.deltas, "a list this build can't read must not block the update")
        XCTAssertEqual(unreadable.version, 3)
    }
}
