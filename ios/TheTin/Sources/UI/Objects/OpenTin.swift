import SwiftUI

/// The dividers on the Tin tab: index tabs in an open tin, one behind the other, with the tops of
/// each one's cards showing behind it.
///
/// Each divider is a whole strip of its own, and paints the sheet of the one behind it above its own
/// edge. So nothing overlaps, a strip can be held and dragged by itself, and a tin of fifty dividers
/// only draws the ones on screen.
struct OpenTin<Strips: View>: View {
    @ViewBuilder let strips: Strips

    var body: some View {
        VStack(spacing: 0) {
            strips.padding(.horizontal, 7)
            // The front of the tin.
            UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14)
                .fill(LinearGradient(colors: [ObjectColors.steelLight, ObjectColors.steel], startPoint: .top, endPoint: .bottom))
                .frame(height: 26)
                .overlay(alignment: .top) { Capsule().fill(ObjectColors.steelLight).frame(height: 6) }
        }
        // The first tab stands a little proud of the rim.
        .background { RoundedRectangle(cornerRadius: 14).fill(ObjectColors.steelInside).padding(.top, 12) }
    }
}

struct TinStrip: View {
    let name: String
    let color: Color
    /// The sheet behind this one; nil for the first, which has the back of the tin.
    let behind: Color?
    /// Its place in the tin, which decides where its tab stands.
    let index: Int
    let cards: [CardRecord]
    let count: Int
    let value: Money
    /// News first: no card tops, so the week's news and the tin share a screen.
    var compact = false
    /// Being put in order: a handle to pull it by, where the value was.
    var arranging = false
    @Environment(\.hidesPrices) private var hidesPrices
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var tips: CGFloat = 24

    private var largeType: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            FolderTab(name: name, color: color)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: tabAlignment)
                .background(alignment: .bottom) { if !compact { cardTips } }
                .background { if let behind { behind } }
            sheet.background { if let behind { behind } }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DividerSpeech.label(name: name, count: count, value: hidesPrices ? nil : value))
        .accessibilityAddTraits(arranging ? [] : .isButton)
    }

    /// Staggered, the way index tabs are cut. All at the front once the names need the width.
    private var tabAlignment: Alignment {
        largeType ? .leading : [Alignment.leading, .center, .trailing][index % 3]
    }

    private var cardTips: some View {
        CardSpread(slots: 8, fraction: 0.145, maxCard: 96) {
            ForEach(Array(cards.prefix(8).enumerated()), id: \.element.id) { i, card in
                CardImageView(card: card, quality: "low")
                    .offset(y: CGFloat(i * 5 % 3) * 1.5)
                    .zIndex(Double(8 - i))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: tips, alignment: .top)
        .clipped()
    }

    private var sheet: some View {
        // Side by side, or one under the other when the type is too large for both.
        let layout = largeType ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                               : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(count == 0 ? "Empty" : "\(count) \(count == 1 ? "card" : "cards")")
                .font(.footnote).foregroundStyle(.black.opacity(0.65))
            if !largeType { Spacer(minLength: 4) }
            if arranging {
                Image(systemName: "line.3.horizontal")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.black.opacity(0.6))
                    .frame(maxWidth: largeType ? .infinity : nil, alignment: .trailing)
            } else if !hidesPrices {
                Text(MoneyContext.current.text(value, fraction: 0))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.black.opacity(0.78))
                    .animatedNumber(value.single?.value ?? 0)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color, in: UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7))
        .overlay(alignment: .top) { Color.white.opacity(0.35).frame(height: 1).padding(.horizontal, 7) }
    }
}

/// What VoiceOver says for a divider, wherever one is drawn.
enum DividerSpeech {
    @MainActor static func label(name: String, count: Int, value: Money?) -> String {
        "\(name), \(count) \(count == 1 ? "card" : "cards")"
            + (value.map { ", \(MoneyContext.current.spoken($0, fraction: 0))" } ?? "")
    }
}

/// Pressing a divider lifts it a little in the tin, before it comes out.
struct TinStripStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed && !reduceMotion ? -5 : 0)
            .opacity(configuration.isPressed && reduceMotion ? 0.75 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
    }
}
