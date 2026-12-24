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
enum SyncKind: String, Codable, CaseIterable {
    case group, entry, sealed, want, goal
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
    var k: SyncKind
    var id: String
    var clk: SyncClock
    /// Present and true only on tombstones; omitted otherwise to keep segments small.
    var del: Bool?
    /// The record's own JSON (see `SyncCodec`), as a string so its bytes are exactly what the
    /// writer hashed. nil on tombstones.
    var v: String?

    var key: String { "\(k.rawValue)/\(id)" }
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

    /// Live (non-deleted) values, by kind then id.
    func live() -> [SyncKind: [String: String]] {
        var out: [SyncKind: [String: String]] = [:]
        for rec in records.values where !rec.isDeleted {
            if let v = rec.v { out[rec.k, default: [:]][rec.id] = v }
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
}
