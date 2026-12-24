import XCTest
@testable import TheTin

@MainActor
final class SearchModelTests: XCTestCase {
    private var store: CatalogStore!
    private var model: SearchModel!

    override func setUpWithError() throws {
        store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        model = SearchModel(store: store)
    }

    override func tearDownWithError() throws { try store?.close() }

    func testTypingRunsSearchAndLoadsPrices() {
        model.text = "ray"
        XCTAssertEqual(model.results.map(\.id), ["swsh7-215"])
        XCTAssertEqual(model.prices["swsh7-215"]?.rawUsd, 92.5)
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

    func testUnpricedRecentHasNoPriceRatherThanAWrongOne() {
        // swsh7-12 is in the catalog with no price_latest row: honest "no data", not 0.
        model.loadRecents(ids: ["swsh7-12"])
        XCTAssertEqual(model.recents.map(\.id), ["swsh7-12"])
        XCTAssertNil(model.recentPrices["swsh7-12"])
    }

    func testNoRecentsIsEmpty() {
        model.loadRecents(ids: [])
        XCTAssertTrue(model.recents.isEmpty)
        XCTAssertTrue(model.recentPrices.isEmpty)
    }
}
