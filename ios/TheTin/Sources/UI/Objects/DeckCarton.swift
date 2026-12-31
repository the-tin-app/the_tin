import SwiftUI

/// A deck box: a cardboard box turned a little to one side, its cards showing at the top and the
/// owner's card or symbol on the front with the name under it. The fuller the box, the more card
/// edges show.
struct DeckBoxFront: View {
    /// Width to height, without the lid.
    static let ratio: CGFloat = 1.2 / 1.48

    let name: String
    let color: Color
    let symbol: String?
    let cover: CardRecord?
    var fill: Double = 1
    /// How far the lid is up: 0 shut, 1 standing open behind the box. nil leaves the lid off, as the
    /// boxes on the Tin tab have it.
    var lid: Double? = nil

    init(name: String, deckId: String, box: DeckBox?, cover: CardRecord?, count: Int = Deck.size, lid: Double? = nil) {
        self.name = name
        self.color = Self.color(box, deckId: deckId)
        self.symbol = box?.symbol
        self.cover = cover
        self.fill = min(1, max(0, Double(count) / Double(Deck.size)))
        self.lid = lid
    }

    static func color(_ box: DeckBox?, deckId: String) -> Color {
        guard let i = box?.color, DividerPalette.colors.indices.contains(i) else { return DividerPalette.color(for: deckId) }
        return DividerPalette.colors[i]
    }

    var body: some View {
        GeometryReader { geo in
            // The front is 1 wide and 1.24 tall; the side adds 0.2, its slant 0.11, the cards 0.13.
            let w = geo.size.width / 1.2
            ZStack(alignment: .topLeading) {
                if let lid { DeckLid(open: lid).fill(color).overlay { DeckLid(open: lid).fill(.black.opacity(0.18)) } }
                // The inside of the back, then the side.
                Facet(points: [at(0, 0.24), at(0.2, 0.13), at(1.2, 0.13), at(1, 0.24)]).fill(color)
                    .overlay { Facet(points: [at(0, 0.24), at(0.2, 0.13), at(1.2, 0.13), at(1, 0.24)]).fill(.black.opacity(0.5)) }
                edges(w)
                Facet(points: [at(1, 0.24), at(1.2, 0.13), at(1.2, 1.37), at(1, 1.48)]).fill(color)
                    .overlay { Facet(points: [at(1, 0.24), at(1.2, 0.13), at(1.2, 1.37), at(1, 1.48)]).fill(.black.opacity(0.3)) }
                front(w).frame(width: w, height: 1.24 * w).offset(y: 0.24 * w)
                // Shut, the lid lies over the cards.
                if let lid, lid < 0.5 { DeckLid(open: lid).fill(color) }
            }
        }
        .aspectRatio(Self.ratio, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// A point given in widths of the front, as a share of the whole drawing.
    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 1.2, y: y / 1.48) }

    private func edges(_ w: CGFloat) -> some View {
        let n = fill <= 0 ? 0 : max(1, Int((fill * 9).rounded()))
        return ForEach(0..<n, id: \.self) { i in
            let t = (CGFloat(i) + 0.6) / 9.6
            UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                .fill(i.isMultiple(of: 2) ? ObjectColors.cardEdge : ObjectColors.cardEdgeShade)
                .overlay { UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3).stroke(.black.opacity(0.15), lineWidth: 0.5) }
                .frame(width: 0.9 * w, height: 0.18 * w)
                .offset(x: (0.2 * (1 - t) + 0.05) * w, y: (0.13 + 0.11 * t - 0.10) * w)
        }
    }

    private func front(_ w: CGFloat) -> some View {
        VStack(spacing: 0.05 * w) {
            Group {
                if let cover {
                    CardImageView(card: cover, quality: "low").frame(width: 0.56 * w)
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 0.34 * w)).foregroundStyle(.black.opacity(0.5))
                } else {
                    Color.clear
                }
            }
            .frame(height: 0.78 * w)
            // A drawing of a label: its size follows the box, whose width follows Dynamic Type.
            Text(name)
                .font(.system(size: 0.135 * w, design: .serif).italic().weight(.semibold))
                .foregroundStyle(.black.opacity(0.74))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.horizontal, 0.05 * w)
        }
        .padding(.top, 0.17 * w)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(color, in: ThumbCut())
        .overlay { ThumbCut().stroke(.black.opacity(0.06), lineWidth: 0.5) }
    }
}

/// The front panel, with the notch your thumb goes in.
private struct ThumbCut: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: r.origin)
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.64, y: r.minY),
                           control: CGPoint(x: r.midX, y: r.minY + r.width * 0.2))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/// The lid, hinged on the box's back edge: flat over the cards when shut, standing up behind them
/// when open.
private struct DeckLid: Shape {
    var open: Double
    var animatableData: Double {
        get { open }
        set { open = newValue }
    }

    func path(in r: CGRect) -> Path {
        let w = r.width / 1.2
        // Its front edge travels in an arc from the front of the box, up, to standing at the back.
        let turn = open * .pi * 0.62
        let reach = CGFloat(cos(turn)), rise = CGFloat(sin(turn))
        let dx = -0.2 * reach, dy = 0.11 * reach - 0.42 * rise
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * w, y: r.minY + y * w) }
        return Path { p in
            p.addLines([at(0.2, 0.13), at(1.2, 0.13), at(1.2 + dx, 0.13 + dy), at(0.2 + dx, 0.13 + dy)])
            p.closeSubpath()
        }
    }
}
