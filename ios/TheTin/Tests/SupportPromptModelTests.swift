import XCTest
@testable import TheTin

private struct StubStore: TipStore {
    var list: [TipOption] = [TipOption(id: "a", title: "A", price: "$2.99", isRecurring: false, sortValue: 2.99)]
    func options() async throws -> [TipOption] { list }
    func purchase(_ option: TipOption) async throws -> TipOutcome { .thanked }
}

@MainActor
final class SupportPromptModelTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var defaults: UserDefaults!
    private var cards = 25

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "SupportPromptModelTests-\(UUID().uuidString)")
        cards = 25
        // Past SupportAsk's wait unless a test says otherwise.
        defaults.set(SupportAsk.minActiveDays, forKey: SupportAsk.activeDaysKey)
    }

    private func make(store: TipStore? = StubStore()) -> SupportPromptModel {
        SupportPromptModel(tipJar: TipJarModel(store: store), defaults: defaults,
                           now: { [unowned self] in clock }, cardCount: { [unowned self] in cards })
    }

    func testFirstOfferShowsOnceTheAppHasEarnedIt() async {
        let p = make()
        await p.offer(.scanFiled)
        XCTAssertEqual(p.current, .scanFiled)
    }

    func testNoNoteBeforeEnoughDays() async {
        defaults.set(SupportAsk.minActiveDays - 1, forKey: SupportAsk.activeDaysKey)
        let p = make()
        await p.offer(.scanFiled)
        XCTAssertNil(p.current)
    }

    func testNoNoteBeforeEnoughCards() async {
        cards = SupportAsk.minCards - 1
        let p = make()
        await p.offer(.scanFiled)
        XCTAssertNil(p.current)
    }

    func testNothingToBuyNeverShows() async {
        let p = make(store: nil)
        await p.offer(.scanFiled)
        XCTAssertNil(p.current)
    }

    func testOnlyOneNoteAtATime() async {
        let p = make()
        await p.offer(.scanFiled)
        await p.offer(.myMovers)
        XCTAssertEqual(p.current, .scanFiled)
    }

    func testIgnoredNoteSilencesEveryScreenForTwoWeeks() async {
        let p = make()
        await p.offer(.wishlistDrop)
        p.leave(.wishlistDrop)                       // walked away without touching it
        XCTAssertNil(p.current)
        clock += 13 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.myMovers)
        XCTAssertNil(p.current, "still inside the two weeks")
        clock += 2 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.myMovers)
        XCTAssertEqual(p.current, .myMovers, "two weeks have passed")
    }

    func testReenteringTheSameScreenDoesNotReshow() async {
        let p = make()
        await p.offer(.portfolioValue)
        p.leave(.portfolioValue)
        await p.offer(.portfolioValue)
        XCTAssertNil(p.current)
    }

    func testDismissIsTwoMonths() async {
        let p = make()
        await p.offer(.scanFiled)
        p.dismiss()
        XCTAssertNil(p.current)
        clock += 15 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.scanFiled)
        XCTAssertNil(p.current, "an explicit no outlasts the regular cooldown")
        clock += 46 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.scanFiled)
        XCTAssertEqual(p.current, .scanFiled)
    }

    func testTippingEndsPromptsForMonths() async {
        let p = make()
        await p.offer(.scanFiled)
        await p.tipJar.load()
        await p.tipJar.tip(TipOption(id: "a", title: "A", price: "$2.99", isRecurring: false, sortValue: 2.99))
        XCTAssertNil(p.current)
        clock += 60 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.scanFiled)
        XCTAssertNil(p.current)
        clock += 121 * 86_400; p.visit.newVisit()   // weeks later: a new visit
        await p.offer(.scanFiled)
        XCTAssertEqual(p.current, .scanFiled)
    }

    func testStateSurvivesRelaunch() async {
        let first = make()
        await first.offer(.scanFiled)
        let second = make()                          // same defaults, as after a relaunch
        await second.offer(.myMovers)
        XCTAssertNil(second.current)
    }

    /// Settings → Testing → "Show support ask": one note now, whatever the wait, cooldown or store.
    func testForcedNoteSkipsEveryGateOnce() async {
        defaults.set(0, forKey: SupportAsk.activeDaysKey)
        cards = 0
        let p = make(store: nil)
        p.nextEligible = clock.addingTimeInterval(30 * 86_400)
        TestingTools.showSupportAsk(defaults: defaults)
        await p.offer(.portfolioValue)
        XCTAssertEqual(p.current, .portfolioValue)
        XCTAssertFalse(defaults.bool(forKey: SupportAsk.forcedKey), "the flag is spent")
        p.leave(.portfolioValue)
        await p.offer(.portfolioValue)
        XCTAssertNil(p.current)
    }
}

@MainActor
final class SupportPromptVisitTests: XCTestCase {
    func testOneNotePerVisitEvenAfterTheCooldown() async {
        let defaults = UserDefaults(suiteName: "SupportPromptVisitTests-\(UUID().uuidString)")!
        defaults.set(SupportAsk.minActiveDays, forKey: SupportAsk.activeDaysKey)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let p = SupportPromptModel(tipJar: TipJarModel(store: StubStore()), defaults: defaults,
                                   now: { clock }, cardCount: { 25 })
        await p.offer(.scanFiled)
        p.leave(.scanFiled)
        clock += 15 * 86_400            // past the cooldown, but the app never left the foreground
        await p.offer(.myMovers)
        XCTAssertNil(p.current)
        p.visit.newVisit()
        await p.offer(.myMovers)
        XCTAssertEqual(p.current, .myMovers)
    }
}
