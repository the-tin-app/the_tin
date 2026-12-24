import Foundation
import Observation

/// Talks to `/push/register` on the tin-backup Worker (ALERTS.md). Behind a protocol so
/// `PushAlertsModel` is testable without a network.
protocol PushTransport {
    func register(token: String, environment: String) async throws
    func unregister(token: String) async throws
}

enum PushTransportError: Error, Equatable { case status(Int), noAppCheck }

struct WorkerPushTransport: PushTransport {
    var baseURL: URL = AppConfig.backupBaseURL
    var http: HTTPClient = URLSessionHTTPClient()
    var appCheckToken: @Sendable (Bool) async -> String? = { await StorageAuth.appCheckToken(forcingRefresh: $0) }

    private func request(_ method: String, _ body: [String: String]) -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("push").appendingPathComponent("register"))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    func register(token: String, environment: String) async throws {
        // Same retry-once-on-401 shape as the share upload: an App Check token can be stale.
        for refresh in [false, true] {
            guard let appCheck = await appCheckToken(refresh) else { throw PushTransportError.noAppCheck }
            var req = request("PUT", ["token": token, "env": environment])
            req.setValue(appCheck, forHTTPHeaderField: "X-Firebase-AppCheck")
            let (_, res) = try await http.send(req)
            if (200..<300).contains(res.statusCode) { return }
            if res.statusCode == 401 && !refresh { continue }
            throw PushTransportError.status(res.statusCode)
        }
    }

    /// No App Check: opting out must work even when attestation doesn't.
    func unregister(token: String) async throws {
        let (_, res) = try await http.send(request("DELETE", ["token": token]))
        guard (200..<300).contains(res.statusCode) else { throw PushTransportError.status(res.statusCode) }
    }
}

enum PushEnvironment {
    /// TestFlight and App Store builds use the production APNs host; only a debug build run from
    /// Xcode gets a sandbox token.
    static var current: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }
}

/// The switch for showing price alerts in Settings. Off in shipping builds until Tomas has done
/// the Apple and Cloudflare setup (SETUP.md): the app has no `aps-environment` entitlement yet,
/// so a token never arrives, and `/push/*` answers 503 without the `PUSH_TOKENS` namespace.
/// Debug builds can preview it with the `pushPreview` default, as sync does with `syncPreview`.
enum PushAlertsFeature {
    static var available: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "pushPreview")
        #else
        false
        #endif
    }
}

/// The opt-in for price alerts: permission, device-token registration, and opting back out.
///
/// Off by default. Nothing is asked and nothing leaves the phone until the person turns it on.
/// The server only ever receives the APNs token and its environment; wishlist targets never leave
/// the device.
@MainActor @Observable
final class PushAlertsModel {
    private(set) var isEnabled: Bool
    private(set) var authorization: NotificationStatus = .notDetermined
    /// A failed registration or unregister, for the Settings footer. Retried on next foreground.
    private(set) var lastError: String?

    private let defaults: UserDefaults
    private let notifier: LocalNotifier
    private let transport: PushTransport
    private let registerForRemote: @MainActor () -> Void
    private let unregisterForRemote: @MainActor () -> Void
    private let now: () -> Date

    private static let tokenKey = "pushDeviceToken"
    private static let registeredAtKey = "pushRegisteredAt"
    private static let pendingUnregisterKey = "pushPendingUnregister"
    /// The server's entry lives 180 days from the last registration; renewing daily is plenty.
    static let renewAfter: TimeInterval = 24 * 60 * 60

    init(defaults: UserDefaults = .standard,
         notifier: LocalNotifier = UserNotificationNotifier(),
         transport: PushTransport = WorkerPushTransport(),
         registerForRemote: @escaping @MainActor () -> Void = {},
         unregisterForRemote: @escaping @MainActor () -> Void = {},
         now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.notifier = notifier
        self.transport = transport
        self.registerForRemote = registerForRemote
        self.unregisterForRemote = unregisterForRemote
        self.now = now
        self.isEnabled = defaults.bool(forKey: PriceAlerts.enabledKey)
    }

    func refreshAuthorization() async { authorization = await notifier.authorizationStatus() }

    /// The Settings toggle. Turning ON asks for notification permission first; if it is refused
    /// the toggle stays off and `authorization` says why.
    func setEnabled(_ on: Bool) async {
        lastError = nil
        if on {
            guard await notifier.requestAuthorization() else {
                await refreshAuthorization()
                isEnabled = false
                defaults.set(false, forKey: PriceAlerts.enabledKey)
                return
            }
            authorization = .authorized
            isEnabled = true
            defaults.set(true, forKey: PriceAlerts.enabledKey)
            defaults.set(false, forKey: Self.pendingUnregisterKey)
            registerForRemote() // the token arrives in `didReceiveDeviceToken`
        } else {
            isEnabled = false
            defaults.set(false, forKey: PriceAlerts.enabledKey)
            unregisterForRemote()
            await unregisterStoredToken()
        }
    }

    /// AppDelegate's `didRegisterForRemoteNotificationsWithDeviceToken`.
    func didReceiveDeviceToken(_ data: Data) async {
        guard isEnabled else { return }
        let token = data.map { String(format: "%02x", $0) }.joined()
        let changed = defaults.string(forKey: Self.tokenKey) != token
        let last = defaults.object(forKey: Self.registeredAtKey) as? Date
        if !changed, let last, now().timeIntervalSince(last) < Self.renewAfter { return }
        do {
            try await transport.register(token: token, environment: PushEnvironment.current)
            defaults.set(token, forKey: Self.tokenKey)
            defaults.set(now(), forKey: Self.registeredAtKey)
            lastError = nil
        } catch {
            lastError = "Couldn't reach the server. It will try again next time you open The Tin."
        }
    }

    func didFailToRegister(_ error: Error) {
        lastError = "This build can't receive price alerts."
    }

    /// Foreground: renew a live registration (iOS hands back the same token), or finish an opt-out
    /// whose DELETE didn't get through.
    func appDidBecomeActive() async {
        if isEnabled {
            await refreshAuthorization()
            if authorization == .authorized { registerForRemote() }
        } else if defaults.bool(forKey: Self.pendingUnregisterKey) {
            await unregisterStoredToken()
        }
    }

    private func unregisterStoredToken() async {
        guard let token = defaults.string(forKey: Self.tokenKey) else {
            defaults.set(false, forKey: Self.pendingUnregisterKey)
            return
        }
        do {
            try await transport.unregister(token: token)
            defaults.removeObject(forKey: Self.tokenKey)
            defaults.removeObject(forKey: Self.registeredAtKey)
            defaults.set(false, forKey: Self.pendingUnregisterKey)
        } catch {
            // The local opt-out already took effect; the server entry also expires by itself.
            defaults.set(true, forKey: Self.pendingUnregisterKey)
        }
    }
}

/// The silent-push wake: recognise the catalog push, and bound the work to the ~30 seconds iOS
/// allows before it kills the app.
enum PushWake {
    /// `{"aps":{"content-available":1},"v":N}`, and nothing else is acted on.
    static func isCatalogPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let aps = userInfo["aps"] as? [String: Any] else { return false }
        return (aps["content-available"] as? Int) == 1
    }

    /// Runs `work`, waiting at most `timeout` for it. Returns nil on timeout. The work is NOT
    /// cancelled when the wait gives up: a catalog download abandoned half-way is worse than one
    /// that is allowed to finish if iOS lets it.
    @MainActor
    static func race<T: Sendable>(timeout: Duration, work: @escaping @MainActor () async -> T) async -> T? {
        let job = Task { @MainActor in await work() }
        return await withTaskGroup(of: T?.self) { group in
            group.addTask { await job.value }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
