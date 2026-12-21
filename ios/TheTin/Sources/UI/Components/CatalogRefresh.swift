import SwiftUI

/// Pull-to-refresh for the screens that show prices.
///
/// The app refreshed the catalog on its own — once an hour on foreground, plus background tasks —
/// but a person looking at a stale price had no way to ask. Pulling now asks `AppModel` for a real
/// check (see `refreshNow`), ignoring the hourly throttle.
///
/// The action travels through the environment rather than as a parameter because the screens that
/// want it (Discover, Movers, the Tin) are three tab roots, each built far from `AppModel`.
private struct RefreshCatalogKey: EnvironmentKey {
    static let defaultValue: (@MainActor () async -> Void)? = nil
}

extension EnvironmentValues {
    var refreshCatalog: (@MainActor () async -> Void)? {
        get { self[RefreshCatalogKey.self] }
        set { self[RefreshCatalogKey.self] = newValue }
    }
}

extension View {
    /// Adds pull-to-refresh when an action is in the environment; otherwise leaves the view alone,
    /// so previews and tests that don't provide one are unaffected.
    func catalogRefreshable() -> some View { modifier(CatalogRefreshable()) }
}

private struct CatalogRefreshable: ViewModifier {
    @Environment(\.refreshCatalog) private var refresh

    func body(content: Content) -> some View {
        if let refresh {
            content.refreshable { await refresh() }
        } else {
            content
        }
    }
}

/// What a pull should feel like, by outcome. Pure, so it is testable without a device.
///
/// `.upToDate` is deliberately silent: the system already ticks when the pull triggers, and a
/// second buzz for "nothing changed" would be noise.
enum RefreshHaptic: Equatable {
    case updated, failed

    static func forResult(_ result: AppModel.RefreshResult, isOffline: Bool) -> RefreshHaptic? {
        switch result {
        case .updated:  return .updated
        case .upToDate: return nil
        // Offline already has its own banner saying so; a warning buzz on top would be a scolding.
        case .failed:   return isOffline ? nil : .failed
        }
    }

    @MainActor func play() {
        switch self {
        case .updated: Haptics.success()
        case .failed:  Haptics.warning()
        }
    }
}
