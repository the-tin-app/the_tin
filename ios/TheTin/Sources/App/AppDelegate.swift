import UIKit

/// Where the app's remote-notification callbacks arrive. SwiftUI's `App` has no hook for them, so
/// `TheTin` attaches this with `@UIApplicationDelegateAdaptor`. It owns no logic: it forwards to
/// handlers `TheTin.init` installs, so a cold launch from a silent push has somewhere to deliver
/// before any view exists.
final class PushHooks {
    @MainActor static let shared = PushHooks()
    var onToken: (@MainActor (Data) -> Void)?
    var onRegistrationFailure: (@MainActor (Error) -> Void)?
    var onWake: (@MainActor () async -> UIBackgroundFetchResult)?
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushHooks.shared.onToken?(deviceToken) }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in PushHooks.shared.onRegistrationFailure?(error) }
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard PushWake.isCatalogPush(userInfo) else { return completionHandler(.noData) }
        Task { @MainActor in
            guard let wake = PushHooks.shared.onWake else { return completionHandler(.noData) }
            completionHandler(await wake())
        }
    }
}
