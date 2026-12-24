import CryptoKit
import Foundation

/// One object in a sync space, as the Worker lists it.
struct SyncRemoteObject: Codable, Equatable {
    var name: String
    var size: Int
    var etag: String
}

enum SyncTransportError: Error, Equatable {
    case status(Int)
    case exists          // 409: a segment with that name is already stored
    case notFound        // 404: the space (or object) does not exist
    case quotaExceeded   // 507
    case noAppCheck
}

/// The Worker's `/sync/<space>` surface. Behind a protocol so the engine is tested with two
/// "devices" sharing an in-memory server.
protocol SyncTransport {
    func list() async throws -> [SyncRemoteObject]
    func get(_ name: String) async throws -> Data
    func put(_ name: String, _ blob: Data) async throws
    func delete(_ name: String) async throws
    func deleteSpace() async throws
}

/// The tin as the sync engine sees it: `kind/id → value JSON`. Behind a protocol so the engine
/// never touches a repository directly (`RepositorySyncLocal` is the real one).
protocol SyncLocal {
    func read() async -> [String: String]
    /// Replace local state with exactly these live values. Called only when they differ.
    func write(_ live: [SyncKind: [String: String]]) async throws
    /// The value to upload for a local edit, given the version this device last held. The real
    /// adapter puts back fields a newer build added (`SyncCodec.carryingUnknownFields`).
    func outgoing(_ kind: SyncKind, local: String, held: String) -> String
}

extension SyncLocal {
    func outgoing(_ kind: SyncKind, local: String, held: String) -> String { local }
}

/// Everything the engine persists between runs. Device-local, plain JSON in Application Support —
/// it holds record values (the tin itself, which is already on disk in the clear) but no key.
struct SyncState: Codable, Equatable {
    /// 16 random bytes, base64url. Names this install's objects; carries no identity.
    var device: String
    var nextSeq: Int = 1
    var hlc = SyncHLC()
    /// The merged truth: newest version of every record this device has seen, tombstones included.
    var records: [String: SyncRecord] = [:]
    /// `key → SHA-256(value)` of the tin as it was after the last sync. A local edit is anything
    /// that no longer matches; a local delete is a key that has gone. This is what lets sync work
    /// without a `modifiedAt` on every model, and without hooking every repository mutation.
    var shadow: [String: String] = [:]
    /// Local changes folded but not yet uploaded (an upload failed). Sent with the next segment.
    var pending: [SyncRecord] = []
    /// `name → etag` of every remote object already folded, so a run fetches only what is new.
    var seen: [String: String] = [:]
    /// This device's own segment names still on the server, for compaction.
    var ownSegments: [String] = []

    static func fresh() -> SyncState {
        var d = Data(count: 16)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return SyncState(device: Base64URL.encode(d))
    }
}

struct SyncReport: Equatable {
    var uploaded = 0          // local changes sent
    var received = 0          // remote records that won the merge
    var appliedLocally = false
    var compacted = false
    /// A local edit landed while the run was merging, so the merge was not written back — the
    /// next run picks both up. Not an error.
    var deferred = false
}

/// The client half of encrypted sync. One `run()` is a full round:
///
/// 1. **Diff** the tin against the shadow → new versions and tombstones, stamped by the HLC.
/// 2. **Pull** every remote object not yet seen, decrypt, fold (LWW per record).
/// 3. **Push** pending local changes as this device's next append-only segment.
/// 4. **Apply** the merged result to the tin if it differs, unless the tin changed meanwhile.
/// 5. **Compact**: past `compactAfter` own segments, write one snapshot and delete them.
///
/// Every step is safe to interrupt: state is saved only after a step's effect is durable, folding
/// is idempotent, and an upload that died after the server stored it comes back as 409 next time,
/// which counts as done. The three backup-era failures SYNC.md names are covered: deletes travel
/// as tombstones; a joining device folds the space's whole history, not a slice; and value hashes
/// use sorted keys, so "nothing changed" is detectable.
@MainActor
final class SyncEngine {
    private(set) var state: SyncState
    private let keys: SyncCrypto.Keys
    private let transport: SyncTransport
    private let local: SyncLocal
    private let persist: (SyncState) -> Void
    private let nowMs: () -> Int64
    let compactAfter: Int

    init(state: SyncState, keys: SyncCrypto.Keys, transport: SyncTransport, local: SyncLocal,
         compactAfter: Int = 20,
         persist: @escaping (SyncState) -> Void = { _ in },
         nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.state = state; self.keys = keys; self.transport = transport; self.local = local
        self.compactAfter = compactAfter; self.persist = persist; self.nowMs = nowMs
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func split(_ key: String) -> (SyncKind, String)? {
        guard let slash = key.firstIndex(of: "/"),
              let kind = SyncKind(rawValue: String(key[..<slash])) else { return nil }
        return (kind, String(key[key.index(after: slash)...]))
    }

    private func segmentName(_ seq: Int) -> String {
        "seg/\(state.device)/\(String(format: "%010d", seq))"
    }

    @discardableResult
    func run() async throws -> SyncReport {
        var report = SyncReport()
        var merge = SyncMerge(records: state.records)

        // 1. Diff.
        let before = await local.read()
        for (key, value) in before.sorted(by: { $0.key < $1.key }) {
            let h = Self.hash(value)
            guard state.shadow[key] != h, let (kind, id) = Self.split(key) else { continue }
            var outgoing = value
            if let held = merge.records[key], !held.isDeleted, let heldValue = held.v {
                outgoing = local.outgoing(kind, local: value, held: heldValue)
            }
            let rec = SyncRecord(k: kind, id: id, clk: state.hlc.tick(device: state.device, nowMs: nowMs()), v: outgoing)
            merge.fold(rec); state.pending.append(rec); state.shadow[key] = h
        }
        for key in state.shadow.keys.sorted() where before[key] == nil {
            state.shadow[key] = nil
            guard let (kind, id) = Self.split(key), merge.records[key]?.isDeleted != true else { continue }
            let rec = SyncRecord(k: kind, id: id, clk: state.hlc.tick(device: state.device, nowMs: nowMs()), del: true)
            merge.fold(rec); state.pending.append(rec)
        }
        state.records = merge.records
        persist(state)

        // 2. Pull.
        let remote = try await transport.list()
        let mine = "/\(state.device)"
        for obj in remote.sorted(by: { $0.name < $1.name }) where state.seen[obj.name] != obj.etag {
            // Our own objects hold only what we already folded.
            if obj.name.hasPrefix("seg\(mine)/") || obj.name == "snap\(mine)" { state.seen[obj.name] = obj.etag; continue }
            let blob: Data
            do { blob = try await transport.get(obj.name) }
            catch SyncTransportError.notFound { continue }   // compacted away between list and get
            let doc = try SyncDocument.decode(try SyncCrypto.open(blob, name: obj.name, keys: keys))
            for rec in doc.recs {
                state.hlc.observe(rec.clk)
                if merge.fold(rec) { report.received += 1 }
            }
            state.seen[obj.name] = obj.etag
        }
        // Forget objects the server no longer has, so `seen` doesn't grow forever.
        let names = Set(remote.map(\.name))
        state.seen = state.seen.filter { names.contains($0.key) }
        state.records = merge.records
        persist(state)

        // 3. Push.
        if !state.pending.isEmpty {
            // 409 means an earlier run's upload under this seq landed and only its response was
            // lost. That segment may hold FEWER changes than `pending` does now (edits made since),
            // so it is never "done": skip to the next seq and send everything pending. A record
            // sent twice folds to the same result.
            while true {
                let name = segmentName(state.nextSeq)
                let doc = SyncDocument(kind: "seg", dev: state.device, seq: state.nextSeq, recs: state.pending)
                do {
                    try await transport.put(name, try SyncCrypto.seal(try doc.encoded(), name: name, keys: keys))
                    state.ownSegments.append(name)
                    state.nextSeq += 1
                    break
                } catch SyncTransportError.exists {
                    state.ownSegments.append(name)
                    state.nextSeq += 1
                    persist(state)
                }
            }
            report.uploaded = state.pending.count
            state.pending = []
            persist(state)
        }

        // 4. Apply.
        let live = merge.live()
        let target = live.reduce(into: [String: String]()) { out, kv in
            for (id, v) in kv.value { out["\(kv.key.rawValue)/\(id)"] = v }
        }
        if target != before {
            if await local.read() != before {
                report.deferred = true
            } else {
                try await local.write(live)
                report.appliedLocally = true
            }
        }
        if !report.deferred {
            // What is on disk now, re-read: a model that drops a field it doesn't know (an older
            // build reading a newer record) must not look like a local edit next run.
            state.shadow = (await local.read()).mapValues(Self.hash)
        }
        persist(state)

        // 5. Compact.
        if state.ownSegments.count >= compactAfter {
            let name = "snap/\(state.device)"
            let doc = SyncDocument(kind: "snap", dev: state.device, seq: nil,
                                   recs: state.records.values.sorted { $0.key < $1.key })
            try await transport.put(name, try SyncCrypto.seal(try doc.encoded(), name: name, keys: keys))
            // The snapshot supersedes them. A delete that fails stays listed and is retried at the
            // next compaction; folding a superseded segment again is harmless, just wasted bytes.
            var kept: [String] = []
            for seg in state.ownSegments {
                do { try await transport.delete(seg) } catch { kept.append(seg) }
            }
            state.ownSegments = kept
            report.compacted = true
            persist(state)
        }
        return report
    }
}
