import SwiftUI

/// Route to someone else's shared want list, opened from a link (snapshot or living).
struct SharedWantListRoute: Hashable {
    let payload: ShareList.Payload
}

/// Someone else's want list, read against your own tin.
///
/// The web page can only show the list. In the app we can answer the question the recipient
/// actually has — *can I help them?* — so every card says whether you own it, and whether it's
/// already on your trade list. Cards you can offer sort first. Nothing here writes anything:
/// it's their list, and it isn't saved.
struct SharedWantListView: View {
    let payload: ShareList.Payload
    let store: CatalogStore
    let collection: CollectionModel

    private struct Row: Identifiable {
        let item: ShareList.Item
        let card: CardRecord?
        let owned: Int
        let forTrade: Int
        var id: String { item.c }
    }

    private var rows: [Row] {
        var owned: [String: Int] = [:], forTrade: [String: Int] = [:]
        for e in collection.entries {
            owned[e.cardId, default: 0] += e.qty
            if e.forTrade == true { forTrade[e.cardId, default: 0] += e.qty }
        }
        let cards = Dictionary(((try? store.cards(ids: payload.i.map(\.c))) ?? []).map { ($0.id, $0) },
                               uniquingKeysWith: { a, _ in a })
        let built = payload.i.map { item in
            Row(item: item, card: cards[item.c], owned: owned[item.c] ?? 0, forTrade: forTrade[item.c] ?? 0)
        }
        // Stable: within each group, their order (most valuable first) is kept.
        return built.filter { $0.forTrade > 0 } + built.filter { $0.forTrade == 0 && $0.owned > 0 }
            + built.filter { $0.owned == 0 }
    }

    var body: some View {
        let rows = rows
        let canOffer = rows.filter { $0.owned > 0 }.count
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(canOffer == 0 ? "You don't have any of these yet."
                         : "You have \(canOffer) of the \(rows.count) cards they want.")
                        .font(.headline)
                    Text("Their list, as shared. Nothing here is saved to your tin.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowSeparator(.hidden)
                // The other half of a trade: their trade list against your wishlist.
                NavigationLink(value: TradeMatchRoute(want: payload, trade: nil)) {
                    Label("Match with their trade list", systemImage: "arrow.left.arrow.right")
                }
            }
            Section {
                ForEach(rows) { row in
                    if let card = row.card {
                        CardLink(card.id) { rowView(row) }
                    } else {
                        rowView(row)
                    }
                }
            }
        }
        .listStyle(.plain)
        .cardZoomSpace()
        .navigationTitle(rows.count == 1 ? "1 card wanted" : "\(rows.count) cards wanted")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 12) {
            CardImageView(card: row.card, quality: "low")
                .growsIntoCardPage()
                .frame(width: 44)
            RowWithTrailing(minGap: 8) { words(row) } trailing: { ownership(row) }
        }
        .accessibilityElement(children: .combine)
    }

    private func words(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.item.n ?? row.card?.name ?? row.item.c).font(.body.weight(.semibold))
            if let set = row.item.s {
                Text(set).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if let p = row.item.p { Text(p.capitalized).font(.caption.weight(.semibold)) }
                if let t = row.item.t {
                    // A shared target is dollars by the link's contract (`ShareItems.want`),
                    // shown in the display currency like any other dollar amount.
                    Text("Target \(MoneyContext.current.usdText(t))")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func ownership(_ row: Row) -> some View {
        if row.forTrade > 0 {
            Label("On your trade list", systemImage: "arrow.left.arrow.right")
                .labelStyle(.iconOnly).foregroundStyle(Color.statusPositive)
                .accessibilityLabel("On your trade list, \(row.forTrade)")
        } else if row.owned > 0 {
            Text("You have ×\(row.owned)").font(.caption).foregroundStyle(.secondary)
        }
    }
}
