import XCTest
@testable import TheTin

final class TestingToolsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "testing-tools-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// The gate is the whole safety story: App Store never, TestFlight only once unlocked.
    func testVisibilityFailsClosedOnTheAppStore() {
        XCTAssertFalse(TestingTools.isVisible(channel: .appStore, unlocked: false))
        XCTAssertFalse(TestingTools.isVisible(channel: .appStore, unlocked: true))
        XCTAssertFalse(TestingTools.isVisible(channel: .testFlight, unlocked: false))
        XCTAssertTrue(TestingTools.isVisible(channel: .testFlight, unlocked: true))
        XCTAssertTrue(TestingTools.isVisible(channel: .xcode, unlocked: false))
    }

    func testShowSupportAskExpandsTheRow() {
        defaults.set(true, forKey: FundingBar.collapsedKey)
        TestingTools.showSupportAsk(defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: FundingBar.collapsedKey) as? Bool, false)
    }

    func testResetClearsEveryFirstRunKeyAndQueuesTips() {
        for key in TestingTools.firstRunKeys { defaults.set(true, forKey: key) }
        TestingTools.resetToFirstLaunch(defaults: defaults)
        for key in TestingTools.firstRunKeys {
            XCTAssertNil(defaults.object(forKey: key), "\(key) survived the reset")
        }
        XCTAssertTrue(defaults.bool(forKey: TestingTools.tipsResetPendingKey))
    }

    /// The reset is "prompts as on a new install", not "data as on a new install". Backup
    /// bookkeeping in particular: clearing it would make this device look brand new to the
    /// backup and trip the restore/conflict path on a real tin.
    func testResetLeavesDataSettingsAndTheUnlockAlone() {
        let kept = ["backupLastSyncedExportedAt", "backupLastContentHash", "selfhost.session.token",
                    CollectingMode.storageKey, Appearance.storageKey, "catalogTier", "hasCards",
                    TestingTools.unlockedKey]
        for key in kept { defaults.set("x", forKey: key) }
        TestingTools.resetToFirstLaunch(defaults: defaults)
        for key in kept { XCTAssertEqual(defaults.string(forKey: key), "x", "\(key) was reset") }
    }

    func testPendingTipsResetIsConsumedOnce() {
        defaults.set(true, forKey: TestingTools.tipsResetPendingKey)
        TestingTools.applyPendingTipsReset(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: TestingTools.tipsResetPendingKey))
    }
}
