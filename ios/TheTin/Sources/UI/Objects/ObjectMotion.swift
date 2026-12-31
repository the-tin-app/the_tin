import SwiftUI
import UIKit

// How the four objects open and close (Tomas, 2026-12-31: "I want solid animations for breaking into
// these instead of just going straight into a different screen. It should feel smooth").
//
// The system's zoom (`TinZoom`) carries you from the thing you tapped to its screen. On top of that
// each screen starts shut and opens itself: a binder's cover swings, a divider's cards come up out of
// the tin, a case's lights come on, a deck comes out of its box. One value drives all of it, "is it
// open", and springs carry it, so it can be turned round at any moment: going back shuts it, and a
// back swipe you let go of halfway opens it again. Nothing waits for it. The screen underneath is
// live from the first frame, and what moves never takes a touch.

enum ObjectMotion {
    static func animation(opening: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.2) }
        return opening ? .spring(duration: 0.55, bounce: 0) : .spring(duration: 0.38, bounce: 0)
    }

    /// Cards that move one after the other. Only the first few wait their turn: a long list must not
    /// take longer to arrive than a short one.
    static func staggered(_ index: Int, opening: Bool, reduceMotion: Bool) -> Animation {
        let base = animation(opening: opening, reduceMotion: reduceMotion)
        return opening && !reduceMotion ? base.delay(Double(min(max(index, 0), 12)) * 0.025) : base
    }
}

extension View {
    /// Keeps `isOpen` in step with the screen: true as it comes in, false as it goes back to where it
    /// came from, true again if the way back is called off. Going further in, to a card, leaves the
    /// object open.
    func opensAsObject(_ isOpen: Binding<Bool>) -> some View {
        modifier(ObjectOpening(isOpen: isOpen))
    }

    /// A binder's front cover, hinged on its left edge.
    func swingsOpen(_ isOpen: Bool, reduceMotion: Bool) -> some View {
        modifier(CoverSwing(progress: isOpen ? 1 : 0, reduceMotion: reduceMotion))
    }
}

private struct ObjectOpening: ViewModifier {
    @Binding var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                ScreenWatcher { set($0) }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .onAppear { set(true) }
    }

    /// On the next turn of the run loop, so the shut object has been drawn once and has something to
    /// open from.
    private func set(_ open: Bool) {
        DispatchQueue.main.async {
            guard isOpen != open else { return }
            withAnimation(ObjectMotion.animation(opening: open, reduceMotion: reduceMotion)) { isOpen = open }
        }
    }
}

/// Says when the screen it sits in starts to come and starts to go. SwiftUI's own `onDisappear` runs
/// when the way back is over, which is too late to shut anything, and says nothing about a swipe that
/// was called off.
private struct ScreenWatcher: UIViewControllerRepresentable {
    let changed: (Bool) -> Void

    func makeUIViewController(context: Context) -> Watcher { Watcher() }
    func updateUIViewController(_ watcher: Watcher, context: Context) { watcher.changed = changed }

    final class Watcher: UIViewController {
        var changed: ((Bool) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            changed?(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if isGoingBack { changed?(false) }
        }

        /// Not true for a card opened on top of this screen, a sheet over it, or another tab.
        private var isGoingBack: Bool {
            var screen: UIViewController = self
            while let parent = screen.parent, !(parent is UINavigationController) { screen = parent }
            guard let navigation = screen.parent as? UINavigationController else { return false }
            return screen.isMovingFromParent || !navigation.viewControllers.contains(screen)
        }
    }
}

private struct CoverSwing: ViewModifier, Animatable {
    var progress: Double
    let reduceMotion: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// Past the edge-on point there is only the inside of the cover, off the left of the screen.
    private static let widest = 120.0

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(reduceMotion ? 0 : -Self.widest * progress),
                              axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.45)
            .opacity(reduceMotion ? 1 - progress : (Self.widest * progress < 89 ? 1 : 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
