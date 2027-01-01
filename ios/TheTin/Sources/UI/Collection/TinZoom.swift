import SwiftUI

// Going from the Tin tab into a tile or a divider (cards have their own, `CardZoom`): what you tapped grows into its screen and
// shrinks back into its place, instead of a new screen sliding over it (Tomas, 2026-12-31, on build
// 67: "the hard push from screen to screen feels old"). It is the system's own zoom, so the edge
// swipe still goes back. iOS 17 doesn't have it and slides as before; so does Reduce Motion.

/// What was tapped on the Tin tab. A class, so the screen being pushed reads it as it is now and
/// not as it was when the tab last drew.
@MainActor final class TinZoom {
    var route: TinRoute?
}

extension EnvironmentValues {
    /// Where the Tin tab's zoomable things register. nil anywhere else, and then they don't.
    @Entry var tinZoomNamespace: Namespace.ID? = nil
}

extension View {
    /// This is what grows when `route` opens.
    func tinZoomSource(_ route: TinRoute, cornerRadius: CGFloat = 12) -> some View {
        modifier(TinZoomSource(route: route, cornerRadius: cornerRadius))
    }

    /// The screen `route` opens. It zooms only if its own tile was what got tapped: the same screen
    /// opened by a link or a toast has nothing to grow out of.
    func tinZoomDestination(_ route: TinRoute, _ zoom: TinZoom, in namespace: Namespace.ID) -> some View {
        modifier(TinZoomDestination(route: route, zooms: zoom.route == route, namespace: namespace))
    }
}

private struct TinZoomSource: ViewModifier {
    let route: TinRoute
    let cornerRadius: CGFloat
    @Environment(\.tinZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace {
            content.matchedTransitionSource(id: route, in: namespace) {
                $0.clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        } else {
            content
        }
    }
}

private struct TinZoomDestination: ViewModifier {
    let route: TinRoute
    let namespace: Namespace.ID
    /// Settled when the screen opens. It has to close the way it opened.
    @State private var zooms: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(route: TinRoute, zooms: Bool, namespace: Namespace.ID) {
        self.route = route
        self.namespace = namespace
        _zooms = State(initialValue: zooms)
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), zooms, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: route, in: namespace))
        } else {
            content
        }
    }
}
