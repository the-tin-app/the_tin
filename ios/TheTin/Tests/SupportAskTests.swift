import XCTest
@testable import TheTin

final class SupportAskTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var calendar = Calendar(identifier: .gregorian)

    override func setUp() {
        super.setUp()
        suite = "support-ask-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func testHiddenUntilBothThresholdsHold() {
        let n = SupportAsk.minCards, days = SupportAsk.minActiveDays
        XCTAssertFalse(SupportAsk.isEligible(cardCount: { 0 }, activeDays: 0, forced: false))
        XCTAssertFalse(SupportAsk.isEligible(cardCount: { n }, activeDays: days - 1, forced: false))
        XCTAssertFalse(SupportAsk.isEligible(cardCount: { n - 1 }, activeDays: days, forced: false))
        XCTAssertTrue(SupportAsk.isEligible(cardCount: { n }, activeDays: days, forced: false))
    }

    func testForcedSkipsTheThresholds() {
        XCTAssertTrue(SupportAsk.isEligible(cardCount: { 0 }, activeDays: 0, forced: true))
    }

    /// Opening the app many times in one day is one day of use; midnight starts the next.
    func testActiveDaysCountDistinctLocalDays() {
        SupportAsk.recordActiveDay(now: date(2026, 12, 8, 9), calendar: calendar, defaults: defaults)
        SupportAsk.recordActiveDay(now: date(2026, 12, 8, 23), calendar: calendar, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: SupportAsk.activeDaysKey), 1)
        SupportAsk.recordActiveDay(now: date(2026, 12, 9, 0), calendar: calendar, defaults: defaults)
        SupportAsk.recordActiveDay(now: date(2026, 12, 20), calendar: calendar, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: SupportAsk.activeDaysKey), 3)
    }

    /// The reset has to send the row back to hidden, and "Show support ask" has to beat it.
    func testTestingToolsDriveTheGate() {
        for d in 1...5 { SupportAsk.recordActiveDay(now: date(2026, 12, d), calendar: calendar, defaults: defaults) }
        TestingTools.showSupportAsk(defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: SupportAsk.forcedKey))
        TestingTools.resetToFirstLaunch(defaults: defaults)
        XCTAssertFalse(SupportAsk.isEligible(cardCount: { 100 },
                                            activeDays: defaults.integer(forKey: SupportAsk.activeDaysKey),
                                            forced: defaults.bool(forKey: SupportAsk.forcedKey)))
    }
}
