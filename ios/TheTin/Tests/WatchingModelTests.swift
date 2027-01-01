import XCTest
@testable import TheTin

/// The Watching screen's section rules. Only the decisions are tested here — the queries behind
/// them are `CatalogStore`'s, already covered, and a section that is purely "run this query" has
/// nothing of its own to get wrong.
final class WatchingModelTests: XCTestCase {

    /// Drops exclude hunted cards. A hunted card leads the screen already; repeating it four
    /// rows down as "biggest drop" says the same thing twice.
    func testDropsExcludeHuntedCards() {
        let entries = [
            "hunted": WantEntry(targetUsd: 100, hunt: Hunt(minCondition: .nm)),
            "plain": WantEntry(targetUsd: 100),
        ]
        XCTAssertEqual(WatchingModel.dropCandidateIds(entries: entries), ["plain"])
    }

    /// Only real drops, and capped so the section stays a summary rather than a second wishlist.
    /// The threshold is Discover's, reused rather than redefined.
    func testDropsAreThresholdedAndCapped() {
        let pcts = ["a": -0.30, "b": -0.25, "c": -0.20, "d": -0.15, "e": -0.12,
                    "f": -0.11, "g": -0.02]
        let kept = WatchingModel.rankedDrops(pct7dById: pcts)
        XCTAssertEqual(kept.count, 5)
        XCTAssertEqual(kept.first, "a", "biggest drop leads")
        XCTAssertFalse(kept.contains("g"), "-2% is not a drop")
    }

    /// ⚠️ Fractions, not whole percent. A -12% drop is -0.12; the old whole-percent reading of
    /// this column is what made Discover's Deals filter dead (see `DiscoverConstants`).
    func testTheDropThresholdIsAFractionNotWholePercent() {
        XCTAssertEqual(WatchingModel.rankedDrops(pct7dById: ["a": -0.06]), ["a"])
        XCTAssertTrue(WatchingModel.rankedDrops(pct7dById: ["a": -0.04]).isEmpty)
    }

    /// A rise is never a "drop", however large.
    func testRisesAreNeverDrops() {
        XCTAssertTrue(WatchingModel.rankedDrops(pct7dById: ["a": 0.40]).isEmpty)
    }

    /// A weekly series summarised as "up N of the last M weeks" over a fixed 8-week window,
    /// with the percentage measured across that same window so the sentence and the number
    /// describe one span.
    func testGrailTrendCountsRisingWeeksInAnEightWeekWindow() throws {
        let rising = (0..<9).map { Double(100 + $0 * 5) }   // 9 points ⇒ 8 steps, all up
        let trend = try XCTUnwrap(WatchingModel.trend(weeklyUsd: rising))
        XCTAssertEqual(trend.upWeeks, 8)
        XCTAssertEqual(trend.totalWeeks, 8)
        XCTAssertEqual(trend.pct, (140.0 - 100.0) / 100.0, accuracy: 0.0001)
    }

    /// Longer history is windowed, not averaged over everything — this section is the long view,
    /// but "the last 8 weeks" has to mean the last 8.
    func testTrendUsesOnlyTheMostRecentWindow() throws {
        let series = Array(repeating: 10.0, count: 20) + (0..<9).map { Double(100 + $0 * 5) }
        let trend = try XCTUnwrap(WatchingModel.trend(weeklyUsd: series))
        XCTAssertEqual(trend.totalWeeks, 8)
        XCTAssertEqual(trend.upWeeks, 8)
    }

    /// Not enough history is no trend at all — the section hides rather than drawing a flat line
    /// that reads as real. This is every card on the casual tier, which is every simulator.
    func testTooLittleHistoryIsNoTrend() {
        XCTAssertNil(WatchingModel.trend(weeklyUsd: [100]), "one point is not a trend")
        XCTAssertNil(WatchingModel.trend(weeklyUsd: []), "casual tier: no history at all")
    }

    /// A zero opening price can't produce a percentage — guard rather than divide.
    func testAZeroBaseIsNoTrend() {
        XCTAssertNil(WatchingModel.trend(weeklyUsd: [0, 10, 20]))
    }

    // MARK: Reached your price

    private func want(_ target: Double?, _ currency: Currency = .usd, hunt: Bool = false) -> WantEntry {
        var e = WantEntry(targetUsd: target, hunt: hunt ? Hunt(minCondition: .nm) : nil)
        e.currency = currency.stored
        return e
    }

    /// At the price counts, a hunted card counts, and each target is held against its own currency.
    func testCardsAtTheirPriceFurthestUnderFirst() {
        let entries = ["at": want(10), "under": want(10), "over": want(10), "hunted": want(100, hunt: true),
                       "euro": want(10, .eur), "none": want(nil), "unpriced": want(10), "zero": want(0)]
        let usd = ["at": 10.0, "under": 5, "over": 10.01, "hunted": 90, "euro": 1, "none": 1, "zero": 0]
        XCTAssertEqual(WatchingModel.reached(entries: entries, usd: usd, eur: ["euro": 12]), ["under", "hunted", "at"])
        XCTAssertEqual(WatchingModel.reached(entries: entries, usd: [:], eur: ["euro": 9]), ["euro"])
    }

    func testACardAtYourPriceIsNotRepeatedAmongTheDrops() {
        let news = WatchingModel.news(entries: ["a": want(10), "b": want(10), "c": want(nil, hunt: true)],
                                      pct7d: ["a": -0.3, "b": -0.2, "c": -0.4, "gone": -0.5],
                                      usd: ["a": 9, "b": 11], eur: [:])
        XCTAssertEqual(news, .init(reached: ["a"], drops: ["b"]))
    }

    // MARK: The dot

    /// It used to compare price dates alone, so every nightly update lit it for an empty screen.
    func testNothingOnTheScreenNoDot() {
        XCTAssertFalse(WatchingModel.hasUnseen(.init(), seen: nil))
        XCTAssertFalse(WatchingModel.hasUnseen(.init(), seen: "drop a"))
    }

    func testTheDotIsForWhatWasNotThereLastTime() {
        let first = WatchingModel.News(reached: ["a"], drops: ["b"])
        XCTAssertTrue(WatchingModel.hasUnseen(first, seen: nil))
        XCTAssertFalse(WatchingModel.hasUnseen(first, seen: first.stored), "visiting clears it, and tomorrow's prices alone don't bring it back")
        XCTAssertFalse(WatchingModel.hasUnseen(.init(reached: ["a"]), seen: first.stored), "one leaving is nothing new to see")
        XCTAssertTrue(WatchingModel.hasUnseen(.init(reached: ["a", "c"]), seen: first.stored))
        XCTAssertTrue(WatchingModel.hasUnseen(.init(reached: ["a", "b"]), seen: first.stored), "a drop that reached the price")
    }

    /// The tile and the screen it opens have to agree, or visiting wouldn't clear the dot.
    @MainActor func testTheTileAndTheScreenSeeTheSameNews() async throws {
        let store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        let wants = WantsModel(repo: InMemoryWantsRepository(), uid: "me")
        wants.addMany(["swsh7-215", "swsh7-94"])
        wants.update("swsh7-215") { $0.targetUsd = 100 }
        let model = WatchingModel()
        await model.load(store: store, wants: wants)
        XCTAssertEqual(model.reached.map(\.id), ["swsh7-215"])
        XCTAssertEqual(model.reached.first?.market, 92.5)
        let tile = await WatchingModel.news(wishlist: wants.entries, store: store)
        XCTAssertEqual(tile, model.news)
        try store.close()
    }
}
