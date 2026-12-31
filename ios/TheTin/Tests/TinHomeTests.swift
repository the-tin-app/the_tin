import XCTest
@testable import TheTin

/// What the Tin tab shows: which parts are hidden because nobody uses them, and what counts as news.
final class TinHomeTests: XCTestCase {

    // MARK: Layout

    func testCardsFirstIsTheDefaultAndSurvivesAnUnknownSetting() {
        XCTAssertEqual(TinLayout.allCases, [.cards, .news])
        XCTAssertEqual(TinLayout(rawValue: "news"), .news)
        // `@AppStorage` falls back to its default for a raw value it can't read.
        XCTAssertNil(TinLayout(rawValue: "places"))
    }

    // MARK: Doors

    func testANewTinHasNoTilesButEveryScreenIsInTheMenu() {
        let doors = TinDoors()
        XCTAssertEqual(doors.shown, [])
        XCTAssertEqual(doors.hidden, [.binders, .displayCases, .wishlist, .forTrade])
        XCTAssertEqual(TinDoors.rows(doors.shown), [])
    }

    func testTheFirstOfAThingBringsItsTile() {
        XCTAssertEqual(TinDoors(binders: 1).shown, [.binders])
        XCTAssertEqual(TinDoors(displayCases: 1).shown, [.displayCases])
        XCTAssertEqual(TinDoors(forTrade: 1).shown, [.forTrade])
        XCTAssertEqual(TinDoors(wishlist: 1, wishlistCards: 1).shown, [.wishlist, .watching])
    }

    func testEveryDoorIsShownOrListedExceptWatchingWithNothingToWatch() {
        for doors in [TinDoors(), TinDoors(binders: 2, forTrade: 5),
                      TinDoors(binders: 1, displayCases: 1, wishlist: 3, wishlistCards: 2, forTrade: 1)] {
            var all = Set(doors.shown + doors.hidden)
            all.insert(.watching)
            XCTAssertEqual(all, Set(TinDoor.allCases))
            XCTAssertTrue(Set(doors.shown).isDisjoint(with: doors.hidden))
        }
    }

    func testWatchingNeedsAWishlistCardAndPrices() {
        // Only sets being completed: a wishlist, but no card for Watching to talk about.
        XCTAssertEqual(TinDoors(wishlist: 2, wishlistCards: 0).shown, [.wishlist])
        XCTAssertEqual(TinDoors(wishlist: 2, wishlistCards: 2, hidesPrices: true).shown, [.wishlist])
    }

    func testCounts() {
        let doors = TinDoors(binders: 2, displayCases: 1, wishlist: 74, wishlistCards: 72, forTrade: 9)
        XCTAssertEqual(TinDoor.allCases.map(doors.count), [2, 1, 74, nil, 9])
    }

    func testTileRows() {
        XCTAssertEqual(TinDoors.rows([.binders, .wishlist, .watching, .forTrade]).map(\.count), [4])
        XCTAssertEqual(TinDoors.rows(TinDoor.allCases).map(\.count), [3, 2])
        XCTAssertEqual(TinDoors.rows([.binders, .displayCases, .wishlist, .watching]).map(\.count), [2, 2])
        XCTAssertEqual(TinDoors.rows([.displayCases]).map(\.count), [1])
        XCTAssertEqual(TinDoors.rows([.binders, .wishlist], largeType: true).map(\.count), [1, 1])
    }

    // MARK: News

    private func row(_ id: String, _ impact: Double) -> Movers.Row {
        Movers.Row(cardId: id, qty: 1, value: 100, impact: impact)
    }

    func testMovesLeaveOutSmallChangeAndStopAtEight() {
        let quiet = Movers.Summary(rows: [row("a", 0.2), row("b", -0.49)])
        XCTAssertEqual(TinNews.moves(quiet), [])
        let busy = Movers.Summary(rows: (0..<20).map { row("c\($0)", Double(40 - $0)) } + [row("z", -0.6)])
        XCTAssertEqual(TinNews.moves(busy).map(\.cardId), (0..<8).map { "c\($0)" })
        XCTAssertEqual(TinNews.moves(Movers.Summary(rows: [row("down", -12)])).map(\.cardId), ["down"])
        XCTAssertEqual(TinNews.moves(Movers.Summary()), [])
    }

    func testAddedThisWeekIsSevenDaysNewestFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ id: String, daysAgo: Double) -> CollectionEntry {
            CollectionEntry(id: id, cardId: id, groupId: "", qty: 1, condition: nil, grade: nil, pricePaid: nil,
                            acquiredAt: nil, acquiredFrom: nil, addedAt: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let entries = [entry("old", daysAgo: 7.5), entry("mid", daysAgo: 3), entry("new", daysAgo: 0.1)]
        XCTAssertEqual(TinNews.added(entries, now: now).map(\.cardId), ["new", "mid"])
        XCTAssertEqual(TinNews.added([], now: now).count, 0)
    }

    func testDropsAreTheWishlistsOwnAndMarkATargetReached() {
        let wishlist = ["a": WantEntry(targetUsd: 20), "b": WantEntry(), "c": WantEntry(targetUsd: 5)]
        let drops = TinNews.drops(wishlist: wishlist,
                                  pct7d: ["a": -0.30, "b": -0.40, "c": 0.10, "notWanted": -0.9],
                                  usd: ["a": 18, "b": 4, "c": 9], eur: [:])
        XCTAssertEqual(drops.map(\.cardId), ["b", "a"])
        XCTAssertEqual(drops.map(\.atTarget), [false, true])
        XCTAssertEqual(TinNews.drops(wishlist: [:], pct7d: ["a": -0.3], usd: [:], eur: [:]), [])
    }

    // MARK: Spread

    func testASpreadFillsItsWidthAndKeepsItsOverlap() {
        let full = SpreadGeometry.place(count: 5, width: 160, slots: 5, fraction: 0.27, maxCard: 150)
        XCTAssertEqual(full.lefts.count, 5)
        XCTAssertEqual(full.lefts.last! + full.card.width, 160 - SpreadGeometry.inset, accuracy: 0.001)
        // Two cards lie where the first two of five would.
        let two = SpreadGeometry.place(count: 2, width: 160, slots: 5, fraction: 0.27, maxCard: 150)
        XCTAssertEqual(two.lefts, Array(full.lefts.prefix(2)))
        // Neighbours overlap, or it would be a row and not a spread.
        XCTAssertLessThan(full.lefts[1] - full.lefts[0], full.card.width)
    }

    func testASpreadStopsGrowingOnAnIPadAndSurvivesNoWidth() {
        XCTAssertEqual(SpreadGeometry.place(count: 5, width: 700, slots: 5, fraction: 0.27, maxCard: 150).card.width, 150)
        let none = SpreadGeometry.place(count: 5, width: 0, slots: 5, fraction: 0.27, maxCard: 150)
        XCTAssertEqual(none.card.width, 1)
        XCTAssertTrue(none.lefts.allSatisfy { $0 == SpreadGeometry.inset })
    }
}
