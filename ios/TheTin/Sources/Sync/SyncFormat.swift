import Foundation
import Gzip

/// The merge format for encrypted sync — platform-neutral JSON, deliberately NOT the on-device
/// file layout, so an Android client can read it (SYNC.md, "Architecture").
///
/// The unit is a **record**: one group, card, sealed product, wishlist card or collected set,
/// keyed by `(kind, id)`. Every change is a whole new version of one record, stamped with a
/// hybrid logical clock. Merging is last-writer-wins per record by clock, which is commutative,
/// associative and idempotent: devices can fold the same segments in any order, any number of
/// times, and arrive at the same tin. A delete is a record with `del: true` (a tombstone), so it
/// propagates exactly like an edit instead of looking like "never heard of it".
///
/// New kinds are added at the end and never renamed. A build that meets a kind it doesn't know
/// (a newer build's) keeps those records in its merged state and its snapshots, so they reach other
/// devices intact, and leaves them out of the tin it writes — see `SyncRecord.k`.
enum SyncKind: String, Codable, CaseIterable {
    case group, entry, sealed, want, goal
    /// A binder, box or display (COPIES.md). Cards point at one through `entry.place.placeId`.
    case place
}

/// Hybrid logical clock stamp: wall-clock milliseconds, a counter for events in the same
/// millisecond (or after the clock went backwards), and the device id as the final tie-break so
/// two devices can never produce equal stamps.
struct SyncClock: Codable, Hashable, Comparable {
    var t: Int64
    var c: Int
    var d: String

    static func < (a: SyncClock, b: SyncClock) -> Bool {
        (a.t, a.c, a.d) < (b.t, b.c, b.d)
    }
}

struct SyncRecord: Codable, Equatable {
    /// The kind's raw name, kept as a string so a document holding a kind this build doesn't know
    /// still decodes: an enum here would make one future record fail the whole segment, and every
    /// sync after it. `kind` is nil for such a record; it is carried, never applied.
    var k: String
    var id: String
    var clk: SyncClock
    /// Present and true only on tombstones; omitted otherwise to keep segments small.
    var del: Bool?
    /// The record's own JSON (see `SyncCodec`), as a string so its bytes are exactly what the
    /// writer hashed. nil on tombstones.
    var v: String?

    init(k: SyncKind, id: String, clk: SyncClock, del: Bool? = nil, v: String? = nil) {
        self.k = k.rawValue; self.id = id; self.clk = clk; self.del = del; self.v = v
    }

    var kind: SyncKind? { SyncKind(rawValue: k) }
    var key: String { "\(k)/\(id)" }
    var isDeleted: Bool { del == true }
}

/// One encrypted object's plaintext. A segment carries the changes one device made since its
/// last segment; a snapshot carries every record that device knows, tombstones included.
struct SyncDocument: Codable, Equatable {
    var v: Int = 1
    var kind: String          // "seg" | "snap"
    var dev: String
    var seq: Int?             // segments only
    var recs: [SyncRecord]

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return try e.encode(self).gzipped()
    }

    static func decode(_ data: Data) throws -> SyncDocument {
        try JSONDecoder().decode(SyncDocument.self, from: data.isGzipped ? data.gunzipped() : data)
    }
}

/// Folds records into the merged view. Pure; the engine persists `records`.
struct SyncMerge {
    private(set) var records: [String: SyncRecord] = [:]

    init(records: [String: SyncRecord] = [:]) { self.records = records }

    /// True when `rec` won (it is newer than what was held, or nothing was held).
    @discardableResult
    mutating func fold(_ rec: SyncRecord) -> Bool {
        if let held = records[rec.key], held.clk >= rec.clk { return false }
        records[rec.key] = rec
        return true
    }

    /// Live (non-deleted) values of the kinds this build knows, by kind then id.
    func live() -> [SyncKind: [String: String]] {
        var out: [SyncKind: [String: String]] = [:]
        for rec in records.values where !rec.isDeleted {
            if let kind = rec.kind, let v = rec.v { out[kind, default: [:]][rec.id] = v }
        }
        return out
    }
}

/// Hybrid logical clock. `now` is injectable so tests control time.
struct SyncHLC: Codable, Equatable {
    var t: Int64 = 0
    var c: Int = 0

    mutating func tick(device: String, nowMs: Int64) -> SyncClock {
        if nowMs > t { t = nowMs; c = 0 } else { c += 1 }
        return SyncClock(t: t, c: c, d: device)
    }

    /// Seen a remote stamp: never issue one below it, so an edit made after pulling a change
    /// always outranks that change even if this device's wall clock is behind.
    mutating func observe(_ clk: SyncClock) {
        if clk.t > t { t = clk.t; c = clk.c } else if clk.t == t { c = max(c, clk.c) }
    }
}

/// Record values ⇄ the app's models. One encoder for every kind so a value's string — and so its
/// hash — is a pure function of the model: sorted keys (the lesson from the backup era's no-op
/// write skip, BackupService.contentHash) and dates as epoch milliseconds, which any platform reads.
enum SyncCodec {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    static func string<T: Encodable>(_ value: T) -> String? {
        (try? encoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func value<T: Decodable>(_ type: T.Type, _ string: String) -> T? {
        try? decoder().decode(type, from: Data(string.utf8))
    }

    /// `local` with the top-level fields of `held` that this build's `T` can't represent put back.
    ///
    /// A newer build may add a field to a card (it did: places, copy IDs, history). An older build
    /// decodes that card, drops the field, and on its next edit would upload a version without it —
    /// which then wins on every device. So before an edit is sent, any field the held version has
    /// and `T` would drop is copied across. A field `T` knows is never copied: clearing it locally
    /// is a real edit. Only top-level fields are carried; one nested inside a known field is not.
    static func carryingUnknownFields<T: Codable>(_ type: T.Type, local: String, held: String) -> String {
        func object(_ s: String) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        }
        guard let heldObject = object(held), let model = value(T.self, held),
              let known = string(model).flatMap(object), var out = object(local) else { return local }
        let unknown = Set(heldObject.keys).subtracting(known.keys)
        guard !unknown.isEmpty else { return local }
        for key in unknown where out[key] == nil { out[key] = heldObject[key] }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return local }
        return s
    }
}
