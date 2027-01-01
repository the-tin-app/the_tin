import CryptoKit
import GRDB
import Gzip
import SwiftUI
import XCTest
@testable import TheTin

/// Temporary: pictures of the screens this branch changes.
@MainActor
final class ReviewPicturesTests: XCTestCase {
    private var store: CatalogStore!
    private var model: CollectionModel!
    private var wants: WantsModel!
    private var repo: InMemoryCollectionRepository!
    private var catalog: String!
    private var window: UIWindow!
    private var ids: [String: String] = [:]
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    override func setUp() async throws {
        UserDefaults.standard.set(true, forKey: "hasCards")
        catalog = try FixtureCatalog.copyToTemp()
        let q = try DatabaseQueue(path: catalog)
        try await q.write { db in
            for n in 1...90 where n != 12 && n != 94 {
                let id = "swsh7-\(n)"
                try db.execute(sql: "INSERT OR REPLACE INTO card(id,set_id,number,name,hp,types,image_base) VALUES(?,?,?,?,?,?,?)",
                               arguments: [id, "swsh7", "\(n)", "Card number \(n)", 100, "Grass", "https://assets.tcgdex.net/en/swsh/swsh7/\(n)"])
                try db.execute(sql: "INSERT OR REPLACE INTO price_latest(card_id,raw_usd,as_of) VALUES(?,?,?)",
                               arguments: [id, Double(n) * 3.7, "2026-12-30"])
            }
        }
        try q.close()
        store = try CatalogStore(path: catalog)
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()
        wants = WantsModel(repo: InMemoryWantsRepository(), uid: "u")
        var n = 0
        func add(_ card: Int, qty: Int = 1, group: String, paid: Double? = nil, place: PlaceRef? = nil) async throws {
            n += 1
            var e = CollectionEntry(id: "e\(n)", cardId: "swsh7-\(card)", groupId: group, qty: qty, condition: "NM", grade: nil,
                                    pricePaid: paid, acquiredAt: nil, acquiredFrom: nil,
                                    addedAt: Date(timeIntervalSinceNow: -Double(n) * 86_400))
            e.place = place
            try await repo.addEntry(e)
        }
        for (name, cards) in [("Eevee friends", 13...30), ("Binder 1", 31...40), ("Trades", 41...45), ("Vintage", 1...3)] {
            let id = await model.createGroup(name: name)
            ids[name] = id
            for c in cards where c != 12 { try await add(c, qty: c % 5 == 0 ? 3 : 1, group: id, paid: c % 2 == 0 ? 20 : nil) }
        }
        var binder = Place(id: "b1", name: "Evolving Skies", kind: .binder, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0, createdAt: .now)
        binder.plan = PocketPlan((1...60).map { $0 % 7 == 0 || $0 == 12 ? nil : PlannedCard(cardId: "swsh7-\($0)") })
        var shelf = Place(id: "c1", name: "Top shelf", kind: .display, shape: DisplayCase.grid(rows: 2, cols: 4), sortOrder: 2, createdAt: .now)
        shelf.plan = PocketPlan((13...19).map { PlannedCard(cardId: "swsh7-\($0)") })
        for p in [binder, shelf] { _ = await model.savePlace(p) }
        let list = (50...62).map { DeckLine(cardId: "swsh7-\($0)", qty: 4) }
        let deck = await model.createDeck(name: "Forest", box: DeckBox(cover: "swsh7-53", list: list))
        ids["deck"] = deck
        for c in 50...55 { try await add(c, qty: c % 4 + 1, group: deck) }
        wants.addMany(["swsh7-60", "swsh7-61", "swsh7-215"])
        wants.update("swsh7-60") { $0.targetUsd = 500 }
        wants.update("swsh7-215") { $0.targetUsd = 50 }
        await pause(0.5)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        UserDefaults.standard.removeObject(forKey: "hasCards")
        UnfinishedTradeStore.shared.clear()
        try store?.close()
    }

    private func show(_ root: some View, type: DynamicTypeSize = .large) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: root.environment(\.dynamicTypeSize, type))
        window.makeKeyAndVisible()
        if isPad {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { print("TURN", $0) }
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            await pause(1.2)
        }
    }

    private func keep(_ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func draft(_ n: Int, _ change: (inout ScanDraft) -> Void = { _ in }) -> ScanDraft {
        var d = ScanDraft(id: "d\(n)", cardId: "swsh7-\(n)", variant: .regular, condition: .nm, qty: 1, addedAt: .now, priceUsdSnapshot: 12)
        change(&d)
        return d
    }

    func testScreens() async throws {
        let set = try XCTUnwrap(try store.set(id: "swsh7"))
        let card = try XCTUnwrap(try store.card(id: "swsh7-215"))
        let stack = try XCTUnwrap(model.entries.first { $0.qty == 3 })
        let staging = ScanStagingStore.inMemory()
        staging.append(draft(20) { $0.qty = 3 })
        staging.append(draft(21) { $0.grade = "psa9"; $0.grader = "cgc"; $0.gradeLabel = "9.5" })
        staging.append(draft(22) { $0.condition = .lp })
        let m = model!, s = store!, w = wants!
        func nav(_ v: some View) -> AnyView {
            AnyView(NavigationStack {
                v.navigationDestination(for: CardID.self) { _ in Text("card") }
            })
        }
        let screens: [(String, AnyView)] = [
            ("set", nav(SetDetailView(model: SetDetailModel(store: s, set: set), store: s, collection: m, wants: w))),
            ("addmany", AnyView(AddManySheet(count: 12, owned: 2, collection: m, onAdd: { _ in }))),
            ("sold", AnyView(MarkSoldSheet(card: try? s.card(id: stack.cardId), entry: stack, marketValue: m.entryMoney(stack), onSave: { _, _, _, _ in }))),
            ("tray", nav(StagingReviewView(staging: staging, collection: m, store: s, wants: w))),
            ("trayeditor", AnyView(TrayCardEditor(draft: staging.drafts[1], store: s, wants: w, onSave: { _ in }))),
            ("watching", nav(WatchingView(store: s, wants: w))),
            ("arrange", AnyView(ArrangeDividersSheet(model: m))),
            ("binder", nav(PlaceScreen(model: m, store: s, wants: w, placeId: "b1"))),
            ("case", nav(PlaceScreen(model: m, store: s, wants: w, placeId: "c1"))),
            ("trade", nav(TradeSessionView(model: m, store: s, wants: w, staging: staging,
                                           offer: ShareList.Payload(k: .trade, i: [ShareList.Item(c: "swsh7-215", q: 1, g: "PSA 10"),
                                                                                   ShareList.Item(c: "swsh7-30", q: 2, d: "LP")]),
                                           seedYours: ["e1", "e3"]))),
            ("place", AnyView(BulkPlaceSheet(model: m, ids: ["e1", "e2", "e3"], onDone: {}))),
            ("portfolio", nav(PortfolioView(model: m))),
            ("wishedit", AnyView(WishlistEditSheet(card: card, price: try? s.price(cardId: card.id), wants: w))),
            ("detail", nav(CardDetailView(model: CardDetailModel(store: s, card: card, history: CatalogPriceHistory(store: s)),
                                          store: s, collection: m, wants: w))),
            ("flip", nav(CardFlipView(title: "Flip", cards: (1...6).compactMap { try? s.card(id: "swsh7-\($0)") }, store: s, collection: m, wants: w))),
            ("stream", nav(StreamView(title: "Full art", stream: BrowseStream(store: s, criteria: BrowseCriteria(), ownedIds: []),
                                      caption: { _ in nil }, store: s, wants: w, collection: m))),
        ]
        for (name, view) in screens {
            try await show(view)
            await pause(3)
            keep(name)
        }
        for name in ["tray", "trade", "watching", "sold", "addmany"] {
            try await show(screens.first { $0.0 == name }!.1, type: .accessibility3)
            await pause(2)
            keep(name + "-xl")
        }
    }

    func testTheWholeApp() async throws {
        let gz = try Data(contentsOf: URL(fileURLWithPath: catalog)).gzipped()
        let sha = SHA256.hash(data: gz).map { String(format: "%02x", $0) }.joined()
        let manifest = CatalogManifest(version: 1, path: "c.gz", sha256: sha, sizeBytes: gz.count, generatedAt: "2026-12-30T09:00:00.000Z")
        let remote = StubRemote(manifest: manifest)
        remote.files["c.gz"] = gz
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = AppModel(remote: remote, primarySource: .selfHosted, paths: CatalogPaths(directory: dir),
                           makeRepository: { [repo] _ in repo! }, skipFirebase: true)
        try await show(RootView(model: app))
        await app.start()
        await pause(5)
        keep("app-tin")
        app.openIntentRoute(.search("raykwaza"))
        await pause(4)
        keep("app-didyoumean")
        app.openIntentRoute(.search("evolving skies"))
        await pause(3)
        keep("app-searchset")
        app.openIntentRoute(.scan)
        await pause(3)
        keep("app-scan")
        try await show(SettingsView(app: app, pack: .live(catalogStore: app.store!, network: app.network)))
        await pause(3)
        keep("app-settings")
        UserDefaults.standard.set(false, forKey: "hasCards")
        try await show(RootView(model: app))
        await pause(5)
        keep("app-discover")
    }
}
