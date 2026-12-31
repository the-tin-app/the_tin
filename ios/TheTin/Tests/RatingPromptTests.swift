import XCTest
@testable import TheTin

private struct StubStore: TipStore {
    func options() async throws -> [TipOption] {
        [TipOption(id: "a", title: "A", price: "$2.99", isRecurring: false, sortValue: 2.99)]
    }
    func purchase(_ option: TipOption) async throws -> TipOutcome { .thanked }
}

@MainActor
final class RatingPromptTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var defaults: UserDefaults!
    private var cards = 25
    private var visit = AskVisit()

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "RatingPromptTests-\(UUID().uuidString)")
        cards = 25
        visit = AskVisit()
        defaults.set(SupportAsk.minActiveDays, forKey: SupportAsk.activeDaysKey)
    }

    private func make(version: String = "1.0.9") -> RatingPromptModel {
        RatingPromptModel(defaults: defaults, now: { [unowned self] in clock },
                          cardCount: { [unowned self] in cards }, visit: visit, version: version)
    }

    private func tipNote() -> SupportPromptModel {
        SupportPromptModel(tipJar: TipJarModel(store: StubStore()), defaults: defaults,
                           now: { [unowned self] in clock }, cardCount: { [unowned self] in cards },
                           visit: visit)
    }

    func testAGoodScanSessionAsks() {
        let r = make()
        XCTAssertTrue(r.scanSessionFinished(filed: 3, failed: 0))
        XCTAssertEqual(r.lastRequest, clock)
        XCTAssertEqual(defaults.string(forKey: RatingPromptModel.lastVersionKey), "1.0.9")
        XCTAssertTrue(visit.askShown)
    }

    func testTooFewCardsFiledOrAFailureIsNotAGoodSession() {
        let r = make()
        XCTAssertFalse(r.scanSessionFinished(filed: RatingPromptModel.minFiled - 1, failed: 0))
        XCTAssertFalse(r.scanSessionFinished(filed: 8, failed: 1))
        XCTAssertNil(r.lastRequest)
        XCTAssertFalse(visit.askShown)
    }

    func testSameWaitAsTheTipNote() {
        defaults.set(SupportAsk.minActiveDays - 1, forKey: SupportAsk.activeDaysKey)
        XCTAssertFalse(make().scanSessionFinished(filed: 5, failed: 0))
        defaults.set(SupportAsk.minActiveDays, forKey: SupportAsk.activeDaysKey)
        cards = SupportAsk.minCards - 1
        XCTAssertFalse(make().scanSessionFinished(filed: 5, failed: 0))
    }

    func testOncePerVersionAndAtMostEvery120Days() {
        XCTAssertTrue(make().scanSessionFinished(filed: 3, failed: 0))
        visit.newVisit()
        // Same version, even a year later: no.
        clock += 365 * 86_400
        XCTAssertFalse(make().scanSessionFinished(filed: 3, failed: 0))
        // A new version, but within 120 days of the last ask: no.
        let asked = Date(timeIntervalSince1970: 1_900_000_000)
        defaults.set(asked.timeIntervalSince1970, forKey: RatingPromptModel.lastRequestKey)
        clock = asked + 119 * 86_400
        XCTAssertFalse(make(version: "1.1").scanSessionFinished(filed: 3, failed: 0))
        // A new version after 120 days: yes.
        clock = asked + 120 * 86_400
        XCTAssertTrue(make(version: "1.1").scanSessionFinished(filed: 3, failed: 0))
    }

    func testNoRatingInAVisitThatShowedATipNote() async {
        let note = tipNote()
        await note.offer(.portfolioValue)
        XCTAssertEqual(note.current, .portfolioValue)
        XCTAssertFalse(make().scanSessionFinished(filed: 5, failed: 0))
        // Next visit it may ask.
        visit.newVisit()
        XCTAssertTrue(make().scanSessionFinished(filed: 5, failed: 0))
    }

    func testNoTipNoteInAVisitThatAskedForARating() async {
        XCTAssertTrue(make().scanSessionFinished(filed: 5, failed: 0))
        let note = tipNote()
        await note.offer(.scanFiled)
        XCTAssertNil(note.current)
        // The tip note's slot wasn't spent: next visit it shows.
        visit.newVisit()
        await note.offer(.scanFiled)
        XCTAssertEqual(note.current, .scanFiled)
    }

    func testShowRatingRequestSkipsEveryRuleOnce() {
        XCTAssertTrue(make().scanSessionFinished(filed: 3, failed: 0))   // version spent, visit spent
        TestingTools.showRatingRequest(defaults: defaults)
        cards = 0
        XCTAssertTrue(make().scanSessionFinished(filed: 1, failed: 1))
        XCTAssertFalse(defaults.bool(forKey: RatingPromptModel.forcedKey))
        XCTAssertFalse(make().scanSessionFinished(filed: 1, failed: 1))
    }

    func testResetToFirstLaunchLetsItAskAgain() {
        XCTAssertTrue(make().scanSessionFinished(filed: 3, failed: 0))
        visit.newVisit()
        TestingTools.showRatingRequest(defaults: defaults)
        TestingTools.resetToFirstLaunch(defaults: defaults)
        defaults.removeObject(forKey: TestingTools.tipsResetPendingKey)
        XCTAssertNil(make().lastRequest)
        XCTAssertFalse(defaults.bool(forKey: RatingPromptModel.forcedKey))
        // Reset also zeroes the days of use, so the wait applies again.
        XCTAssertFalse(make().scanSessionFinished(filed: 3, failed: 0))
        defaults.set(SupportAsk.minActiveDays, forKey: SupportAsk.activeDaysKey)
        XCTAssertTrue(make().scanSessionFinished(filed: 3, failed: 0))
    }
}
