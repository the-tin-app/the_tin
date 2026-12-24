import XCTest
@testable import TheTin

final class ShowAndOpeningTests: XCTestCase {
    func testShowOfferAndBudget() {
        XCTAssertEqual(ShowMath.offer(market: 10, percent: 80, qty: 3), 24)
        XCTAssertEqual(ShowMath.offer(market: 9.99, percent: 70, qty: 1), 6.99)
        XCTAssertNil(ShowMath.offer(market: nil, percent: 80, qty: 1), "an unpriced card is never offered $0")
        let t = ShowMath.totals(lines: [(10, 2), (nil, 1), (50, 1)], percent: 80, budget: 50)
        XCTAssertEqual(t.market, 70)
        XCTAssertEqual(t.offer, 56)
        XCTAssertEqual(t.unpriced, 1)
        XCTAssertEqual(t.left, -6)
    }

    func testBoxCostSplitsToTheCent() {
        let shares = OpeningLog.shares(boxCost: 10, pulls: 3)!
        XCTAssertEqual(shares, [3.34, 3.33, 3.33])
        XCTAssertEqual(shares.reduce(0, +), 10, accuracy: 0.0001)
        XCTAssertNil(OpeningLog.shares(boxCost: nil, pulls: 3))
    }

    func testOpeningOneOfAStackSplitsItOff() {
        let box = SealedEntry(id: "b", productId: 1, qty: 3, pricePaid: 300, addedAt: Date(timeIntervalSince1970: 0))
        let (rest, opened) = OpeningLog.open(box, at: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(rest?.qty, 2)
        XCTAssertEqual(rest?.pricePaid, 200)
        XCTAssertEqual(opened.qty, 1)
        XCTAssertEqual(opened.pricePaid, 100)
        XCTAssertTrue(opened.isOpened)
        XCTAssertTrue(opened.isSold, "an opened box no longer counts as sealed you own")
        XCTAssertNotEqual(opened.id, box.id)

        let single = SealedEntry(id: "s", productId: 1, qty: 1, pricePaid: 50, addedAt: Date(timeIntervalSince1970: 0))
        let (none, same) = OpeningLog.open(single, at: Date())
        XCTAssertNil(none)
        XCTAssertEqual(same.id, "s")
        XCTAssertEqual([single, same].boxCount, 1)
    }

    func testOldSealedDecodesUnopened() throws {
        let s = try JSONDecoder().decode(SealedEntry.self,
                                         from: Data(#"{"id":"s","productId":1,"qty":1,"addedAt":0}"#.utf8))
        XCTAssertFalse(s.isOpened)
    }

    func testTipsUseThisCardsPopulationAndLabelTheirBasis() {
        let rows = [
            PopulationRow(grader: "PSA", grade: "10", count: 30, gemRate: nil, totalPopulation: 100),
            PopulationRow(grader: "PSA", grade: "9", count: 40, gemRate: nil, totalPopulation: 100),
            PopulationRow(grader: "PSA", grade: "7", count: 10, gemRate: nil, totalPopulation: 100),
            PopulationRow(grader: "PSA", grade: "5", count: 20, gemRate: nil, totalPopulation: 100),
        ]
        let tips = GradingTips.forCard(psa: rows, year: 1999)
        XCTAssertEqual(tips.first?.basis, .thisCard)
        XCTAssertTrue(tips.first!.text.contains("30%") && tips.first!.text.contains("80%"), tips.first!.text)
        XCTAssertTrue(tips.contains { $0.basis == .ruleOfThumb && $0.text.hasPrefix("Older cards") })
        XCTAssertFalse(tips.contains { $0.text.contains("hard to get") }, "replaced by the card's own figures")
        let few = GradingTips.forCard(psa: [PopulationRow(grader: "PSA", grade: "10", count: 3, gemRate: nil, totalPopulation: 5)], year: 2023)
        XCTAssertTrue(few.first!.text.contains("too few"))
        XCTAssertTrue(few.contains { $0.text.hasPrefix("Modern cards") })
    }
}
