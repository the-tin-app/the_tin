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
        XCTAssertEqual(doors.hidden, [.wishlist, .forTrade])
        XCTAssertEqual(TinDoors.rows(doors.shown), [])
    }

    func testTheFirstOfAThingBringsItsTile() {
        XCTAssertEqual(TinDoors(forTrade: 1).shown, [.forTrade])
        XCTAssertEqual(TinDoors(wishlist: 1, wishlistCards: 1).shown, [.wishlist, .watching])
    }

    func testEveryDoorIsShownOrListedExceptWatchingWithNothingToWatch() {
        for doors in [TinDoors(), TinDoors(forTrade: 5), TinDoors(wishlist: 3, wishlistCards: 2, forTrade: 1)] {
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
        let doors = TinDoors(wishlist: 74, wishlistCards: 72, forTrade: 9)
        XCTAssertEqual(TinDoor.allCases.map(doors.count), [74, nil, 9])
    }

    func testTileRows() {
        XCTAssertEqual(TinDoors.rows(TinDoor.allCases).map(\.count), [3])
        XCTAssertEqual(TinDoors.rows([.wishlist, .forTrade], largeType: true).map(\.count), [1, 1])
    }

    // MARK: Dragging a divider

    private func slot(_ y: Double, now: Int, count: Int = 5) -> Int {
        DividerOrder.slot(at: y, height: Double(count) * 100, count: count, now: now)
    }

    func testAPointDownTheTinIsAPlaceInTheOrder() {
        XCTAssertEqual(slot(50, now: 4), 0)
        XCTAssertEqual(slot(250, now: 0), 2)
        XCTAssertEqual(slot(499, now: 0), 4)
        XCTAssertEqual(slot(-80, now: 3), 0, "above the tin is the first place")
        XCTAssertEqual(slot(900, now: 3), 4, "below it is the last")
        XCTAssertEqual(DividerOrder.slot(at: 5, height: 0, count: 5, now: 2), 2, "nothing laid out yet")
    }

    func testAFingerRestingOnTheLineDoesNotSendThemBackAndForth() {
        var now = 1
        var changes = 0
        for y in [195.0, 203, 198, 206, 199, 210, 194, 208] {
            let next = slot(y, now: now)
            if next != now { changes += 1; now = next }
        }
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(slot(216, now: 1), 2, "clearly past it does move")
        XCTAssertEqual(slot(190, now: 2), 2)
        XCTAssertEqual(slot(184, now: 2), 1)
    }

    /// The strips are only drawn out of the way while one is held. What you see then has to be the
    /// order that is saved, for every strip and every place.
    func testWhatIsDrawnDuringAMoveIsTheOrderThatIsSaved() {
        for count in [2, 3, 6, 15] {
            let ids = (0..<count).map(String.init)
            for from in 0..<count {
                for to in 0..<count {
                    let drawn = ids.indices.map { $0 + DividerOrder.shift(at: $0, from: from, to: to) }
                    XCTAssertEqual(Set(drawn), Set(0..<count), "two strips in one place")
                    let seen = ids.indices.sorted { drawn[$0] < drawn[$1] }.map { ids[$0] }
                    XCTAssertEqual(seen, DividerOrder.moving(ids[from], to: to, in: ids))
                }
            }
        }
    }

    func testMovingADividerKeepsTheOthersInOrder() {
        let ids = ["a", "b", "c", "d"]
        XCTAssertEqual(DividerOrder.moving("a", to: 2, in: ids), ["b", "c", "a", "d"])
        XCTAssertEqual(DividerOrder.moving("d", to: 0, in: ids), ["d", "a", "b", "c"])
        XCTAssertEqual(DividerOrder.moving("b", to: 1, in: ids), ids)
        XCTAssertEqual(DividerOrder.moving("a", to: 9, in: ids), ["b", "c", "d", "a"])
        XCTAssertEqual(DividerOrder.moving("gone", to: 1, in: ids), ids)
    }

    func testMovingOnePlaceStopsAtTheEnds() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(DividerOrder.stepping("b", .up, in: ids), ["b", "a", "c"])
        XCTAssertEqual(DividerOrder.stepping("b", .down, in: ids), ["a", "c", "b"])
        XCTAssertNil(DividerOrder.stepping("a", .up, in: ids))
        XCTAssertNil(DividerOrder.stepping("c", .down, in: ids))
        XCTAssertNil(DividerOrder.stepping("gone", .up, in: ids))
        XCTAssertNil(DividerOrder.stepping("a", .down, in: ["a"]), "nowhere to go")
    }

    func testTheNewPlaceIsSaidOutLoud() {
        XCTAssertEqual(DividerOrder.spoken("Trainers", .up, id: "b", in: ["b", "a", "c"]), "Trainers moved up, now 1 of 3.")
        XCTAssertEqual(DividerOrder.spoken("Trainers", .down, id: "b", in: ["a", "c", "b"]), "Trainers moved down, now 3 of 3.")
    }

    /// The finger stays put while the others make room; the order must settle, not flicker.
    func testHoldingStillSettles() {
        for now in 0..<5 {
            for y in stride(from: 5.0, to: 500, by: 15) {
                let there = slot(y, now: now)
                XCTAssertEqual(slot(y, now: there), there)
            }
        }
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
