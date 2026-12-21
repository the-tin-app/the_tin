import Foundation

/// What goes into a shared want list or trade list — ONE definition for both kinds of link.
///
/// A snapshot link (`ShareList.link`) and a living link (`LiveShareModel`) must never disagree
/// about what a list contains, so the per-card mapping lives here and both call it. The list
/// screens build snapshot links from their cached catalog reads; the root view builds the living
/// link's items with `wants(…)` / `trades(…)` below, because the list can change from any screen.
@MainActor
enum ShareItems {
    /// One wanted card. The most you'd pay, priority and condition floor ride along — they're what turn a list of names
    /// into an ask. Normal priority is the default on the other side too, so it's not worth bytes.
    static func want(_ card: CardRecord, entry: WantEntry?, setName: String?) -> ShareList.Item {
        let priority = entry?.priority
        return ShareList.Item(c: card.id, n: card.name, s: setName,
                              t: entry?.targetUsd,
                              p: priority == nil || priority == .normal
                                 ? nil : priority?.label.lowercased(),
                              m: entry?.hunt?.minCondition.rawValue)
    }

    /// One copy up for trade. Names ride along because whoever opens the link usually doesn't
    /// have the app.
    static func trade(_ entry: CollectionEntry, card: CardRecord?, setName: String?) -> ShareList.Item {
        ShareList.Item(c: entry.cardId, n: card?.name, s: setName, q: entry.qty, d: entry.condition,
                       a: entry.askingUsd)
    }

    /// The whole wishlist, most valuable first (the same order a snapshot link truncates from).
    static func wants(_ wants: WantsModel, store: CatalogStore) -> [ShareList.Item] {
        let cards = (try? store.cards(ids: Array(wants.wanted))) ?? []
        let prices = ((try? store.prices(cardIds: cards.map(\.id))) ?? [:]).compactMapValues(\.rawUsd)
        let sets = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0) })
        let ordered = WishlistGrid.sorted(cards: cards, entries: wants.entries, prices: prices,
                                          setDates: sets.mapValues { $0.releaseDate ?? "" },
                                          by: .expensive)
        return ordered.map { want($0, entry: wants.entry($0.id), setName: sets[$0.setId]?.name) }
    }

    /// The whole trade list, in `tradeEntries` order (most valuable first).
    static func trades(_ model: CollectionModel, store: CatalogStore) -> [ShareList.Item] {
        let setNames = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0.name) })
        return model.tradeEntries.map { entry in
            // `try?` flattens the throwing optional: `card` is `CardRecord?`.
            let card = try? store.card(id: entry.cardId)
            return trade(entry, card: card, setName: card.flatMap { setNames[$0.setId] })
        }
    }
}
