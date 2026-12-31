import GRDB
import SwiftUI
import XCTest
@testable import TheTin

/// Pictures of the four objects on a real iPhone screen, and film strips of them opening and closing.
/// The iOS workflow keeps the attachments as an artifact.
@MainActor
final class ObjectPicturesTests: XCTestCase {
    @MainActor @Observable final class Nav { var path = NavigationPath() }

    private struct Host: View {
        @Bindable var nav: Nav
        let model: CollectionModel
        let store: CatalogStore
        var type: DynamicTypeSize = .large
        var hides = false

        var body: some View {
            NavigationStack(path: $nav.path) {
                CollectionView(model: model, store: store, open: { route in
                    switch route {
                    case .divider(let id): nav.path.append(id)
                    case .binder(let id): nav.path.append(BinderRoute(id: id))
                    default: break
                    }
                })
            }
            .environment(\.dynamicTypeSize, type)
            .environment(\.hidesPrices, hides)
        }
    }

    /// The tiles alone, so a push can go through the system zoom the way a tap does.
    private struct ZoomHost: View {
        @Bindable var nav: Nav
        let model: CollectionModel
        let store: CatalogStore
        let zoom: TinZoom
        let divider: CardGroup
        let deck: CardGroup
        @Namespace private var space

        var body: some View {
            NavigationStack(path: $nav.path) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Color.clear.frame(height: 120)
                        OpenTin {
                            TinStrip(name: divider.name, color: DividerPalette.color(for: divider.id), behind: nil, index: 0,
                                     cards: [], count: 22, value: model.groupValue(divider.id).total)
                                .tinZoomSource(.divider(divider.id), cornerRadius: 8)
                        }
                        HStack(alignment: .bottom) {
                            ForEach(model.places.filter { $0.id == "b1" || $0.id == "c1" }) { p in
                                PlaceTile(place: p, model: model, store: store).tinZoomSource(.binder(p.id))
                            }
                        }
                        DeckBoxFront(name: deck.name, deckId: deck.id, box: deck.deck, cover: nil, count: 27).frame(width: 108)
                            .tinZoomSource(.divider(deck.id))
                    }
                    .padding()
                }
                .navigationDestination(for: String.self) {
                    DividerScreen(model: model, store: store, startId: $0, onGetStarted: nil, zoom: zoom, zoomSpace: space)
                }
                .navigationDestination(for: BinderRoute.self) {
                    PlaceScreen(model: model, store: store, placeId: $0.id).tinZoomDestination(.binder($0.id), zoom, in: space)
                }
            }
            .environment(\.tinZoomNamespace, space)
        }
    }

    private var store: CatalogStore!
    private var model: CollectionModel!
    private var window: UIWindow!
    private var ids: [String: String] = [:]

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        let path = try FixtureCatalog.copyToTemp()
        let q = try DatabaseQueue(path: path)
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
        store = try CatalogStore(path: path)
        let repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()

        var n = 0
        func add(_ card: Int, qty: Int = 1, group: String, place: PlaceRef? = nil) async throws {
            n += 1
            var e = CollectionEntry(id: "e\(n)", cardId: "swsh7-\(card)", groupId: group, qty: qty, condition: "NM", grade: nil,
                                    pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                    addedAt: Date(timeIntervalSinceNow: -Double(n) * 86_400))
            e.place = place
            try await repo.addEntry(e)
        }
        for (name, cards) in [("Eevee friends", 13...30), ("Binder 1", 31...40), ("Trades", 41...45), ("Vintage", 1...3)] {
            let id = await model.createGroup(name: name)
            ids[name] = id
            for c in cards where c != 12 { try await add(c, qty: c % 5 == 0 ? 2 : 1, group: id) }
        }
        var binder = Place(id: "b1", name: "Evolving Skies", kind: .binder, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0, createdAt: .now)
        binder.plan = PocketPlan((1...60).map { $0 % 7 == 0 || $0 == 12 ? nil : PlannedCard(cardId: "swsh7-\($0)") })
        binder.cover = BinderCover(color: 1, cardId: "swsh7-41")
        var small = Place(id: "b2", name: "Favorites", kind: .binder, shape: BinderShape(rows: 2, cols: 2), sortOrder: 1, createdAt: .now)
        small.plan = PocketPlan((20...26).map { PlannedCard(cardId: "swsh7-\($0)") })
        var shelf = Place(id: "c1", name: "Top shelf", kind: .display, shape: DisplayCase.grid(rows: 2, cols: 4), sortOrder: 2, createdAt: .now)
        shelf.plan = PocketPlan((13...19).map { PlannedCard(cardId: "swsh7-\($0)") })
        var wall = Place(id: "c2", name: "Wall case", kind: .display, shape: DisplayCase.grid(rows: 6, cols: 10), sortOrder: 3, createdAt: .now)
        wall.plan = PocketPlan((13...44).map { PlannedCard(cardId: "swsh7-\($0)") })
        let one = Place(id: "c3", name: "A very long name for one card", kind: .display, shape: DisplayCase.grid(rows: 1, cols: 1), sortOrder: 4, createdAt: .now)
        for p in [binder, small, shelf, wall, one] { _ = await model.savePlace(p) }

        let list = (50...62).map { DeckLine(cardId: "swsh7-\($0)", qty: 4) }
        let deck = await model.createDeck(name: "Forest", box: DeckBox(cover: "swsh7-53", list: list))
        ids["deck"] = deck
        for c in 50...59 { try await add(c, qty: c % 4 + 1, group: deck) }
        let planned = await model.createDeck(name: "Planned", box: DeckBox(symbol: "bolt.fill"))
        ids["planned"] = planned
        await pause(0.5)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        UserDefaults.standard.removeObject(forKey: "hasCards")
        UserDefaults.standard.removeObject(forKey: TinLayout.storageKey)
        try store?.close()
    }

    // MARK: Showing and keeping

    private func show(_ nav: Nav, dark: Bool = false, type: DynamicTypeSize = .large, hides: Bool = false, width: CGFloat? = nil) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        window = UIWindow(windowScene: scene)
        if let width { window.frame = CGRect(x: 0, y: 0, width: width, height: 1100) }
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: Host(nav: nav, model: model, store: store, type: type, hides: hides))
        window.makeKeyAndVisible()
    }

    private func picture(scale: CGFloat = 2, updates: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: updates)
        }
    }

    private func keep(_ image: UIImage, _ name: String) {
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Scrolls the tallest scroll view on screen.
    private func scroll(to y: CGFloat) async {
        func all(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        let views = window.subviews.flatMap(all)
        views.max { $0.contentSize.height < $1.contentSize.height }?.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        await pause(0.6)
    }

    private func film(_ name: String, _ change: () -> Void) async {
        var frames: [(Double, UIImage)] = []
        let start = Date()
        change()
        for _ in 0..<12 {
            await pause(0.03)
            frames.append((Date().timeIntervalSince(start), picture(scale: 0.6, updates: false)))
        }
        let w = window.bounds.width * 0.6, h = window.bounds.height * 0.6
        let strip = UIGraphicsImageRenderer(size: CGSize(width: w * 6, height: (h + 14) * 2)).image { _ in
            for (i, f) in frames.enumerated() {
                let at = CGPoint(x: CGFloat(i % 6) * w, y: CGFloat(i / 6) * (h + 14))
                f.1.draw(in: CGRect(x: at.x + 1, y: at.y + 14, width: w - 2, height: h))
                (String(format: "%.2f s", f.0) as NSString).draw(at: at, withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.red])
            }
        }
        keep(strip, name)
    }

    // MARK: Pictures

    func testTheTinTab() async throws {
        for (name, dark, type, hides) in [("light", false, DynamicTypeSize.large, false), ("dark", true, .large, false),
                                          ("large-type", false, .accessibility2, true)] {
            try show(Nav(), dark: dark, type: type, hides: hides)
            await pause(name == "light" ? 8 : 3)
            keep(picture(), "tin-\(name)-1")
            await scroll(to: 640); keep(picture(), "tin-\(name)-2")
            await scroll(to: 1250); keep(picture(), "tin-\(name)-3")
        }
        UserDefaults.standard.set("news", forKey: TinLayout.storageKey)
        try show(Nav())
        await pause(2.5)
        keep(picture(), "tin-news-1")
        await scroll(to: 700); keep(picture(), "tin-news-2")
    }

    func testWhatEachOneOpensTo() async throws {
        let eevee = try XCTUnwrap(ids["Eevee friends"]), deck = try XCTUnwrap(ids["deck"]), planned = try XCTUnwrap(ids["planned"])
        let screens: [(String, AnyHashable)] = [("divider", eevee), ("binder", BinderRoute(id: "b1")), ("binder-small", BinderRoute(id: "b2")),
                                                ("case", BinderRoute(id: "c1")), ("case-wide", BinderRoute(id: "c2")),
                                                ("case-one", BinderRoute(id: "c3")), ("deck", deck), ("deck-planned", planned)]
        for (look, dark, type, hides) in [("light", false, DynamicTypeSize.large, false), ("dark", true, .large, false),
                                          ("large-type", false, .accessibility2, true)] {
            for (name, route) in screens {
                let nav = Nav()
                try show(nav, dark: dark, type: type, hides: hides)
                await pause(0.4)
                if let id = route.base as? String { nav.path.append(id) } else if let b = route.base as? BinderRoute { nav.path.append(b) }
                await pause(look == "light" ? 4 : 2)
                keep(picture(), "open-\(name)-\(look)")
                if name == "divider" || name == "deck" { await scroll(to: 420); keep(picture(), "open-\(name)-\(look)-2") }
            }
        }
    }

    func testOpeningThroughTheZoom() async throws {
        let divider = try XCTUnwrap(model.dividers.first { $0.id == ids["Eevee friends"] })
        let deck = try XCTUnwrap(model.decks.first { $0.id == ids["deck"] })
        for name in ["divider", "deck", "binder", "case"] {
            let nav = Nav(), zoom = TinZoom()
            try show(nav)
            window.rootViewController = UIHostingController(rootView: ZoomHost(nav: nav, model: model, store: store, zoom: zoom,
                                                                               divider: divider, deck: deck))
            await pause(1.5)
            await film("film-zoom-\(name)-open") {
                switch name {
                case "binder": zoom.route = .binder("b1"); nav.path.append(BinderRoute(id: "b1"))
                case "case": zoom.route = .binder("c1"); nav.path.append(BinderRoute(id: "c1"))
                case "deck": zoom.route = .divider(deck.id); nav.path.append(deck.id)
                default: zoom.route = .divider(divider.id); nav.path.append(divider.id)
                }
            }
            await pause(1.5)
            await film("film-zoom-\(name)-back") { nav.path.removeLast() }
            await pause(0.5)
        }
    }

    func testOpeningAndGoingBack() async throws {
        let eevee = try XCTUnwrap(ids["Eevee friends"]), deck = try XCTUnwrap(ids["deck"])
        for (name, id) in [("divider", eevee), ("deck", deck), ("binder", "")] {
            let nav = Nav()
            try show(nav)
            await pause(2.5)
            await film("film-\(name)-open") {
                if name == "binder" { nav.path.append(BinderRoute(id: "b1")) }
                else if name == "case" { nav.path.append(BinderRoute(id: "c1")) }
                else { nav.path.append(id) }
            }
            await pause(2)
            if name == "binder" {
                // Half a page over.
                func all(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
                let pages = window.subviews.flatMap(all).first { $0.contentSize.width > $0.bounds.width * 3 }
                for part in [0.2, 0.5, 0.8] {
                    pages?.setContentOffset(CGPoint(x: (pages?.bounds.width ?? 0) * part, y: 0), animated: false)
                    await pause(0.3)
                    keep(picture(), "page-turn-\(Int(part * 100))")
                }
                pages?.setContentOffset(.zero, animated: false)
                await pause(0.3)
            }
            await film("film-\(name)-back") { nav.path.removeLast() }
            await pause(1)
        }
    }
}
