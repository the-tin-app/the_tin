import Foundation
import GRDB

/// One night's changes to one tier: turns catalog v`from` into v`to`. A small SQLite file, gzipped,
/// built and proven by `functions/src/pipeline/catalog-delta.ts`. CATALOG_DELTAS.md has the design.
struct CatalogDelta: Codable, Equatable {
    let from: Int
    let to: Int
    let path: String
    let sha256: String
    let sizeBytes: Int
}

enum CatalogDeltaError: Error, Equatable {
    case unknownFormat(Int?)
    case wrongBase(installed: Int, expected: Int?)
    case wrongRowCount(table: String)
    case contentMismatch(table: String)
    case unfinishedWrite
}

extension CatalogDelta {
    static let format = 1

    /// The links that lead from `installed` to `target`, or nil when the full file is the better or
    /// only way: a version older than the list reaches, a gap, or links that add up to more than
    /// half the full download (applying them costs time the download saving has to pay for).
    static func chain(_ deltas: [CatalogDelta], from installed: Int, to target: Int, fullSize: Int) -> [CatalogDelta]? {
        guard installed < target else { return nil }
        var links: [CatalogDelta] = []
        var at = installed
        while at < target {
            // `to > at` also ends a list that loops.
            guard let next = deltas.first(where: { $0.from == at && $0.to > at && $0.to <= target }) else { return nil }
            links.append(next)
            at = next.to
        }
        return links.reduce(0) { $0 + $1.sizeBytes } * 2 <= fullSize ? links : nil
    }

    /// Apply delta files in order to the catalog at `path`, IN PLACE. A throw leaves the file
    /// worthless: only ever hand this a copy, and delete it on error.
    ///
    /// ⚠️ Mirrors `applyDelta` in catalog-delta.ts statement for statement. `CatalogDeltaTests`
    /// applies files built by that code.
    static func apply(_ files: [URL], to path: String) throws {
        var config = Configuration()
        // Rows arrive table by table, so a child can land before its parent. The server compared the
        // finished result row by row, which is the stronger check.
        config.foreignKeysEnabled = false
        let queue = try DatabaseQueue(path: path, configuration: config)
        do {
            for (i, file) in files.enumerated() {
                try Task.checkCancellation()
                // The checksum describes the catalog after THIS link, and each one is only needed
                // where the work ends: a wrong middle can't produce a right end.
                try queue.writeWithoutTransaction { db in try apply(file, checked: i == files.count - 1, db) }
            }
            // The published file is a WAL database and the app reads it through a pool. Then empty the
            // log into the file: the caller moves only the file.
            try queue.writeWithoutTransaction { db in
                _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
                let busy = try Int.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
                guard busy == 0 else { throw CatalogDeltaError.unfinishedWrite }
            }
            try queue.close()
        } catch {
            try? queue.close()
            throw error
        }
    }

    private static func apply(_ file: URL, checked: Bool, _ db: Database) throws {
        // Nothing here is ever rolled back, so skip the journal. Where SQLite's defensive mode is on it
        // ignores this and keeps logging: slower and briefly larger on disk, with the same result.
        _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = OFF")
        try db.execute(sql: "PRAGMA cache_size = -65536")
        try db.execute(sql: "ATTACH DATABASE ? AS d", arguments: [file.path])

        let format = try Int.fetchOne(db, sql: "SELECT value FROM d.delta_meta WHERE key = 'format'")
        guard format == Self.format else { throw CatalogDeltaError.unknownFormat(format) }
        let from = try Int.fetchOne(db, sql: "SELECT value FROM d.delta_meta WHERE key = 'from'")
        let to = try Int.fetchOne(db, sql: "SELECT value FROM d.delta_meta WHERE key = 'to'")
        // Stamped inside the file by the server, so it can't disagree with the rows beside it the
        // way catalog-state.json could. 0 = downloaded before the server stamped versions.
        let installed = try Int.fetchOne(db, sql: "PRAGMA main.user_version") ?? 0
        guard let to, installed == from else { throw CatalogDeltaError.wrongBase(installed: installed, expected: from) }

        try db.inTransaction {
            for row in try Row.fetchAll(db, sql: "SELECT * FROM d.delta_table ORDER BY pos") {
                try applyTable(row, checked: checked, db)
            }
            try db.execute(sql: "PRAGMA main.user_version = \(to)")
            return .commit
        }
        try db.execute(sql: "DETACH DATABASE d")
    }

    private static func applyTable(_ row: Row, checked: Bool, _ db: Database) throws {
        let table: String = row["name"]
        let decoder = JSONDecoder()
        let cols = try decoder.decode([String].self, from: Data((row["cols"] as String).utf8))
        let keys = try decoder.decode([String].self, from: Data((row["keys"] as String).utf8))
        let name = "main.\(quoted(table))", up = "d.\(quoted("up_" + table))", del = "d.\(quoted("del_" + table))"
        let expected: (before: Int, after: Int) = (row["n_from"], row["n_to"])

        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(name)") == expected.before else {
            throw CatalogDeltaError.wrongRowCount(table: table)
        }
        if let stamp = row["stamp_col"] as String? {
            try db.execute(sql: "UPDATE \(name) SET \(quoted(stamp)) = ? WHERE \(quoted(stamp)) = ?",
                           arguments: [row["stamp_new"] as String?, row["stamp_old"] as String?])
        }
        func inKeys(_ rows: String) -> String { "(\(list(keys))) IN (SELECT \(list(keys)) FROM \(rows))" }
        let insert = "INSERT INTO \(name)(\(list(cols))) SELECT \(list(cols)) FROM \(up) WHERE true"
        try db.execute(sql: "DELETE FROM \(name) WHERE \(inKeys(del))")
        if row["is_virtual"] as Bool {
            try db.execute(sql: "DELETE FROM \(name) WHERE \(inKeys(up))") // FTS5 has no upsert
            try db.execute(sql: insert)
        } else {
            // Updated where they sit: delete-and-insert would grow the file night after night.
            let rest = cols.filter { !keys.contains($0) }
            let action = rest.isEmpty ? "NOTHING"
                : "UPDATE SET " + rest.map { "\(quoted($0)) = excluded.\(quoted($0))" }.joined(separator: ", ")
            try db.execute(sql: "\(insert) ON CONFLICT(\(list(keys))) DO \(action)")
        }

        guard checked else {
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(name)") == expected.after else {
                throw CatalogDeltaError.wrongRowCount(table: table)
            }
            return
        }
        let end = try Row.fetchOne(db, sql: "SELECT n, CAST(chk AS TEXT) AS chk FROM (\(checksumSQL(table, cols)))")
        guard let end, (end["n"] as Int) == expected.after, (end["chk"] as String) == (row["check_to"] as String) else {
            throw CatalogDeltaError.contentMismatch(table: table)
        }
    }

    /// Must read exactly as `checksumSql` in catalog-delta.ts: the two compare the numbers it gives.
    static func checksumSQL(_ table: String, _ cols: [String]) -> String {
        let terms = cols.enumerated().map { i, col -> String in
            let v = quoted(col)
            return "\(i + 1) * CASE typeof(\(v)) WHEN 'real' THEN CAST(\(v) * 10000 AS INTEGER) WHEN 'integer' THEN \(v) "
                + "WHEN 'text' THEN length(\(v)) * 1009 + ifnull(unicode(\(v)), 0) + ifnull(unicode(substr(\(v), -1)), 0) ELSE 7 END"
        }
        return "SELECT COUNT(*) AS n, ifnull(SUM(\(terms.joined(separator: " + "))), 0) AS chk FROM main.\(quoted(table))"
    }

    private static func quoted(_ id: String) -> String { "\"" + id.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    private static func list(_ ids: [String]) -> String { ids.map(quoted).joined(separator: ", ") }
}
