import Foundation
import UserNotifications

/// Protocol seam over UNUserNotificationCenter so the price-alert code is testable without the
/// framework. Local notifications only: the server's push is silent and carries no content, so the
/// alert a person sees is always composed on their own phone from their own wishlist.
enum NotificationStatus: Equatable { case notDetermined, denied, authorized }

protocol LocalNotifier {
    /// Ask iOS for notification permission. Returns whether it was granted.
    func requestAuthorization() async -> Bool
    func authorizationStatus() async -> NotificationStatus
    /// Post one local notification immediately.
    func post(title: String, body: String) async
}

/// The one production implementation; owns all UNUserNotificationCenter access.
struct UserNotificationNotifier: LocalNotifier {
    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func authorizationStatus() async -> NotificationStatus {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .authorized // authorized, provisional, ephemeral
        }
    }

    func post(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Shows an alert as a banner while the app is in the foreground (iOS suppresses it otherwise).
/// Installed in `TheTin.init`.
final class ForegroundBanner: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ForegroundBanner()
    func install() { UNUserNotificationCenter.current().delegate = self }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
