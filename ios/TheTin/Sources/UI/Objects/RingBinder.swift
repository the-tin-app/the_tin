import SwiftUI

/// The front cover of a ring binder: spine, rings, a card or a photo in its window, and the name on a
/// label. Fills whatever it is given, so the cover on the shelf and the one that swings open over the
/// pages are the same drawing.
struct BinderFront: View {
    let name: String
    let color: Color
    var card: CardRecord? = nil
    var photo: UIImage? = nil

    var body: some View {
        GeometryReader { geo in
            // One unit is a point on the shelf's cover, which is 116 across. The type follows it:
            // this is a drawing of a label, on a tile whose width already follows Dynamic Type.
            let u = max(0.1, min(geo.size.width / 104, geo.size.height / 144))
            ZStack(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 4 * u, bottomLeadingRadius: 4 * u,
                                       bottomTrailingRadius: 8 * u, topTrailingRadius: 8 * u)
                    .fill(color)
                Color.black.opacity(0.2).frame(width: 17 * u)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4 * u, bottomLeadingRadius: 4 * u))
                VStack(spacing: 7 * u) {
                    window(u).frame(maxHeight: .infinity)
                    label(u)
                }
                .padding(EdgeInsets(top: 10 * u, leading: 26 * u, bottom: 9 * u, trailing: 8 * u))
                rings(u)
            }
        }
    }

    @ViewBuilder private func window(_ u: CGFloat) -> some View {
        if let photo {
            Color.clear
                .overlay { Image(uiImage: photo).resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius: 4 * u))
        } else if let card {
            CardImageView(card: card, quality: "low")
                .padding(3 * u)
                .background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 5 * u))
        } else {
            Color.clear
        }
    }

    private func label(_ u: CGFloat) -> some View {
        Text(name.isEmpty ? " " : name)
            .font(.system(size: 12 * u, design: .serif).italic().weight(.semibold))
            .foregroundStyle(.black.opacity(0.72))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 5 * u).padding(.vertical, 3 * u)
            .frame(maxWidth: .infinity)
            .background(ObjectColors.label, in: RoundedRectangle(cornerRadius: 3 * u))
    }

    private func rings(_ u: CGFloat) -> some View {
        VStack {
            ForEach(0..<3, id: \.self) { i in
                if i > 0 { Spacer() }
                Capsule()
                    .fill(LinearGradient(colors: [.white, ObjectColors.ringDark], startPoint: .top, endPoint: .bottom))
                    .frame(width: 19 * u, height: 7 * u)
            }
        }
        .padding(.vertical, 19 * u)
        .padding(.leading, 5 * u)
    }
}

/// A ring binder standing on the shelf: the front, the edges of its pages and the back cover. The more
/// pages it has, the thicker it stands.
struct BinderCoverView: View {
    static let ratio: CGFloat = 0.8
    let name: String
    let color: Color
    var card: CardRecord? = nil
    var photo: UIImage? = nil
    var pages = 1

    var body: some View {
        let edges = BinderThickness.edges(pages: pages)
        let depth = CGFloat(edges) * 1.6 + 3
        BinderFront(name: name, color: color, card: card, photo: photo)
            .padding(.trailing, depth)
            .background(alignment: .trailing) {
                HStack(spacing: 0) {
                    ForEach(0..<edges, id: \.self) { i in
                        Rectangle().fill(i.isMultiple(of: 2) ? Color.white : ObjectColors.ringDark.opacity(0.6)).frame(width: 1.6)
                    }
                }
                .padding(.vertical, 4)
                .padding(.trailing, 3)
            }
            .background {
                RoundedRectangle(cornerRadius: 8).fill(color)
                    .overlay { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.32)) }
                    .padding(.leading, 6)
            }
            .aspectRatio(Self.ratio, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

/// `BinderCoverView` for a saved binder, or one being edited: looks its art and photo up.
struct SavedBinderCover: View {
    let binder: Place
    let store: CatalogStore
    var pages = 1
    /// Just the front, for the cover that swings open over the pages.
    var frontOnly = false
    @State private var photo: UIImage?

    var body: some View {
        let card = binder.cover?.cardId.flatMap { try? store.card(id: $0) }
        Group {
            if frontOnly {
                BinderFront(name: binder.name, color: Self.color(binder), card: card, photo: photo)
            } else {
                BinderCoverView(name: binder.name, color: Self.color(binder), card: card, photo: photo, pages: pages)
            }
        }
        .task(id: binder.cover?.photo) {
            guard let file = binder.cover?.photo else { photo = nil; return }
            let id = binder.id
            photo = await Task.detached(priority: .userInitiated) {
                PhotoStore.default().image(entryId: id, file: file)
            }.value
        }
    }

    static func color(_ binder: Place) -> Color {
        if let i = binder.cover?.color, DividerPalette.colors.indices.contains(i) { return DividerPalette.colors[i] }
        return DividerPalette.color(for: binder.id)
    }
}

/// The open binder that pages lie in: its cover round the edge, and the pages still to come.
struct OpenBinderBoards: View {
    let color: Color
    @Environment(\.colorScheme) private var scheme

    /// Where the top page lies on the boards.
    static let pageInsets = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 18)

    var body: some View {
        ZStack(alignment: .leading) {
            UnevenRoundedRectangle(bottomTrailingRadius: 16, topTrailingRadius: 16)
                .fill(color)
                .overlay {
                    UnevenRoundedRectangle(bottomTrailingRadius: 16, topTrailingRadius: 16)
                        .fill(.black.opacity(scheme == .dark ? 0.35 : 0.12))
                }
            Color.black.opacity(0.14).frame(width: 20)
            ForEach([3, 2, 1], id: \.self) { i in
                BinderSheet.shape.fill(ObjectColors.pageEdge)
                    .overlay { BinderSheet.shape.stroke(.black.opacity(0.10), lineWidth: 0.5) }
                    .padding(.vertical, CGFloat(i))
                    .padding(Self.pageInsets)
                    .padding(.trailing, CGFloat(-3 * i))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The paper of one page, with the holes its rings go through.
enum BinderSheet {
    static let shape = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4,
                                              bottomTrailingRadius: 10, topTrailingRadius: 10)
    /// Room for the rings.
    static let margin: CGFloat = 32
    /// How far down the page the rings sit.
    static let rings: [CGFloat] = [0.14, 0.5, 0.86]
}

struct BinderSheetBackground: View {
    var body: some View {
        BinderSheet.shape.fill(ObjectColors.page)
            .overlay {
                GeometryReader { geo in
                    ForEach(BinderSheet.rings, id: \.self) { y in
                        Circle().fill(.black.opacity(0.45)).frame(width: 10, height: 10)
                            .position(x: 16, y: geo.size.height * y)
                    }
                }
            }
    }
}

/// The three rings, over the pages.
struct BinderRings: View {
    var body: some View {
        GeometryReader { geo in
            ForEach(BinderSheet.rings, id: \.self) { y in
                RingArc().stroke(ObjectColors.ringDark, style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                    .overlay { RingArc().stroke(ObjectColors.ringLight, style: StrokeStyle(lineWidth: 3.5, lineCap: .round)) }
                    .frame(width: 28, height: 18)
                    .position(x: 16, y: geo.size.height * y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The part of a ring that shows: from under the cover, over, and down into the hole.
private struct RingArc: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.maxY - 4))
            p.addCurve(to: CGPoint(x: r.minX + r.width * 0.56, y: r.midY),
                       control1: CGPoint(x: r.minX + 2, y: r.minY - 3), control2: CGPoint(x: r.midX + 4, y: r.minY - 1))
        }
    }
}

extension View {
    /// One page of a binder in a paging scroll view, turning on the rings.
    ///
    /// The scroll view still does the paging, so the swipe, the edge swipe back, VoiceOver and a
    /// keyboard all work as they do anywhere. This only changes where a page is drawn: a page on its
    /// way in lies still under the one above, and a page on its way out swings up on its left edge
    /// instead of sliding off.
    func binderPage(index: Int, reduceMotion: Bool) -> some View {
        visualEffect { content, proxy in
            let frame = proxy.frame(in: .scrollView(axis: .horizontal))
            let x = reduceMotion || frame.width <= 0 ? 0 : frame.minX / frame.width
            let turned = min(max(-x, 0), 1), waiting = min(max(x, 0), 1)
            let angle = 115 * Double(turned)
            return content
                .brightness(index == 0 ? 0 : -0.08 * Double(waiting))
                .rotation3DEffect(.degrees(-angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.4)
                .opacity(angle < 89 ? 1 : 0)
                .offset(x: reduceMotion ? 0 : -frame.minX)
        }
        .zIndex(Double(-index))
    }
}
