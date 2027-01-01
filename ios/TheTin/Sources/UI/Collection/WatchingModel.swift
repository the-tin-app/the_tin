import Foundation
import Observation

/// The sections of the Watching screen, each read straight from the catalog or from the
/// already-persisted widget snapshot.
///
/// **There is no event log and no diff.** A screen shows STATE — "you're watching for $75 and
/// it's $71" is correct every time you look at it. The edge-triggering the deleted price alerts
/// needed existed only because a *notification* repeats; nothing here repeats.
///
/// ⚠️ Three of the sections are empty on the **casual** tier, where `price_history` and
/// `price_delta` ship with zero rows — and the simulator is always casual, because App Attest
/// can't run there. Each section hides itself rather than rendering a flat line: an empty
/// history still buckets into something that *looks* like a trend, which is the trap the widget
/// fell into once already (`CollectionView` gates on `cardsWithHistory > 0`, not point count).
@MainActor @Observable final class WatchingModel {

    struct HuntingItem: Identifiable {
        let card: CardRecord
        let entry: WantEntry?
        let setName: String?
        let printedTotal: Int?
        let marketUsd: Double?
        var marketEur: Double? = nil
        let delta7d: Double?
        var id: String { card.id }
    }

    /// A wishlist card at or under the price set for it. Both amounts are in the target's own
    /// currency, the one they were compared in.
    struct ReachedItem: Identifiable {
        let card: CardRecord
        let target: Double
        let market: Double
        let currency: Currency
        var id: String { card.id }
    }

    struct DropItem: Identifiable {
        let card: CardRecord
        let targetUsd: Double?
        var targetCurrency: Currency = .usd
        let marketUsd: Double?
        var marketEur: Double? = nil
        let pct7d: Double
        var id: String { card.id }
    }

    struct Trend: Equatable {
        let upWeeks: Int
        let totalWeeks: Int
        /// Change across the whole window, as a fraction.
        let pct: Double
    }

    struct GrailItem: Identifiable {
        let card: CardRecord
        let marketUsd: Double?
        var marketEur: Double? = nil
        let trend: Trend
        var id: String { card.id }
    }

    private(set) var reached: [ReachedItem] = []
    private(set) var hunting: [HuntingItem] = []
    private(set) var tin: WidgetSnapshot?
    private(set) var drops: [DropItem] = []
    private(set) var grails: [GrailItem] = []
    private(set) var asOf: String?
    /// What is on the screen that could be news, for the dot (`hasUnseen`).
    private(set) var news = News()
    /// Any wishlist card with a weekly change at all, which the smallest catalog has none of.
    private(set) var hasWeeklyPrices = false
    private(set) var loaded = false

    /// The grail trend window, in weekly steps. Fixed at 8 so the sentence ("up 6 of the last 8
    /// weeks") and the percentage describe the same span.
    nonisolated static let trendWeeks = 8
    /// Rows in the drops section. It is a summary, not a second wishlist.
    nonisolated static let maxDrops = 5

    // MARK: - Decisions (pure, tested)

    /// Wishlist cards eligible for the drops section: everything you want that you are NOT
    /// hunting. A hunted card already leads the screen.
    nonisolated static func dropCandidateIds(entries: [String: WantEntry]) -> [String] {
        entries.filter { $0.value.hunt == nil }.keys.sorted()
    }

    /// Biggest drops first, only past Discover's threshold, capped.
    ///
    /// ⚠️ `pct7d` is a **fraction** (−0.12 is a 12% drop), and `DiscoverConstants.dealsMaxPct7d`
    /// is reused rather than a second definition of "a drop" being invented here — two constants
    /// would drift, and one of them being wrong by 100× is exactly how the Deals filter came to
    /// match nothing for months.
    nonisolated static func rankedDrops(pct7dById: [String: Double]) -> [String] {
        pct7dById
            .filter { $0.value < DiscoverConstants.dealsMaxPct7d }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .prefix(maxDrops)
            .map(\.key)
    }

    /// "Up N of the last M weeks", plus the change across that same window. `nil` when there
    /// isn't enough history to say anything — which is every card on the casual tier.
    nonisolated static func trend(weeklyUsd: [Double]) -> Trend? {
        let window = Array(weeklyUsd.suffix(trendWeeks + 1))
        guard window.count >= 2, let first = window.first, let last = window.last, first > 0
        else { return nil }
        let up = zip(window, window.dropFirst()).filter { $1 > $0 }.count
        return Trend(upWeeks: up, totalWeeks: window.count - 1, pct: (last - first) / first)
    }

    /// Wishlist cards at or under the price set for them, furthest under first, as the notification
    /// orders them. Hunted cards too: the price you named is the one thing you asked to hear about.
    nonisolated static func reached(entries: [String: WantEntry], usd: [String: Double],
                                    eur: [String: Double]) -> [String] {
        entries.compactMap { id, want -> (id: String, share: Double)? in
            guard let target = want.targetUsd, target > 0,
                  let market = want.marketForTarget(usd: usd[id], eur: eur[id]), market <= target else { return nil }
            return (id, market / target)
        }
        .sorted { ($0.share, $0.id) < ($1.share, $1.id) }
        .map(\.id)
    }

    /// The part of the screen that says something happened: cards at your price, and the week's
    /// biggest drops among the rest. Hunts and grail trends are there every day, so they aren't news.
    struct News: Equatable, Sendable {
        var reached: [String] = []
        var drops: [String] = []

        var keys: Set<String> { Set(reached.map { "reached " + $0 } + drops.map { "drop " + $0 }) }
        /// As remembered on the last visit (`AppConfig.watchingSeen`).
        var stored: String { keys.sorted().joined(separator: "\n") }
    }

    /// A card at your price isn't repeated among the drops, for the reason a hunted one isn't.
    nonisolated static func news(entries: [String: WantEntry], pct7d: [String: Double],
                                 usd: [String: Double], eur: [String: Double]) -> News {
        let reached = reached(entries: entries, usd: usd, eur: eur)
        let others = Set(dropCandidateIds(entries: entries)).subtracting(reached)
        return News(reached: reached, drops: rankedDrops(pct7dById: pct7d.filter { others.contains($0.key) }))
    }

    /// The same for the Tin tab's tile, which has none of the screen's data. Off the main thread.
    nonisolated static func news(wishlist: [String: WantEntry], store: CatalogStore) async -> News {
        guard !wishlist.isEmpty else { return News() }
        return await Task.detached(priority: .utility) {
            let ids = Array(wishlist.keys)
            let prices = (try? store.prices(cardIds: ids)) ?? [:]
            return news(entries: wishlist, pct7d: weekly((try? store.deltas(cardIds: ids)) ?? [:]),
                        usd: prices.compactMapValues(\.rawUsd), eur: prices.compactMapValues(\.rawEur))
        }.value
    }

    /// `kind == .raw, key == ""` is the ungraded market row — the same one Browse's biggest-drop
    /// sort joins on.
    nonisolated static func weekly(_ deltas: [String: [DeltaRecord]]) -> [String: Double] {
        deltas.compactMapValues { records in records.first { $0.kind == .raw && $0.key.isEmpty }?.pct7d }
    }

    /// Whether the Tin tile shows its dot: something on the screen that wasn't there on the last
    /// visit. It used to compare price dates only, so it lit with every nightly update, for an empty
    /// screen as well. `seen` is `News.stored` from that visit.
    nonisolated static func hasUnseen(_ news: News, seen: String?) -> Bool {
        let old = Set((seen ?? "").split(separator: "\n").map(String.init))
        return !news.keys.isSubset(of: old)
    }

    // MARK: - Load

    func load(store: CatalogStore, wants: WantsModel) async {
        let entries = wants.entries
        let huntIds = entries.filter { $0.value.hunt != nil }.map(\.key)
        let grailIds = entries.filter { $0.value.priority == .grail }.map(\.key)
        let allIds = Array(entries.keys)

        let cardsById = Dictionary(uniqueKeysWithValues:
            ((try? store.cards(ids: allIds)) ?? []).map { ($0.id, $0) })
        // compactMapValues: a null raw_usd (EUR- or graded-only) is unpriced, not $0.
        let records = (try? store.prices(cardIds: allIds)) ?? [:]
        let prices = records.compactMapValues(\.rawUsd)
        let eurPrices = records.compactMapValues(\.rawEur)
        let deltas = (try? store.deltas(cardIds: allIds)) ?? [:]
        let setsById = Dictionary(uniqueKeysWithValues:
            ((try? store.sets()) ?? []).map { ($0.id, $0) })

        let pct7d = Self.weekly(deltas)
        hasWeeklyPrices = !pct7d.isEmpty
        news = Self.news(entries: entries, pct7d: pct7d, usd: prices, eur: eurPrices)
        reached = news.reached.compactMap { id in
            guard let card = cardsById[id], let want = entries[id], let target = want.targetUsd,
                  let market = want.marketForTarget(usd: prices[id], eur: eurPrices[id]) else { return nil }
            return ReachedItem(card: card, target: target, market: market, currency: want.currencyValue)
        }

        var printedTotals: [String: Int] = [:]
        for setId in Set(huntIds.compactMap { cardsById[$0]?.setId }) {
            printedTotals[setId] = try? store.printedTotal(setId: setId)
        }

        hunting = WishlistGrid
            .huntSorted(cards: huntIds.compactMap { cardsById[$0] }, entries: entries,
                        prices: prices, eurPrices: eurPrices)
            .map { card in
                HuntingItem(card: card, entry: entries[card.id],
                            setName: setsById[card.setId]?.name,
                            printedTotal: printedTotals[card.setId],
                            marketUsd: prices[card.id], marketEur: eurPrices[card.id],
                            delta7d: pct7d[card.id])
            }

        drops = news.drops.compactMap { id in
            guard let card = cardsById[id], let pct = pct7d[id] else { return nil }
            return DropItem(card: card, targetUsd: entries[id]?.targetUsd,
                            targetCurrency: entries[id]?.currencyValue ?? .usd,
                            marketUsd: prices[id], marketEur: eurPrices[id], pct7d: pct)
        }

        let histories = (try? store.priceHistory(cardIds: grailIds)) ?? [:]
        grails = grailIds.compactMap { id -> GrailItem? in
            guard let card = cardsById[id],
                  let t = Self.trend(weeklyUsd: (histories[id] ?? []).map(\.value))
            else { return nil }
            return GrailItem(card: card, marketUsd: prices[id], marketEur: eurPrices[id], trend: t)
        }
        .sorted { abs($0.trend.pct) > abs($1.trend.pct) }

        // The tin's weekly movement is ALREADY computed and persisted for the widget. Do not
        // call `PortfolioHistory.series` here: it is one SQL query per priced card, which is
        // why `CollectionView` moved it off the main actor.
        tin = WidgetShared.loadSnapshot()
        asOf = (try? store.priceAsOf()) ?? nil
        loaded = true
    }
}
