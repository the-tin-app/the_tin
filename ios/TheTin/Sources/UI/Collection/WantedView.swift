import SwiftUI

/// The Wanted screen: the sets you're collecting, and the singles you're hunting.
///
/// These are two different kinds of wanting and they used to share one bucket. A set is a goal
/// with a finish line whose missing cards are a consequence; a single is a card you chose, with a
/// target price and a priority. Bulk-hearting a set's gap drowned the second kind in the first.
struct WantedView: View {
    let store: CatalogStore
    let wants: WantsModel
    var collection: CollectionModel? = nil
    var goals: SetGoalsModel? = nil
    /// Open on this segment rather than the last-used one. Set by links that mean a specific
    /// segment — Watching's "on the hunt" row — and deliberately NOT written back to
    /// `@AppStorage`, so arriving that way doesn't change what the pinned Wishlist row opens on.
    var initialScope: Scope? = nil

    @AppStorage(Scope.storageKey) private var scopeRaw: String = Scope.sets.rawValue
    /// The segment this visit is showing: `initialScope` for one that was navigated to
    /// deliberately, otherwise the stored choice.
    @State private var overrideScope: Scope?

    enum Scope: String, CaseIterable {
        case sets, singles, hunting

        /// One literal for the persisted segment choice. A second copy could desynchronise
        /// silently with every test still green — so there is only ever one.
        static let storageKey = "wantedScope"
        var label: String {
            switch self {
            case .sets: return "Sets"
            case .singles: return "Singles"
            case .hunting: return "Hunting"
            }
        }
    }

    private var scope: Scope { overrideScope ?? Scope(rawValue: scopeRaw) ?? .sets }

    /// Reads the resolved segment and, on a tap, commits it: touching the picker is the user
    /// choosing, and from then on this visit follows them rather than the link that opened it.
    private var scopeSelection: Binding<String> {
        Binding(get: { scope.rawValue },
                set: { scopeRaw = $0; overrideScope = nil })
    }

    var body: some View {
        Group {
            switch scope {
            case .sets:
                SetGoalsListView(store: store, goals: goals, collection: collection, wants: wants)
            case .singles:
                WantedCardsView(store: store, wants: wants, collection: collection, goals: goals)
            case .hunting:
                HuntingListView(store: store, wants: wants)
            }
        }
        // ⚠️ ONE title for all three segments, set HERE rather than in the children.
        // The children each titled themselves ("Wishlist", "Hunting", and nothing for Sets), so
        // the screen behind the pinned row was named by whichever segment was last used — a
        // choice persisted in `@AppStorage("wantedScope")` and therefore sticky across launches.
        .navigationTitle("Wishlist")
        // Hoisted from WantedCardsView with the title, and for the same reason: left on one
        // child it applied only to the Singles segment, so the bar still changed size when the
        // segment changed. The grep test can't see this one — it scans string literals.
        .navigationBarTitleDisplayMode(.inline)
        .task { overrideScope = initialScope }
        .safeAreaInset(edge: .top) {
            Picker("Wishlist", selection: scopeSelection) {
                ForEach(Scope.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 6)
            .background(.bar)
        }
    }
}

/// The sets you're chasing, closest to done first.
struct SetGoalsListView: View {
    let store: CatalogStore
    var goals: SetGoalsModel?
    var collection: CollectionModel?
    var wants: WantsModel?

    private var ownedIds: Set<String> { Set((collection?.entries ?? []).map(\.cardId)) }

    /// The per-set catalog reads, cached. The IO is what's expensive and what's stable; the
    /// progress arithmetic on top of it is neither, so only the IO is held.
    @State private var catalog = SetGoalCatalog()

    var body: some View {
        let rows = catalog.progress(setIds: goals?.setIds ?? [], ownedCardIds: ownedIds, store: store)
        List {
            ForEach(rows) { row in
                NavigationLink(value: SetID(raw: row.set.id)) {
                    SetGoalRow(progress: row)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("No sets on the go", systemImage: "square.grid.2x2")
                } description: {
                    Text("Open a set and tap “Collect this set”. The Tin then tracks what's left for you — no need to wishlist them one by one.")
                }
            }
        }
        .onChange(of: collection?.catalogGeneration) { catalog.clear() }
        .navigationDestination(for: SetID.self) { setID in
            if let set = try? store.set(id: setID.raw) {
                SetDetailView(model: SetDetailModel(store: store, set: set, filter: .missing),
                              entries: collection?.entries ?? [], store: store,
                              collection: collection, wants: wants, goals: goals)
            }
        }
    }
}

/// Per-set catalog reads for the goals list, held across body passes.
///
/// Same reference-type-in-`@State` pattern as `CardSearchIndex` and `WishlistCatalog`. This
/// screen ran one `cards(inSet:)` plus one price read **per chased set, per body pass** — forty
/// goals is roughly 8,000 rows of SQLite every time SwiftUI looks at the list.
///
/// Only the catalog side is cached. `SetGoals.progress` is recomputed live against the caller's
/// owned-card set, so acquiring a card moves the bar immediately without any invalidation — the
/// cheap half stays honest by construction.
fileprivate final class SetGoalCatalog {
    private struct Cached {
        let set: SetRecord
        let cards: [CardRecord]
        let prices: [String: Double]
    }
    private var bySet: [String: Cached] = [:]

    func progress(setIds: Set<String>, ownedCardIds: Set<String>,
                  store: CatalogStore) -> [SetGoalProgress] {
        let rows = setIds.compactMap { setId -> SetGoalProgress? in
            guard let cached = cached(setId, store: store) else { return nil }
            return SetGoals.progress(set: cached.set, cards: cached.cards,
                                     ownedCardIds: ownedCardIds, prices: cached.prices)
        }
        return SetGoals.sorted(rows)
    }

    private func cached(_ setId: String, store: CatalogStore) -> Cached? {
        if let hit = bySet[setId] { return hit }
        guard let set = try? store.set(id: setId) else { return nil }
        let cards = (try? store.cards(inSet: setId)) ?? []
        let prices = (try? store.previewPrices(cardIds: cards.map(\.id))) ?? [:]
        let entry = Cached(set: set, cards: cards, prices: prices)
        bySet[setId] = entry
        return entry
    }

    func clear() { bySet.removeAll() }
}

/// One chased set: cover art, how far in you are, and what the rest costs.
private struct SetGoalRow: View {
    let progress: SetGoalProgress
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(progress.set.name).font(.headline).rowName(lines: 1)
                ProgressView(value: Double(progress.owned), total: Double(max(progress.total, 1)))
                Group {
                    if typeSize.isAccessibilitySize { factLines } else { facts }
                }
                .font(.caption).foregroundStyle(.secondary)
                // The gap price only covers cards the catalog prices; saying so stops the number
                // reading as the whole cost.
                if !progress.isComplete, progress.pricedMissing < progress.remaining {
                    Text("\(progress.pricedMissing) of \(progress.remaining) priced")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.isComplete
            ? "\(progress.set.name), complete"
            : "\(progress.set.name), \(progress.owned) of \(progress.total), \(progress.remaining) left")
    }

    private var facts: some View {
        HStack(spacing: 6) {
            Text("\(progress.owned)/\(progress.total)")
                .monospacedDigit()
            if progress.isComplete {
                Text("· complete").foregroundStyle(Color.statusPositive)
            } else {
                Text("· ^[\(progress.remaining) card](inflect: true) left")
                if progress.gapValue > 0 {
                    Text("· \(MoneyContext.current.usdText(progress.gapValue, fraction: 0))")
                        .monospacedDigit()
                }
            }
        }
    }

    /// The same, one under the other, for text too large to fit them on a line.
    private var factLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(progress.owned)/\(progress.total)")
                .monospacedDigit().wholeAmount()
            if progress.isComplete {
                Text("Complete").foregroundStyle(Color.statusPositive)
            } else {
                Text("^[\(progress.remaining) card](inflect: true) left")
                if progress.gapValue > 0 {
                    Text(MoneyContext.current.usdText(progress.gapValue, fraction: 0))
                        .monospacedDigit().wholeAmount()
                }
            }
        }
    }
}
