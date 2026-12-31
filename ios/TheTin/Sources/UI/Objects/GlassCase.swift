import SwiftUI

/// A display case seen from the front: a wooden frame, a lit back, glass shelves with the cards
/// standing on them, and its name on a plate.
struct GlassCase<Spot: View>: View {
    let name: String
    let metrics: CaseMetrics
    /// Off while the case is being walked up to; its lights come on as it opens.
    var lit = true
    /// The least the frame may be across, so a case one card wide still has room for its name.
    var minWidth: CGFloat = 0
    @ViewBuilder let spot: (Int) -> Spot

    var body: some View {
        VStack(spacing: 0) {
            glass
            Text(name)
                .font(.system(.footnote, design: .serif).italic().weight(.semibold))
                .foregroundStyle(.black.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 10).padding(.vertical, 2)
                .background(ObjectColors.label, in: RoundedRectangle(cornerRadius: 3))
                .padding(.horizontal, 4)
                .frame(minHeight: metrics.plate)
        }
        .padding(.top, metrics.rim).padding(.horizontal, metrics.rim)
        // Its own width, not the name's: a long name shortens instead of widening the case.
        .frame(width: max(minWidth, CGFloat(metrics.width)))
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [ObjectColors.wood, ObjectColors.woodDark], startPoint: .top, endPoint: .bottom))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.18)) }
        }
    }

    private var glass: some View {
        VStack(spacing: 0) {
            ForEach(0..<metrics.rows, id: \.self) { row in
                HStack(spacing: metrics.gap) {
                    ForEach(0..<metrics.cols, id: \.self) { col in
                        spot(row * metrics.cols + col)
                            .frame(width: metrics.card, height: metrics.cardHeight)
                    }
                }
                .padding(.top, metrics.headroom)
                .padding(.horizontal, metrics.gap)
                Rectangle().fill(ObjectColors.glassShelf.opacity(0.75))
                    .frame(height: metrics.shelf)
                    .overlay(alignment: .top) { Color.white.opacity(0.85).frame(height: 1) }
            }
        }
        .padding(.bottom, metrics.headroom * 0.4)
        .frame(maxWidth: .infinity)
        .background {
            ObjectColors.velvet.overlay {
                LinearGradient(colors: [ObjectColors.lamp.opacity(0.42), ObjectColors.lamp.opacity(0)],
                               startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.8))
                    .opacity(lit ? 1 : 0)
            }
        }
        .overlay { Color.black.opacity(lit ? 0 : 0.55).allowsHitTesting(false) }
        .overlay {
            GlassGlare(shift: lit ? 0 : -0.5).fill(.white.opacity(0.07)).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

/// Two bands of light across the glass. They slide as the lights come on.
private struct GlassGlare: Shape {
    var shift: CGFloat
    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func path(in r: CGRect) -> Path {
        Path { p in
            for (from, wide) in [(0.10, 0.10), (0.24, 0.035)] as [(CGFloat, CGFloat)] {
                let x = r.minX + r.width * (from + shift), w = r.width * wide, lean = r.width * 0.22
                p.addLines([CGPoint(x: x + lean, y: r.minY), CGPoint(x: x + lean + w, y: r.minY),
                            CGPoint(x: x + w, y: r.maxY), CGPoint(x: x, y: r.maxY)])
                p.closeSubpath()
            }
        }
    }
}

/// A display case on the Tin tab's shelf, with the cards that are in it.
struct DisplayCaseTile: View {
    let place: Place
    let pockets: [BinderPocket]
    let store: CatalogStore
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 190
    @ScaledMetric(relativeTo: .footnote) private var plate: CGFloat = 26
    @State private var cards: [String: CardRecord] = [:]

    var body: some View {
        let shape = place.shape ?? .default
        let m = CaseMetrics.fitting(rows: shape.rows, cols: shape.cols, width: 300,
                                    height: Double(min(height, 260)), plate: Double(plate))
        GlassCase(name: place.name, metrics: m, minWidth: 104) { spot($0, m) }
            .task(id: m.showsArt ? Set(pockets.compactMap(\.cardId)) : []) {
                guard m.showsArt else { return }
                let found = await PocketCards.records(pockets, store)
                if !Task.isCancelled { cards = found }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder private func spot(_ i: Int, _ m: CaseMetrics) -> some View {
        let pocket = pockets.indices.contains(i) ? pockets[i] : nil
        let corner = m.card * 0.06
        if let pocket, !pocket.isEmpty {
            if m.showsArt {
                CardImageView(card: pocket.cardId.flatMap { cards[$0] }, quality: "low")
                    .opacity(pocket.isMissing ? 0.3 : 1)
            } else {
                RoundedRectangle(cornerRadius: corner)
                    .fill(DividerPalette.color(for: place.id).opacity(pocket.isMissing ? 0.3 : 1))
            }
        } else {
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(.white.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3]))
        }
    }
}
