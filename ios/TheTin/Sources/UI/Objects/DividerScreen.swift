import SwiftUI

/// What a divider opens, with the other dividers' tabs still in reach across the top: tapping one
/// brings that divider to the front without going back to the tin. A deck box opens here too, and
/// has no tabs. Going back, the screen shrinks into whichever divider is at the front.
struct DividerScreen: View {
    let model: CollectionModel
    let store: CatalogStore
    var onGetStarted: ((CollectionView.GetStartedTab) -> Void)? = nil
    let zoom: TinZoom
    let zoomSpace: Namespace.ID
    @State private var shownId: String

    init(model: CollectionModel, store: CatalogStore, startId: String,
         onGetStarted: ((CollectionView.GetStartedTab) -> Void)?, zoom: TinZoom, zoomSpace: Namespace.ID) {
        self.model = model
        self.store = store
        self.onGetStarted = onGetStarted
        self.zoom = zoom
        self.zoomSpace = zoomSpace
        _shownId = State(initialValue: startId)
    }

    var body: some View {
        Group {
            if let group = model.groups.first(where: { $0.id == shownId }) {
                GroupDetailView(model: model, group: group, store: store, onGetStarted: onGetStarted,
                                bringForward: { shownId = $0 })
                    // A new divider is a new screen: its own sort, filter, search and opening.
                    .id(shownId)
            } else {
                ContentUnavailableView("This was deleted", systemImage: "folder")
            }
        }
        .tinZoomDestination(.divider(shownId), zoom, in: zoomSpace)
    }
}

/// Every divider's tab in one row that scrolls, the open one taller and in front.
struct DividerTabs: View {
    let dividers: [CardGroup]
    let current: String
    let isOpen: Bool
    let bringForward: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(dividers) { group in
                        let front = group.id == current
                        Button { if !front { bringForward(group.id) } } label: { tab(group, front: front) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(front ? "\(group.name), open" : "Open \(group.name)")
                            .accessibilityAddTraits(front ? [.isSelected, .isHeader] : [])
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 6)
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
    }

    @ViewBuilder private func tab(_ group: CardGroup, front: Bool) -> some View {
        // The one you picked comes up out of the row; the rest stay where they stood.
        let up = !front || isOpen || reduceMotion
        FolderTab(name: group.name, color: DividerPalette.color(for: group.id),
                  font: front ? .system(.title3, design: .serif) : .system(.footnote, design: .serif))
            .padding(.top, front ? 0 : 8)
            .offset(y: up ? 0 : 16)
            .frame(minHeight: 40, alignment: .bottom)
            .contentShape(Rectangle())
    }
}

/// The top of the open divider's own sheet: what it's worth and how many cards it holds.
struct DividerSheet: View {
    let color: Color
    let value: (total: Money, pricedCards: Int, totalCards: Int)
    let asOf: String?
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center) { amount.fixedSize(); Spacer(minLength: 12); facts(.trailing).fixedSize() }
            VStack(alignment: .leading, spacing: 6) { amount; facts(.leading) }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var amount: some View {
        if hidesPrices {
            number(Text("^[\(value.totalCards) card](inflect: true)"), Double(value.totalCards))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                number(Text(MoneyContext.current.text(value.total)), value.total.single?.value ?? 0)
                ConversionNote(money: value.total)
            }
        }
    }

    private func number(_ text: Text, _ value: Double) -> some View {
        text.font(.system(.title, design: .rounded).weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.black.opacity(0.82))
            .animatedNumber(value)
    }

    @ViewBuilder private func facts(_ side: HorizontalAlignment) -> some View {
        if !hidesPrices {
            VStack(alignment: side, spacing: 1) {
                Text(coverage).font(.footnote.weight(.medium)).foregroundStyle(.black.opacity(0.68))
                if let asOf { Text("as of \(asOf)").font(.caption2).foregroundStyle(.black.opacity(0.62)) }
            }
        }
    }

    /// Always says how much of the pile the number covers.
    private var coverage: String {
        let n = value.totalCards, cards = "\(n) \(n == 1 ? "card" : "cards")"
        return value.pricedCards == n ? "\(cards), all priced" : "\(cards), \(value.pricedCards) priced"
    }
}

/// One copy in an open divider: the top of the card, standing in front of the one above it, with its
/// name and price beside. A list row in every other way, so swiping, holding and ticking work.
///
/// The card is cut off at the row's own edge, which is where the next one starts. Nothing hangs out
/// of a row, so the list may recycle them in any order.
struct CardTopRow: View {
    let card: CardRecord?
    let entry: CollectionEntry
    let value: Money?
    let delta: DeltaRecord?
    /// Up, or still down in the tin.
    let risen: Bool
    /// Its turn to come up; nil for a row that is simply there.
    let turn: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var artWidth: CGFloat { typeSize.isAccessibilitySize ? 72 : 118 }
    private var isUp: Bool { risen || turn == nil }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Color.clear.frame(width: artWidth, height: 60)
            HStack(spacing: 8) {
                RowWithTrailing(minGap: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card?.name ?? entry.cardId).rowName(lines: 2)
                        Text(CollectionEntryRow.details(entry)).font(.caption).foregroundStyle(.secondary)
                        if let from = entry.acquiredFrom, !from.isEmpty {
                            Text("from \(from)").font(.caption2).foregroundStyle(.secondary)
                        }
                        TagLine(tags: entry.tagNames)
                    }
                } trailing: {
                    TrailingColumn {
                        CopyPriceLabel(language: entry.languageValue, value: value, hidesNoData: false)
                        DeltaBadge(record: delta)
                    }
                }
            }
            .padding(.vertical, 8)
            .opacity(isUp ? 1 : 0)
        }
        .background(alignment: .topLeading) { art }
        .animation(ObjectMotion.staggered(turn ?? 0, opening: risen, reduceMotion: reduceMotion), value: risen)
        .alignmentGuide(.listRowSeparatorLeading) { _ in artWidth + 14 }
    }

    /// The whole card, of which the row shows as much as it is tall.
    private var art: some View {
        CardImageView(card: card, quality: "low")
            .frame(width: artWidth, height: artWidth / 0.717)
            .shadow(color: .black.opacity(0.3), radius: 2, y: -1)
            .padding(.top, 4)
            .geometryGroup()   // art that finishes loading on the way up comes up with its card
            .offset(y: isUp || reduceMotion ? 0 : 70)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .growsIntoCardPage()
            .accessibilityHidden(true)
    }
}

/// The front edge of the tin, under the last card.
struct TinLip: View {
    var body: some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
            .fill(LinearGradient(colors: [ObjectColors.steelLight, ObjectColors.steel], startPoint: .top, endPoint: .bottom))
            .frame(height: 14)
            .accessibilityHidden(true)
    }
}
