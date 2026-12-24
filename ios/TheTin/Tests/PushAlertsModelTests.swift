import XCTest
@testable import TheTin

@MainActor
final class PushAlertsModelTests: XCTestCase {

    private final class FakeNotifier: LocalNotifier {
        var grant = true
        var status: NotificationStatus = .notDetermined
        var requests = 0
        func requestAuthorization() async -> Bool { requests += 1; status = grant ? .authorized : .denied; return grant }
        func authorizationStatus() async -> NotificationStatus { status }
        func post(title: String, body: String) async {}
    }

    private final class FakeTransport: PushTransport {
        var registered: [(token: String, env: String)] = []
        var unregistered: [String] = []
        var failRegister = false, failUnregister = false
        func register(token: String, environment: String) async throws {
            if failRegister { throw PushTransportError.status(503) }
            registered.append((token, environment))
        }
        func unregister(token: String) async throws {
            if failUnregister { throw PushTransportError.status(503) }
            unregistered.append(token)
        }
    }

    private struct Rig {
        let model: PushAlertsModel
        let notifier: FakeNotifier
        let transport: FakeTransport
        let defaults: UserDefaults
        let calls: Calls
    }
    private final class Calls { var register = 0, unregister = 0 }

    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func rig(grant: Bool = true, suite: String = UUID().uuidString) -> Rig {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let notifier = FakeNotifier(); notifier.grant = grant
        let transport = FakeTransport()
        let calls = Calls()
        let model = PushAlertsModel(defaults: defaults, notifier: notifier, transport: transport,
                                    registerForRemote: { calls.register += 1 },
                                    unregisterForRemote: { calls.unregister += 1 },
                                    now: { [unowned self] in self.clock })
        return Rig(model: model, notifier: notifier, transport: transport, defaults: defaults, calls: calls)
    }

    private let tokenData = Data((0..<32).map { UInt8($0) })
    private var tokenHex: String { tokenData.map { String(format: "%02x", $0) }.joined() }

    func testOffByDefaultAndNothingIsAskedUntilTurnedOn() async {
        let r = rig()
        XCTAssertFalse(r.model.isEnabled)
        await r.model.appDidBecomeActive()
        XCTAssertEqual(r.notifier.requests, 0)
        XCTAssertEqual(r.calls.register, 0)
        XCTAssertTrue(r.transport.registered.isEmpty)
    }

    func testTurningOnAsksPermissionThenRegistersTheTokenWhenItArrives() async {
        let r = rig()
        await r.model.setEnabled(true)
        XCTAssertTrue(r.model.isEnabled)
        XCTAssertTrue(r.defaults.bool(forKey: PriceAlerts.enabledKey))
        XCTAssertEqual(r.notifier.requests, 1)
        XCTAssertEqual(r.calls.register, 1)
        XCTAssertTrue(r.transport.registered.isEmpty, "nothing is sent until iOS hands back a token")
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertEqual(r.transport.registered.map(\.token), [tokenHex])
        XCTAssertEqual(r.transport.registered.first?.env, PushEnvironment.current)
    }

    func testRefusedPermissionLeavesItOffAndSendsNothing() async {
        let r = rig(grant: false)
        await r.model.setEnabled(true)
        XCTAssertFalse(r.model.isEnabled)
        XCTAssertEqual(r.model.authorization, .denied)
        XCTAssertEqual(r.calls.register, 0)
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertTrue(r.transport.registered.isEmpty)
    }

    func testATokenThatArrivesWhileOffIsIgnored() async {
        let r = rig()
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertTrue(r.transport.registered.isEmpty)
    }

    func testRegistrationIsRenewedDailyNotOnEveryForeground() async {
        let r = rig()
        await r.model.setEnabled(true)
        await r.model.didReceiveDeviceToken(tokenData)
        clock.addTimeInterval(3600)
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertEqual(r.transport.registered.count, 1)
        clock.addTimeInterval(25 * 3600)
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertEqual(r.transport.registered.count, 2, "renews the server's 180-day entry")
        await r.model.didReceiveDeviceToken(Data([1, 2, 3, 4] + Array(repeating: 9, count: 28)))
        XCTAssertEqual(r.transport.registered.count, 3, "a rotated token registers immediately")
    }

    func testAFailedRegistrationIsReportedAndRetriedNextTime() async {
        let r = rig()
        await r.model.setEnabled(true)
        r.transport.failRegister = true
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertNotNil(r.model.lastError)
        r.transport.failRegister = false
        await r.model.didReceiveDeviceToken(tokenData)
        XCTAssertEqual(r.transport.registered.count, 1)
        XCTAssertNil(r.model.lastError)
    }

    func testTurningOffUnregistersTheStoredTokenAndStopsRemoteNotifications() async {
        let r = rig()
        await r.model.setEnabled(true)
        await r.model.didReceiveDeviceToken(tokenData)
        await r.model.setEnabled(false)
        XCTAssertFalse(r.model.isEnabled)
        XCTAssertFalse(r.defaults.bool(forKey: PriceAlerts.enabledKey))
        XCTAssertEqual(r.transport.unregistered, [tokenHex])
        XCTAssertEqual(r.calls.unregister, 1)
    }

    func testAnOptOutThatCouldntReachTheServerIsFinishedNextForeground() async {
        let r = rig()
        await r.model.setEnabled(true)
        await r.model.didReceiveDeviceToken(tokenData)
        r.transport.failUnregister = true
        await r.model.setEnabled(false)
        XCTAssertFalse(r.model.isEnabled, "the local opt-out takes effect regardless")
        XCTAssertTrue(r.transport.unregistered.isEmpty)
        r.transport.failUnregister = false
        await r.model.appDidBecomeActive()
        XCTAssertEqual(r.transport.unregistered, [tokenHex])
        await r.model.appDidBecomeActive()
        XCTAssertEqual(r.transport.unregistered.count, 1, "and only once")
    }

    func testForegroundRenewsALiveRegistrationOnlyWhenAuthorized() async {
        let r = rig()
        await r.model.setEnabled(true)
        r.notifier.status = .denied
        let before = r.calls.register
        await r.model.appDidBecomeActive()
        XCTAssertEqual(r.calls.register, before, "permission was revoked in iOS Settings: don't re-register")
        XCTAssertEqual(r.model.authorization, .denied)
        r.notifier.status = .authorized
        await r.model.appDidBecomeActive()
        XCTAssertEqual(r.calls.register, before + 1)
    }

    // MARK: the wake

    func testOnlyTheContentFreeCatalogPushIsRecognised() {
        XCTAssertTrue(PushWake.isCatalogPush(["aps": ["content-available": 1], "v": 42]))
        XCTAssertFalse(PushWake.isCatalogPush(["aps": ["alert": "hi"]]))
        XCTAssertFalse(PushWake.isCatalogPush(["aps": ["content-available": 0]]))
        XCTAssertFalse(PushWake.isCatalogPush([:]))
    }

    func testRaceReturnsTheResultWhenWorkBeatsTheClock() async {
        let r = await PushWake.race(timeout: .seconds(5)) { 7 }
        XCTAssertEqual(r, 7)
    }

    func testRaceGivesUpAtTheTimeoutWithoutCancellingTheWork() async {
        final class Flag { var finished = false }
        let flag = Flag()
        let r: Int? = await PushWake.race(timeout: .milliseconds(30)) {
            try? await Task.sleep(for: .milliseconds(200))
            flag.finished = !Task.isCancelled
            return 1
        }
        XCTAssertNil(r)
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(flag.finished, "a half-done download is worse than a slow one")
    }
}
