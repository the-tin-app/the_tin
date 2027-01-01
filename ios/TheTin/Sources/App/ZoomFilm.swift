import CryptoKit
import GRDB
import Gzip
import SwiftUI

/// Temporary: the whole app on made-up cards, for filming.
private final class FilmRemote: CatalogRemote, @unchecked Sendable {
    let manifest: CatalogManifest, data: Data
    init(_ m: CatalogManifest, _ d: Data) { manifest = m; data = d }
    func fetchManifest() async throws -> CatalogManifest { manifest }
    func fetchData(path: String) async throws -> Data {
        guard path == manifest.path else { throw CatalogError.httpStatus(404) }
        return data
    }
    func fetchData(path: String, onBytes: @escaping @Sendable (Int) -> Void) async throws -> Data { try await fetchData(path: path) }
}

struct ZoomFilmRoot: View {
    static let on = ProcessInfo.processInfo.environment["ZOOMFILM"] != nil
    @State private var app: AppModel?

    var body: some View {
        Group { if let app { RootView(model: app).overlay(alignment: .top) { Text(DragLog.shared.text).font(.caption2).background(.yellow).padding(.top, 40).allowsHitTesting(false) } } else { Text("film") } }
            .task { do { app = try await Self.make() } catch { print("FILM", error) } }
    }

    static func make() async throws -> AppModel {
        UserDefaults.standard.set(true, forKey: "hasCards")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path
        try FileManager.default.copyItem(atPath: Bundle.main.path(forResource: "film-catalog", ofType: "sqlite")!, toPath: path)
        let q = try DatabaseQueue(path: path)
        try await q.write { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS price_delta(card_id TEXT NOT NULL, kind TEXT NOT NULL, key TEXT NOT NULL, pct_1d REAL, pct_7d REAL, pct_30d REAL, PRIMARY KEY(card_id, kind, key))")
            try? db.execute(sql: "ALTER TABLE card ADD COLUMN detail TEXT")
            try db.execute(sql: "INSERT INTO pokemon VALUES (1,'Alphamon','swsh7-13'),(2,'Betamon','swsh7-14')")
            for n in 1...90 {
                let id = "swsh7-\(n)"
                try db.execute(sql: "DELETE FROM card_text WHERE card_id=?", arguments: [id])
                try db.execute(sql: "INSERT OR REPLACE INTO card(id,set_id,number,name,hp,types,image_base) VALUES(?,?,?,?,?,?,?)",
                               arguments: [id, "swsh7", "\(n)", "Testmon \(n)", 100, "Grass", "https://assets.tcgdex.net/en/swsh/swsh7/\(n)"])
                try db.execute(sql: "INSERT INTO card_text(card_id,name,body) VALUES(?,?,'')", arguments: [id, "Testmon \(n)"])
                try db.execute(sql: "INSERT OR REPLACE INTO price_latest(card_id,raw_usd,as_of) VALUES(?,?,?)",
                               arguments: [id, Double(n) * 3.7, "2026-12-30"])
                let pct = (n % 2 == 0 ? 1.0 : -1.0) * (0.06 + Double(n) / 300)
                try db.execute(sql: "INSERT OR REPLACE INTO price_delta VALUES(?,'raw','',?,?,?)", arguments: [id, pct, pct, pct])
            }
        }
        try await q.write { db in
            try db.execute(sql: "INSERT INTO card_dex VALUES ('swsh7-13',1),('swsh7-14',2)")
            try db.execute(sql: "UPDATE card SET detail='{\"evolveFrom\":\"Alphamon\"}' WHERE id='swsh7-14'")
        }
        try q.close()

        let gz = try Data(contentsOf: URL(fileURLWithPath: path)).gzipped()
        let sha = SHA256.hash(data: gz).map { String(format: "%02x", $0) }.joined()
        let manifest = CatalogManifest(version: 1, path: "c.gz", sha256: sha, sizeBytes: gz.count, generatedAt: "2026-12-30T09:00:00.000Z")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = AppModel(remote: FilmRemote(manifest, gz), primarySource: .selfHosted, paths: CatalogPaths(directory: dir),
                           skipFirebase: true)
        await app.start()
        let model = app.collection!, repo = model.repository
        var n = 0
        func add(_ card: Int, group: String, qty: Int = 1, place: PlaceRef? = nil, trade: Bool = false) async throws {
            n += 1
            var e = CollectionEntry(id: "e\(n)", cardId: "swsh7-\(card)", groupId: group, qty: qty, condition: n % 2 == 0 ? "NM" : "LP", grade: nil,
                                    pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSinceNow: -Double(n) * 86_400))
            e.place = place
            if trade { e.forTrade = true }
            try await repo.addEntry(e)
        }
        let eevee = await model.createGroup(name: "Eevees")
        for c in 13...30 { try await add(c, group: eevee, trade: c < 16) }
        try await add(16, group: eevee); try await add(16, group: eevee)   // the same card three times
        let other = await model.createGroup(name: "Vintage")
        for c in 40...44 { try await add(c, group: other) }
        var binder = Place(id: "b1", name: "Big binder", kind: .binder, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0, createdAt: .now)
        binder.plan = PocketPlan((13...30).map { PlannedCard(cardId: "swsh7-\($0)") })
        var shelf = Place(id: "c1", name: "Top shelf", kind: .display, shape: DisplayCase.grid(rows: 2, cols: 4), sortOrder: 2, createdAt: .now)
        shelf.plan = PocketPlan((13...19).map { PlannedCard(cardId: "swsh7-\($0)") })
        for p in [binder, shelf] { _ = await model.savePlace(p) }
        try await add(45, group: other, place: PlaceRef(placeId: "b1"))
        for (i, name) in ["Promos", "Trainers", "Japanese", "Doubles"].enumerated() {
            let g = await model.createGroup(name: name)
            for c in 0..<(4 + i) { try await add(31 + (i * 7 + c) % 40, group: g) }
        }
        if let many = ProcessInfo.processInfo.environment["MANY"].flatMap(Int.init) {
            for i in 1...many { _ = await model.createGroup(name: "Extra \(i)") }
        }
        let deck = await model.createDeck(name: "Forest", box: DeckBox(cover: "swsh7-53", list: (50...58).map { DeckLine(cardId: "swsh7-\($0)", qty: 4) }))
        for c in 50...55 { try await add(c, group: deck, qty: c % 4 + 1) }
        app.wants?.addMany((60...66).map { "swsh7-\($0)" })
        app.wants?.update("swsh7-60") { $0.targetUsd = 500 }
        app.wants?.update("swsh7-61") { $0.targetUsd = 50 }
        return app
    }
}

/// Temporary: what the drag was told, for the film.
@MainActor @Observable final class DragLog {
    static let shared = DragLog()
    var enter = 0
    var exit = 0
    var over = 0
    var moves = 0
    var drops = 0
    var text: String { "draglog enter \(enter) exit \(exit) over \(over) moves \(moves) drops \(drops)" }
}
