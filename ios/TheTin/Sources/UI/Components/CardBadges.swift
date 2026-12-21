import SwiftUI

struct CardBadges: View {
    let owned: Bool
    let wanted: Bool
    /// How many you own, when the number carries something the checkmark can't — sealed products
    /// come in multiples, a card is simply in the tin or not. nil keeps the plain card-tile badge.
    var count: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The badges arrive and leave with a pop instead of blinking in. Hearting from the long-press
    /// menu changes a tile that has no heart button of its own, so this is the only motion that
    /// says the action landed. Reduce Motion gets a fade.
    private var popTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity)
    }

    private var ownedLabel: String? {
        guard owned else { return nil }
        return count.map { "\($0) in your tin" } ?? "In your tin"
    }

    var body: some View {
        HStack(spacing: 3) {
            if owned {
                // `.ultraThinMaterial` over CARD ART, so the backdrop is whatever the holo is
                // doing — bare `.green` measures ~2.2:1 on a light one, under even the 3:1
                // non-text floor. The heart below stays `.pink` (3.65:1), which clears it.
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.statusPositive)
                    .transition(popTransition)
                if let count { Text("\(count)").fontWeight(.semibold).monospacedDigit() }
            }
            if wanted {
                Image(systemName: "heart.fill").foregroundStyle(.pink) // contrast-ok: glyph, not text
                    .transition(popTransition)
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: wanted)
        .animation(reduceMotion ? nil : .snappy, value: owned)
        .font(.caption2)
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([ownedLabel, wanted ? "On your wishlist" : nil]
            .compactMap(\.self).joined(separator: ", "))
    }
}
