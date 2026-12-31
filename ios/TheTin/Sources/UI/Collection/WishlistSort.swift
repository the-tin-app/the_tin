import Foundation

enum WishlistSort: String, CaseIterable, Identifiable {
    case priority, recentlyAdded, onSale, cheapest, expensive, releasedNewest, name
    /// The ones already in the tin lead: what to clear off the list, or what you still want better.
    case owned
    var id: String { rawValue }
    var label: String {
        switch self {
        case .priority: return "Priority"
        case .recentlyAdded: return "Recently added"
        case .onSale: return "On sale"
        case .cheapest: return "Cheapest"
        case .expensive: return "Most expensive"
        case .releasedNewest: return "Newest"
        case .name: return "A–Z"
        case .owned: return "In your tin first"
        }
    }
}

enum WishlistGrid {
    /// `prices` is raw USD market (nil = unpriced → sorts last for price-based orders);
    /// `eurPrices` is Cardmarket's, for the on-sale test of euro targets (`marketForTarget`);
    /// `entries` carries priority/target/addedAt; `setDates` maps setId → release-date string;
    /// `owned` is the card ids in the tin, for `.owned` only.
    static func sorted(cards: [CardRecord], entries: [String: WantEntry],
                       prices: [String: Double], eurPrices: [String: Double] = [:],
                       setDates: [String: String], owned: Set<String> = [],
                       by sort: WishlistSort) -> [CardRecord] {
        func price(_ c: CardRecord) -> Double? { prices[c.id] }
        func entry(_ c: CardRecord) -> WantEntry { entries[c.id] ?? WantEntry() }
        // (0, discount) for at/under-target cards (discount = price-target, more negative = deeper),
        // (1, 0) otherwise — so on-sale cards lead, deepest discount first.
        func onSaleKey(_ c: CardRecord) -> (Int, Double) {
            let e = entry(c)
            guard let t = e.targetUsd, let p = e.marketForTarget(usd: price(c), eur: eurPrices[c.id]),
                  p <= t else { return (1, 0) }
            return (0, (p - t) / max(t, 0.01))
        }
        func byPriority(_ x: CardRecord, _ y: CardRecord) -> Bool {
            let a = entry(x), b = entry(y)
            if a.priority != b.priority { return a.priority.rawValue < b.priority.rawValue }
            return (price(x) ?? -1) > (price(y) ?? -1)
        }
        switch sort {
        case .priority:
            return cards.sorted(by: byPriority)
        case .owned:
            return cards.sorted {
                let a = owned.contains($0.id), b = owned.contains($1.id)
                return a == b ? byPriority($0, $1) : a
            }
        case .recentlyAdded:
            return cards.sorted { entry($0).addedAt > entry($1).addedAt }
        case .onSale:
            return cards.sorted {
                let ka = onSaleKey($0), kb = onSaleKey($1)
                if ka.0 != kb.0 { return ka.0 < kb.0 }
                if ka.0 == 0 { return ka.1 < kb.1 }
                return $0.name < $1.name
            }
        case .cheapest:
            return cards.sorted { (price($0) ?? .greatestFiniteMagnitude) < (price($1) ?? .greatestFiniteMagnitude) }
        case .expensive:
            return cards.sorted { (price($0) ?? -1) > (price($1) ?? -1) }
        case .releasedNewest:
            return cards.sorted { (setDates[$0.setId] ?? "") > (setDates[$1.setId] ?? "") }
        case .name:
            return cards.sorted { $0.name < $1.name }
        }
    }

    /// Market price is at or below target (needs both a target and a known price).
    /// `price` is the dollar market, `eur` Cardmarket's; each target is held against its own.
    static func isOnSale(_ card: CardRecord, entry: WantEntry?, price: Double?, eur: Double? = nil) -> Bool {
        guard let t = entry?.targetUsd, let p = entry?.marketForTarget(usd: price, eur: eur) else { return false }
        return p <= t
    }

    /// Cards with a live hunt, ordered by how close the market is to your budget
    /// (`market / target`, ascending) — the top row is the one most likely to be buyable
    /// today, which is a different question from "cheapest" or "biggest discount".
    ///
    /// Unpriced cards sort last: with no market price there is nothing to rank against the
    /// budget, and slotting them at 0 would present unknown as "free".
    /// Ties break on how long you've been hunting, then card id, so the order is total. The old
    /// second key was the hunt's deadline; with no deadline, the longest-running hunt leads —
    /// it's the one you've been waiting on.
    static func huntSorted(cards: [CardRecord], entries: [String: WantEntry],
                           prices: [String: Double], eurPrices: [String: Double] = [:]) -> [CardRecord] {
        struct Key { let ratio: Double; let addedAt: Date; let id: String }
        let keyed: [(CardRecord, Key)] = cards.compactMap { card in
            guard let e = entries[card.id], e.hunt != nil,
                  let target = e.targetUsd, target > 0 else { return nil }
            let ratio = e.marketForTarget(usd: prices[card.id], eur: eurPrices[card.id])
                .map { $0 / target } ?? .greatestFiniteMagnitude
            return (card, Key(ratio: ratio, addedAt: e.addedAt, id: card.id))
        }
        return keyed.sorted { a, b in
            if a.1.ratio != b.1.ratio { return a.1.ratio < b.1.ratio }
            if a.1.addedAt != b.1.addedAt { return a.1.addedAt < b.1.addedAt }
            return a.1.id < b.1.id
        }.map(\.0)
    }
}
