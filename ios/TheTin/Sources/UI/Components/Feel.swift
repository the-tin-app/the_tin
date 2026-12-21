import SwiftUI
import UIKit

/// One place for the app's tactile vocabulary, so the same action feels the same on every screen.
///
/// The rule it encodes: **a haptic marks a state change the user caused, never a state they merely
/// arrived at.** Adding to the wishlist is a soft thud, removing is a tick, a saved card is the
/// success pattern, and a delete is a firmer thud. `.success` stays rare — the scanner's wishlist
/// hit spends it (`ScanTabContainer`) — so saving a card is the only other place it appears.
///
/// Everything routes through SwiftUI's `sensoryFeedback` where a view can own the trigger, which
/// honours the system haptics switch for free. `Haptics` is for the one case a view can't own it:
/// a sheet that dismisses itself in the same breath (a `sensoryFeedback` on a view that is being
/// torn down never fires).
enum Haptics {
    @MainActor static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// What the wishlist heart should feel like for a state flip. Pure, so it is testable without a
/// device: SwiftUI's `SensoryFeedback` is opaque.
enum WishlistHaptic: Equatable {
    case added, removed

    static func forFlip(from wasWanted: Bool, to isWanted: Bool) -> WishlistHaptic? {
        guard wasWanted != isWanted else { return nil }
        return isWanted ? .added : .removed
    }

    var feedback: SensoryFeedback {
        switch self {
        case .added:   return .impact(flexibility: .soft)
        case .removed: return .selection
        }
    }
}

extension View {
    /// Pops the heart and plays the add/remove haptic when `isWanted` flips.
    ///
    /// Before this, only the Discover stream's heart did either — the tile heart on Discover rows
    /// and the card-detail heart, which do the same thing, were silent and static. Reduce Motion
    /// pins the bounce's trigger so it never plays; the haptic is unaffected, since it is not
    /// motion.
    func wishlistHeartFeel(isWanted: Bool) -> some View {
        modifier(WishlistHeartFeel(isWanted: isWanted))
    }

    /// A light press-in on tiles that navigate. The system gives a plain `NavigationLink` no
    /// pressed state at all once it is `.buttonStyle(.plain)`, so a card tile looked dead under
    /// the finger.
    func pressableTile() -> some View {
        buttonStyle(PressableTileStyle())
    }
}

private struct WishlistHeartFeel: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isWanted: Bool

    func body(content: Content) -> some View {
        content
            .symbolEffect(.bounce, value: reduceMotion ? false : isWanted)
            .contentTransition(.symbolEffect(.replace))
            .animation(reduceMotion ? nil : .snappy, value: isWanted)
            .sensoryFeedback(trigger: isWanted) { old, new in
                WishlistHaptic.forFlip(from: old, to: new)?.feedback
            }
    }
}

struct PressableTileStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.3),
                       value: configuration.isPressed)
    }
}
