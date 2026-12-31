import SwiftUI

/// Everywhere the Tin tab leads. The host pushes these (or switches tab), and the tab remembers
/// which one was tapped so its tile can grow into the screen (`TinZoom`).
enum TinRoute: Hashable {
    case everything, portfolio, movers
    /// A divider or a deck box.
    case divider(String)
    /// A binder or a display case.
    case binder(String)
    case door(TinDoor)
    case card(CardID)
}

/// Cards lying over each other, first one on top, spread across whatever width there is.
/// The arithmetic is `SpreadGeometry`.
struct CardSpread: Layout {
    var slots: Int
    var fraction: CGFloat = 0.27
    var maxCard: CGFloat = 150

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 340, height: 0)).width
        let usable = width.isFinite ? width : 340
        return CGSize(width: usable, height: CGFloat(geometry(1, usable).card.height) + 4)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let g = geometry(subviews.count, bounds.width)
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(g.lefts[i]), y: bounds.minY + 2), anchor: .topLeading,
                       proposal: ProposedViewSize(width: CGFloat(g.card.width), height: CGFloat(g.card.height)))
        }
    }

    private func geometry(_ count: Int, _ width: CGFloat) -> (lefts: [Double], card: (width: Double, height: Double)) {
        SpreadGeometry.place(count: count, width: Double(width), slots: slots,
                             fraction: Double(fraction), maxCard: Double(maxCard))
    }
}

/// A spread of card art, or the outline of one card when there is none.
struct CardSpreadView: View {
    let cards: [CardRecord]
    var slots = 5
    var fraction: CGFloat = 0.27

    var body: some View {
        CardSpread(slots: slots, fraction: fraction) {
            if cards.isEmpty {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4]))
            } else {
                ForEach(Array(cards.prefix(slots).enumerated()), id: \.element.id) { i, card in
                    CardImageView(card: card, quality: "low")
                        .rotationEffect(.degrees(i.isMultiple(of: 2) ? -1.5 : 1.5))
                        .shadow(color: .black.opacity(0.25), radius: 2, x: 1, y: 1)
                        .zIndex(Double(slots - i))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The coloured index tab with the penned label. One drawing for the full-width tray and the
/// half-width one.
struct DividerTab: View {
    let name: String
    let color: Color

    var body: some View {
        Text(name)
            .font(.system(.caption, design: .serif).italic().weight(.semibold))
            .foregroundStyle(.black.opacity(0.65))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.top, 4).padding(.bottom, 12)
            .background(color.gradient)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
            .padding(.horizontal, 12)
    }
}

/// A divider at half the screen's width. Its value is caption-sized on purpose: the rounded money
/// face is for one number per screen (DESIGN.md), and that is the tin's total.
struct DividerCell: View {
    let name: String
    let color: Color
    let cards: [CardRecord]   // distinct, newest first
    let count: Int
    let value: Money
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        VStack(alignment: .leading, spacing: -8) {
            DividerTab(name: name, color: color)
            VStack(alignment: .leading, spacing: 6) {
                CardSpreadView(cards: cards)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(count) \(count == 1 ? "card" : "cards")")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if !hidesPrices {
                        Text(MoneyContext.current.text(value, fraction: 0))
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .animatedNumber(value.single?.value ?? 0)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TinRiffleRow.spoken(name: name, count: count, value: hidesPrices ? nil : value))
        .accessibilityAddTraits(.isButton)
    }
}

/// One screen beside the dividers: its symbol, its name, and how much is in it.
struct TinDoorTile: View {
    let door: TinDoor
    let count: Int?
    /// Something new since the screen was last opened (Watching).
    var dot = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: door.systemImage).foregroundStyle(tint)
                Spacer(minLength: 0)
                if let count { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                if dot { Circle().fill(.tint).frame(width: 7, height: 7) }
            }
            .font(.subheadline)
            Text(door.title)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
    }

    private var spoken: String {
        var parts = [door.title]
        if let count { parts.append("\(count)") }
        if dot { parts.append("new since you last looked") }
        return parts.joined(separator: ", ")
    }

    private var tint: Color {
        switch door {
        case .wishlist: return .pink
        case .watching: return .teal
        case .forTrade: return .orange
        }
    }
}

/// A heading over part of the Tin tab, with one thing to do at its end.
struct TinSectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing.font(.subheadline)
        }
        .padding(.top, 4)
    }
}

/// News first: the cards that moved the tin most this week, as cards.
struct TinMovesRow: View {
    let rows: [Movers.Row]
    let card: (String) -> CardRecord?
    let open: (CardID) -> Void
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 104

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(rows) { row in
                    let record = card(row.cardId)
                    // Opens on the printing and condition this move belongs to, as Movers does.
                    let id = CardID(raw: row.cardId,
                                    highlight: CardHighlight(printing: row.printing, condition: row.condition))
                    Button { open(id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            CardImageView(card: record, quality: "low")
                            HStack(spacing: 2) {
                                Text(change(row))
                                Spacer(minLength: 2)
                                if let pct = row.pct {
                                    Image(systemName: row.impact > 0 ? "arrow.up" : "arrow.down").imageScale(.small)
                                    Text(abs(pct), format: .percent.precision(.fractionLength(0)))
                                }
                            }
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(row.impact > 0 ? Color.statusPositive : Color.statusNegative)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(width: min(width, 170))
                    }
                    .pressableTile()
                    .tinZoomSource(.card(id), cornerRadius: 8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(row, name: record?.name ?? row.cardId))
                    .accessibilityAddTraits(.isButton)
                }
            }
        }
    }

    private func spoken(_ row: Movers.Row, name: String) -> String {
        let ctx = MoneyContext.current
        let amount = ctx.spoken(ctx.usd(abs(row.impact)))
        return "\(name), \(row.impact > 0 ? "up" : "down") \(amount) this week"
    }

    private func change(_ row: Movers.Row) -> String {
        let ctx = MoneyContext.current
        return ctx.signedText(ctx.usd(row.impact) ?? .zero, fraction: 0)
    }
}

/// A wishlist card that got cheaper this week, with what a row needs to draw it.
struct TinDropItem: Identifiable, Equatable {
    let drop: TinNews.Drop
    let card: CardRecord
    let marketUsd: Double?
    let marketEur: Double?
    var id: String { drop.cardId }

    static func == (a: Self, b: Self) -> Bool { a.drop == b.drop && a.marketUsd == b.marketUsd && a.marketEur == b.marketEur }

    /// Four reads for the whole wishlist, off the main thread.
    static func load(wishlist: [String: WantEntry], store: CatalogStore) async -> [TinDropItem] {
        guard !wishlist.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let ids = Array(wishlist.keys)
            // `.raw` with an empty key is the ungraded market row, as Watching reads it.
            let pcts = ((try? store.deltas(cardIds: ids)) ?? [:]).compactMapValues { records in
                records.first { $0.kind == .raw && $0.key.isEmpty }?.pct7d
            }
            guard !pcts.isEmpty else { return [] }
            let prices = (try? store.prices(cardIds: Array(pcts.keys))) ?? [:]
            let usd = prices.compactMapValues(\.rawUsd), eur = prices.compactMapValues(\.rawEur)
            let drops = TinNews.drops(wishlist: wishlist, pct7d: pcts, usd: usd, eur: eur)
            let cards = Dictionary(((try? store.cards(ids: drops.map(\.cardId))) ?? []).map { ($0.id, $0) },
                                   uniquingKeysWith: { a, _ in a })
            return drops.compactMap { d in
                cards[d.cardId].map { TinDropItem(drop: d, card: $0, marketUsd: usd[d.cardId], marketEur: eur[d.cardId]) }
            }
        }.value
    }
}

struct TinDropsRow: View {
    let items: [TinDropItem]
    let open: (CardID) -> Void
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 178

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(items) { item in
                    Button { open(CardID(raw: item.id)) } label: {
                        HStack(spacing: 10) {
                            CardImageView(card: item.card, quality: "low").frame(width: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(price(item)).font(.subheadline.weight(.semibold)).monospacedDigit()
                                Text(note(item)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .frame(width: min(width, 300))
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .pressableTile()
                    .tinZoomSource(.card(CardID(raw: item.id)))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.card.name), \(price(item)), \(note(item))")
                    .accessibilityAddTraits(.isButton)
                }
            }
        }
    }

    private func price(_ item: TinDropItem) -> String {
        MoneyContext.current.text(MoneyContext.current.market(usd: item.marketUsd, eur: item.marketEur))
    }

    /// "down 12%" — in words, so the caption never leans on colour or an arrow.
    private func note(_ item: TinDropItem) -> String {
        let down = "down \(abs(item.drop.pct7d).formatted(.percent.precision(.fractionLength(0))))"
        return item.drop.atTarget ? down + ", at your price" : down
    }
}

/// The long-press actions of a divider, said out loud. The same at either width.
struct DividerAccessibility: ViewModifier {
    struct Actions {
        let rename, flip, tradeSheet, delete: () -> Void
    }
    let actions: Actions

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "Rename", actions.rename)
            .accessibilityAction(named: "Flip through cards", actions.flip)
            .accessibilityAction(named: "Trade sheet", actions.tradeSheet)
            .accessibilityAction(named: "Delete divider", actions.delete)
    }
}
