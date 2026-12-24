import XCTest
@testable import TheTin

/// The view-only tin link (web viewer): what goes in it, and how the app routes one it receives.
@MainActor
final class CollectionShareTests: XCTestCase {
    func entry(_ id: String, _ card: String, group: String, qty: Int = 1, condition: String? = "NM",
               grade: String? = nil, sold: Bool = false) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: group, qty: qty, condition: condition, grade: grade,
                                pricePaid: 99, acquiredAt: nil, acquiredFrom: "Shop", addedAt: Date())
        if sold { e.soldAt = Date(); e.soldFor = 120 }
        return e
    }

    func testItemsGoDividerByDividerThenByNameWithNoPriceAndNoSoldCopies() async throws {
        let store = try FixtureCatalog.make()
        let repo = InMemoryCollectionRepository()
        try await repo.replaceAll(
            groups: [CardGroup(id: "g2", name: "Binder", sortOrder: 1, createdAt: Date()),
                     CardGroup(id: "g1", name: "Grails", sortOrder: 0, createdAt: Date())],
            entries: [entry("a", "swsh7-12", group: "g2"),
                      entry("b", "swsh7-215", group: "g1", qty: 2, condition: "LP"),
                      entry("c", "swsh7-94", group: "g1", grade: "psa9"),
                      entry("d", "swsh7-94", group: ""),
                      entry("e", "swsh7-215", group: "g2", sold: true)],
            sealed: [])
        let model = CollectionModel(repository: repo, store: store)
        await model.start()
        defer { UserDefaults.standard.removeObject(forKey: "hasCards"); try? store.close() }
        for _ in 0..<20 where model.entries.count < 4 { await Task.yield(); try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.entries.count, 4, "the model already hides sold copies; ShareItems filters too")

        let items = ShareItems.collection(model, store: store)
        XCTAssertEqual(items.map(\.c), ["swsh7-215", "swsh7-94", "swsh7-12", "swsh7-94"],
                       "Grails (order 0) by name, then Binder, then no divider; the sold copy is left out")
        XCTAssertEqual(items.map(\.b), ["Grails", "Grails", "Binder", nil])
        XCTAssertEqual(items[0].n, "Rayquaza VMAX")
        XCTAssertEqual(items[0].s, "Evolving Skies")
        XCTAssertEqual(items[0].q, 2)
        XCTAssertEqual(items[0].d, "LP")
        XCTAssertEqual(items[1].g, "Grade 9")
        XCTAssertTrue(items.allSatisfy { $0.t == nil }, "no price of any kind")

        // And the bytes: nothing about money or where a card came from reaches the link.
        let raw = String(data: try JSONEncoder().encode(ShareList.Payload(k: .collection, i: items)), encoding: .utf8)!
        for leak in ["99", "120", "Shop", "pricePaid", "soldFor"] { XCTAssertFalse(raw.contains(leak), leak) }
    }

    func testALiveCollectionLinkOpensInTheBrowserNotAScreen() async throws {
        let link = LiveShare.newLink(kind: .collection)
        let payload = ShareList.Payload(k: .collection, i: [ShareList.Item(c: "swsh7-215", q: 1, b: "Grails")])
        let blob = try LiveShare.seal(try ShareList.encodeRaw(payload), for: link)
        let model = AppModel.makeDefault(skipFirebase: true)
        model.fetchLiveShare = { _ in blob }
        let trades = model.tradeRouteToken, wants = model.wantListRouteToken
        model.handleDeepLink(link.url())
        await model.liveLinkTask?.value
        XCTAssertEqual(model.pendingExternalURL, link.url())
        XCTAssertEqual(model.tradeRouteToken, trades)
        XCTAssertEqual(model.wantListRouteToken, wants)
    }

    func testOlderPayloadsStillDecodeAndTheNewFieldsAreOptional() throws {
        let old = #"{"v":1,"k":"trade","i":[{"c":"base1-4","q":2,"d":"NM"}]}"#
        let decoded = try JSONDecoder().decode(ShareList.Payload.self, from: Data(old.utf8))
        XCTAssertNil(decoded.i[0].g)
        XCTAssertNil(decoded.i[0].b)
        let encoded = String(data: try JSONEncoder().encode(decoded), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("\"b\""), "nil fields stay out of want and trade links")
    }
}
