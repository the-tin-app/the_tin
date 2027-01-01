import XCTest
import GRDB
@testable import TheTin

@MainActor
final class SearchModelTests: XCTestCase {
    private var store: CatalogStore!
    private var model: SearchModel!

    override func setUpWithError() throws {
        let path = try FixtureCatalog.copyToTemp()
        // Condition-only prices: swsh7-12 has no market price, just per-condition ones (Near Mint
        // among them); swsh7-TG20 has no Near Mint row. swsh7-215 has a market price AND a
        // condition one, to prove the market price still wins.
        try DatabaseQueue(path: path).write { db in
            try db.execute(sql: """
                INSERT INTO price_by_condition VALUES ('swsh7-12', 'Near Mint', 4.25, '2026-12-24');
                INSERT INTO price_by_condition VALUES ('swsh7-12', 'Lightly Played', 3.10, '2026-12-24');
                INSERT INTO price_by_condition VALUES ('swsh7-TG20', 'Lightly Played', 7.00, '2026-12-24');
                INSERT INTO price_by_condition VALUES ('swsh7-TG20', 'Damaged', 2.00, '2026-12-24');
                INSERT INTO price_by_condition VALUES ('swsh7-215', 'Near Mint', 80.00, '2026-12-24');
                """)
        }
        store = try CatalogStore(path: path)
        model = SearchModel(store: store)
    }

    override func tearDownWithError() throws { try store?.close() }

    func testTypingRunsSearchAndLoadsPrices() {
        model.text = "ray"
        XCTAssertEqual(model.results.map(\.id), ["swsh7-215"])
        XCTAssertEqual(model.prices["swsh7-215"], 92.5)
    }

    func testTranslatedNameFindsCardWithItsPriceAndCaption() {
        model = SearchModel(store: store) { TranslatedNameIndex(names: CardNames(names: ["swsh7-215": [.de: "Himmelsdrache"]])) }
        model.text = "himmels"
        XCTAssertEqual(model.results.map(\.id), ["swsh7-215"])
        XCTAssertEqual(model.prices["swsh7-215"], 92.5)
        XCTAssertEqual(model.translatedNames["swsh7-215"], "Himmelsdrache (German)")
        model.text = "ray"
        XCTAssertEqual(model.results.map(\.id), ["swsh7-215"])
        XCTAssertTrue(model.translatedNames.isEmpty)
        model.text = "himmels"
        model.text = ""
        XCTAssertTrue(model.translatedNames.isEmpty)
    }

    func testATypoSuggestsOnceTypingStopsAndOnlyForTheLastText() async throws {
        model = SearchModel(store: store, suggestionPause: .milliseconds(1)) { .empty }
        model.text = "charzrad"
        XCTAssertTrue(model.suggestions.isEmpty, "never on the keystroke itself")
        for _ in 0..<200 where model.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.suggestions, ["Charizard"])
        model.text = model.suggestions[0]
        XCTAssertEqual(model.results.map(\.id), ["swsh7-TG20"])
        XCTAssertTrue(model.suggestions.isEmpty)
        model.text = "pikahcu"
        model.text = ""
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.suggestions.isEmpty)
    }

    func testClearingTextClearsResults() {
        model.text = "ray"
        model.text = ""
        XCTAssertTrue(model.results.isEmpty)
    }

    func testHPFilterQuery() {
        model.text = "hp:60"
        // Both hp-60 Pikachus: the sv1 print and the svp-025 promo.
        XCTAssertEqual(Set(model.results.map(\.id)), ["sv1-25", "svp-025"])
    }

    // TestFlight 57: the Search screen opens on "Recently viewed", and every row there said
    // "no data" — the view passed `price: nil` for recents, because `prices` only covers a query.
    func testRecentsCarryTheirPrices() {
        model.loadRecents(ids: ["swsh7-94", "swsh7-215"])
        XCTAssertEqual(model.recents.map(\.id), ["swsh7-94", "swsh7-215"])
        XCTAssertEqual(model.recentPrices["swsh7-94"], 30.1)
        XCTAssertEqual(model.recentPrices["swsh7-215"], 92.5)
    }

    func testRecentsKeepViewOrderAndDropMissingCards() {
        model.loadRecents(ids: ["swsh7-215", "gone-1", "sv1-25"])
        XCTAssertEqual(model.recents.map(\.id), ["swsh7-215", "sv1-25"])
        XCTAssertNil(model.recentPrices["gone-1"])
    }

    func testCardTheCatalogDroppedHasNoRowAndNoPrice() {
        model.loadRecents(ids: ["no-such-card"])
        XCTAssertTrue(model.recents.isEmpty)
        XCTAssertNil(model.recentPrices["no-such-card"])
    }

    // Cards priced only by condition said "no data" in search and a price everywhere else.
    func testConditionOnlyCardFallsBackToNearMint() {
        model.loadRecents(ids: ["swsh7-12"])
        XCTAssertEqual(model.recentPrices["swsh7-12"], 4.25)
    }

    func testConditionOnlyCardWithoutNearMintUsesItsHighestConditionPrice() {
        model.loadRecents(ids: ["swsh7-TG20"])
        XCTAssertEqual(model.recentPrices["swsh7-TG20"], 7.00)
    }

    func testMarketPriceStillWinsOverConditionPrices() {
        model.loadRecents(ids: ["swsh7-215"])
        XCTAssertEqual(model.recentPrices["swsh7-215"], 92.5)
    }

    func testTypedResultsUseTheSameFallback() throws {
        let card = try XCTUnwrap(try store.cards(ids: ["swsh7-12"]).first)
        model.text = card.name
        XCTAssertTrue(model.results.contains { $0.id == "swsh7-12" })
        XCTAssertEqual(model.prices["swsh7-12"], 4.25)
    }

    func testNoRecentsIsEmpty() {
        model.loadRecents(ids: [])
        XCTAssertTrue(model.recents.isEmpty)
        XCTAssertTrue(model.recentPrices.isEmpty)
    }
}
