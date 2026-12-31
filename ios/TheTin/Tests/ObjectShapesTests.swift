import XCTest
@testable import TheTin

/// The arithmetic behind the four objects on the Tin tab (DESIGN.md §5).
final class ObjectShapesTests: XCTestCase {
    // MARK: Display cases

    func testACaseFillsTheWidthItIsGiven() {
        for (rows, cols) in [(1, 1), (2, 3), (4, 5), (10, 10)] {
            let m = CaseMetrics.fitting(rows: rows, cols: cols, width: 360, rim: 10, plate: 34)
            XCTAssertEqual(m.width, 360, accuracy: 0.01, "\(rows) by \(cols)")
            XCTAssertGreaterThan(m.card, 0)
        }
    }

    /// The shelf gives every case the same height, whatever its shape, and none is wider than asked.
    func testACaseOnTheShelfStaysInsideItsHeight() {
        for rows in 1...10 {
            for cols in 1...10 {
                let m = CaseMetrics.fitting(rows: rows, cols: cols, width: 300, height: 190)
                // The glass shelves are never thinner than two points, which a tiny case may add up.
                let slack = Double(rows) * 2
                XCTAssertLessThanOrEqual(m.height, 190 + slack + 0.01, "\(rows) by \(cols)")
                XCTAssertLessThanOrEqual(m.width, 300.01, "\(rows) by \(cols)")
            }
        }
    }

    func testACaseKeepsItsShape() {
        let wide = CaseMetrics.fitting(rows: 1, cols: 6, width: 300, height: 190)
        let tall = CaseMetrics.fitting(rows: 4, cols: 2, width: 300, height: 190)
        XCTAssertGreaterThan(wide.width, wide.height)
        XCTAssertGreaterThan(tall.height, tall.width)
    }

    func testArtOnlyWhereItCanBeSeen() {
        XCTAssertTrue(CaseMetrics.fitting(rows: 2, cols: 3, width: 300, height: 190).showsArt)
        XCTAssertFalse(CaseMetrics.fitting(rows: 10, cols: 10, width: 300, height: 190).showsArt)
    }

    func testNoRoomIsNotACrash() {
        let m = CaseMetrics.fitting(rows: 0, cols: 0, width: 0, height: 0)
        XCTAssertEqual(m.rows, 1)
        XCTAssertEqual(m.cols, 1)
        XCTAssertEqual(m.card, 1)
    }

    // MARK: Binders

    func testMorePagesMakeAThickerBinderUpToALimit() {
        let edges = (0...40).map { BinderThickness.edges(pages: $0) }
        XCTAssertEqual(edges, edges.sorted(), "a page more never makes it thinner")
        XCTAssertEqual(edges.first, 3)
        XCTAssertEqual(edges.last, 9)
        XCTAssertGreaterThan(BinderThickness.edges(pages: 10), BinderThickness.edges(pages: 2))
        XCTAssertEqual(BinderThickness.edges(pages: -1), 3)
    }

    // MARK: Decks

    private func copy(_ id: String, _ card: String, qty: Int = 1, sold: Bool = false) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: "d", qty: qty, condition: "NM", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0))
        if sold { e.soldAt = Date(timeIntervalSince1970: 1) }
        return e
    }

    private func line(_ card: String, wants: Int, here: Int) -> DeckStatus.Line {
        DeckStatus.Line(line: DeckLine(cardId: card, qty: wants), here: here)
    }

    func testCopiesOfOneCardMakeOnePileInTheOrderGiven() {
        let piles = DeckPile.of([copy("1", "b", qty: 2), copy("2", "a"), copy("3", "b")], list: [])
        XCTAssertEqual(piles.map(\.cardId), ["b", "a"])
        XCTAssertEqual(piles.map(\.badge), ["3", "1"])
        XCTAssertTrue(piles.allSatisfy(\.isComplete))
    }

    func testTheListAddsWhatIsStillMissing() {
        let piles = DeckPile.of([copy("1", "a", qty: 2)], list: [line("a", wants: 4, here: 2), line("b", wants: 3, here: 0)])
        XCTAssertEqual(piles, [DeckPile(cardId: "a", here: 2, want: 4), DeckPile(cardId: "b", here: 0, want: 3)])
        XCTAssertEqual(piles.map(\.badge), ["2/4", "0/3"])
    }

    /// The box holds another print of the card the list names. The line is met, so nothing is missing,
    /// and the pile shows the print that is really there.
    func testAReprintMeetsItsLine() {
        let piles = DeckPile.of([copy("1", "reprint", qty: 2)], list: [line("a", wants: 2, here: 2)])
        XCTAssertEqual(piles, [DeckPile(cardId: "reprint", here: 2, want: 2)])
    }

    /// The header says how many cards are in the box, so the piles have to add up to it.
    func testThePilesAddUpToTheBox() {
        let box = [copy("1", "a", qty: 4), copy("2", "b"), copy("3", "c", qty: 7), copy("4", "a", sold: true)]
        let piles = DeckPile.of(box, list: [line("a", wants: 2, here: 2), line("z", wants: 1, here: 0)])
        XCTAssertEqual(piles.reduce(0) { $0 + $1.here }, 12)
    }

    // MARK: The Tin tab's own setting

    /// Build 67 kept the tab's layout under the same key as a divider's list or grid, so picking one
    /// forgot the other.
    func testTheTabsLayoutHasItsOwnKey() {
        XCTAssertNotEqual(TinLayout.storageKey, "tinLayout")
    }
}
