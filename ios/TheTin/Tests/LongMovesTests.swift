import GRDB
import XCTest
@testable import TheTin

/// 3–12 month windows, worked out from weekly price history.
final class LongMovesTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let asOf = Date(timeIntervalSince1970: 1_798_000_000)

    /// Weekly points going back `weeks`, newest = asOf, value from `price(weeksAgo)`.
    private func weekly(_ weeks: Int, _ price: (Int) -> Double) -> [PricePoint] {
        (0...weeks).reversed().map { w in PricePoint(date: asOf.addingTimeInterval(-Double(w * 7) * day), value: price(w)) }
    }

    func testAYearBackWhenTheHistoryReachesIt() {
        let pts = weekly(60) { $0 >= 52 ? 50 : 100 }
        let d = LongMoves.delta(pts, window: .m12, asOf: asOf)
        XCTAssertEqual(d?.pct ?? 0, 1.0, accuracy: 0.0001)
        XCTAssertEqual(d?.fromUsd, 50)
    }

    func testNoFigureWhenHistoryIsShorterThanTheWindow() {
        let pts = weekly(30) { _ in 10 }   // ~7 months
        XCTAssertNotNil(LongMoves.delta(pts, window: .m6, asOf: asOf))
        XCTAssertNil(LongMoves.delta(pts, window: .m9, asOf: asOf), "never a shorter window under a longer label")
        XCTAssertNil(LongMoves.delta(pts, window: .m12, asOf: asOf))
    }

    func testStaleSeriesAndGapsGiveNoFigure() {
        let stale = weekly(60) { _ in 10 }.map { PricePoint(date: $0.date.addingTimeInterval(-30 * day), value: $0.value) }
        XCTAssertNil(LongMoves.delta(stale, window: .m3, asOf: asOf), "a series that stopped a month ago isn't 'now'")
        // A hole around the 6-month mark wider than the tolerance.
        let holed = weekly(60) { _ in 10 }.filter { p in
            let ago = asOf.timeIntervalSince(p.date) / day
            return !(ago > 170 && ago < 200)
        }
        XCTAssertNil(LongMoves.delta(holed, window: .m6, asOf: asOf))
    }

    func testImplausibleMoveIsDropped() {
        let pts = weekly(20) { $0 >= 13 ? 1 : 100 }
        XCTAssertNil(LongMoves.delta(pts, window: .m3, asOf: asOf))
    }

    func testMyCardsCountsOnlyRawNearMintCopies() {
        func e(_ id: String, _ cond: String?, _ grade: String? = nil) -> CollectionEntry {
            CollectionEntry(id: id, cardId: id, groupId: "", qty: 1, condition: cond, grade: grade, pricePaid: nil,
                            acquiredAt: nil, acquiredFrom: nil, addedAt: .distantPast)
        }
        let d = LongDelta(pct: 1, fromUsd: 10, toUsd: 20, from: .distantPast, to: .distantPast)
        let s = LongMoves.summary(entries: [e("a", "NM"), e("b", "LP"), e("c", nil, "psa10"), e("d", nil)],
                                  value: { _ in 20 }, deltas: ["a": d, "b": d, "c": d, "d": d])
        XCTAssertEqual(Set(s.rows.map(\.cardId)), ["a", "d"])
        XCTAssertEqual(s.totalImpact, 20, accuracy: 0.001)
        XCTAssertEqual(s.totalCards, 4)
        XCTAssertEqual(s.cardsWithData, 2)
    }

    func testChartOffersOnlyRangesTheHistoryFills() {
        let latest = asOf
        let sevenMonths = latest.addingTimeInterval(-210 * day)
        XCTAssertEqual(PriceHistoryChart.TimeRange.offered(earliest: sevenMonths, latest: latest),
                       [.m1, .m3, .m6, .all])
        XCTAssertEqual(PriceHistoryChart.TimeRange.offered(earliest: latest.addingTimeInterval(-400 * day), latest: latest),
                       PriceHistoryChart.TimeRange.allCases)
    }

    func testCatalogWideLongMoversQuery() throws {
        let path = try FixtureCatalog.copyToTemp()
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"; fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.locale = Locale(identifier: "en_US_POSIX")
        do {
            let db = try DatabaseQueue(path: path)
            try db.write { db in
                try db.execute(sql: "DELETE FROM price_history")
                let end = fmt.date(from: "2026-12-21")!
                for w in 0...60 {
                    let date = fmt.string(from: end.addingTimeInterval(-Double(w * 7) * 86_400))
                    // sv1-25: 40 a year ago, 80 now → +100%. sv1-1: 26 weeks of history (reaches 6 months, not 9).
                    try db.execute(sql: "INSERT INTO price_history VALUES (?,?,?)",
                                   arguments: ["sv1-25", date, w >= 52 ? 40.0 : 80.0])
                    if w <= 26 {
                        try db.execute(sql: "INSERT INTO price_history VALUES (?,?,?)", arguments: ["sv1-1", date, 30.0])
                    }
                }
            }
        }
        let store = try CatalogStore(path: path)
        defer { try? store.close() }
        let year = try store.topLongMovers(window: .m12, minUsd: 5, limit: 10)
        XCTAssertEqual(year.map(\.cardId), ["sv1-25"])
        XCTAssertEqual(year.first?.pct ?? 0, 1.0, accuracy: 0.0001)
        XCTAssertEqual(year.first?.usd, 80)
        XCTAssertTrue(try store.topLongMovers(window: .m3, minUsd: 5, limit: 10).isEmpty,
                      "flat over 3 months: nothing to list (sv1-1 didn't move either)")
        let mine = try store.longDeltas(cardIds: ["sv1-25", "sv1-1"], window: .m6)
        XCTAssertEqual(mine["sv1-1"]?.pct, 0)
        XCTAssertNil(try store.longDeltas(cardIds: ["sv1-1"], window: .m9)["sv1-1"])
    }
}
