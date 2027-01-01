import SwiftUI

extension View {
    /// Makes paged cards read as a stack: the next one waits underneath while the top one slides
    /// away (#197, "display as stack"). Reduce Motion gets plain pages.
    ///
    /// - Parameter index: the page's position, first on top.
    func stackedPage(index: Int, reduceMotion: Bool) -> some View {
        self
            // Opaque, or the card underneath shows through the one on top.
            .background(Color(.systemBackground))
            .visualEffect { content, proxy in
                let frame = proxy.frame(in: .scrollView(axis: .horizontal))
                // How far this page still has to come in; 0 once it's on top or already gone.
                let ahead = reduceMotion ? 0 : max(0, frame.minX)
                let depth = frame.width > 0 ? min(1, ahead / frame.width) : 0
                return content
                    .scaleEffect(1 - depth * 0.06)
                    .offset(x: -ahead)
            }
            .zIndex(Double(-index))
    }
}

/// Flip through any list of cards one at a time — a set, a Pokémon's cards — the way a divider's
/// "Flip through" already works for cards you own.
struct CardFlipView: View {
    let title: String
    let cards: [CardRecord]
    let store: CatalogStore
    var collection: CollectionModel? = nil
    var wants: WantsModel? = nil
    @State private var pageId: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let owned = Dictionary((collection?.entries ?? []).map { ($0.cardId, $0.qty) }, uniquingKeysWith: +)
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    CardFlipPage(card: card, owned: owned[card.id] ?? 0, store: store,
                                 collection: collection, wants: wants)
                        .containerRelativeFrame(.horizontal)
                        .stackedPage(index: index, reduceMotion: reduceMotion)
                        .id(card.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $pageId)
        .scrollIndicators(.hidden)
        .onChange(of: pageId) { _, new in
            guard let new, let i = cards.firstIndex(where: { $0.id == new }) else { return }
            AccessibilityNotification.Announcement("Card \(i + 1) of \(cards.count)").post()
        }
        .cardZoomSpace()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            let i = cards.firstIndex { $0.id == pageId } ?? 0
            Text("\(i + 1) of \(cards.count)")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.thinMaterial, in: Capsule())
                .padding(.bottom, 6)
        }
    }
}

private struct CardFlipPage: View {
    let card: CardRecord
    let owned: Int
    let store: CatalogStore
    let collection: CollectionModel?
    let wants: WantsModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CardImageView(card: card, quality: "high")
                    .growsIntoCardPage(card.id)
                    .frame(maxHeight: 380)
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
                    .frame(maxWidth: .infinity)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.name).font(.title3.bold())
                        Text("#\(card.number)\(card.rarity.map { " · \($0)" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let wants {
                        Button { wants.toggle(card.id) } label: {
                            Image(systemName: wants.isWanted(card.id) ? "heart.fill" : "heart")
                                .font(.title3).foregroundStyle(.pink) // contrast-ok: glyph, not text
                                .wishlistHeartFeel(isWanted: wants.isWanted(card.id))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(wants.isWanted(card.id) ? "Remove from wishlist" : "Add to wishlist")
                    }
                }
                if owned > 0 {
                    Label("^[\(owned) copy](inflect: true) in your tin", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                }
                CardPlaySection(card: card)
                CardPageLink(key: card.id) {
                    CardDetailView(model: CardDetailModel(store: store, card: card, history: CatalogPriceHistory(store: store)),
                                   store: store, collection: collection, wants: wants)
                } label: {
                    Label("Card details", systemImage: "info.circle")
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .padding(.bottom, 24)   // clear of the "3 of 12" capsule
        }
    }
}
