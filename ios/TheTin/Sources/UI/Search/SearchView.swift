import SwiftUI
import Observation

/// Offline FTS5 search UI (spec §5.1): fully local → instant, no network needed.
@MainActor @Observable
final class SearchModel {
    private let store: CatalogStore
    private let names: () -> TranslatedNameIndex
    private(set) var results: [CardRecord] = []
    /// Sets with the typed words in their name, above the cards.
    private(set) var sets: [SetRecord] = []
    /// card id → "Glurak (German)", for results found by a translated name: the row's title is the
    /// catalog's English name, which on its own doesn't say why the card is there.
    private(set) var translatedNames: [String: String] = [:]
    /// Price to show for each result: the plain market price, else the Near-Mint (failing that,
    /// highest) condition price, as on Discover, Movers and the wishlist (`previewPrices`). Raw only,
    /// cards priced just by condition said "no data" here and a price everywhere else.
    private(set) var prices: [String: Double] = [:]
    /// Cardmarket's euro prices for the same cards, shown instead in euros.
    private(set) var eurPrices: [String: Double] = [:]
    /// Cards opened recently, in the order they were viewed, shown when there is no query.
    private(set) var recents: [CardRecord] = []
    /// Prices for `recents`, same rule as `prices`. `prices` only covers the current query, so
    /// without this every recents row said "no data" (TestFlight 57).
    private(set) var recentPrices: [String: Double] = [:]
    private(set) var recentEurPrices: [String: Double] = [:]
    /// setId → "Set name · 2016". Loaded once (a few hundred rows) so every result row can say
    /// which set it's from — without it a search for "Charizard" is sixty identical-looking rows.
    private var setCaptions: [String: String] = [:]
    /// "Did you mean": searches close to a `text` that found nothing, each of which finds something.
    private(set) var suggestions: [String] = []
    private let suggester: SearchSuggestions
    private var suggesting: Task<Void, Never>?
    private let suggestionPause: Duration

    var text: String = "" {
        didSet { run() }
    }

    init(store: CatalogStore, suggestionPause: Duration = .milliseconds(350),
         names: @escaping @Sendable () -> TranslatedNameIndex = { .bundled }) {
        self.store = store
        self.names = names
        self.suggestionPause = suggestionPause
        suggester = SearchSuggestions(store: store, names: names)
        // Read the names file now and off the main thread, so the first keystroke doesn't wait.
        Task.detached(priority: .utility) { _ = names() }
        let sets: [SetRecord] = (try? store.sets()) ?? []
        for set in sets {
            let date: String = set.releaseDate ?? ""
            let year: String = date.count >= 4 ? String(date.prefix(4)) : ""
            setCaptions[set.id] = year.isEmpty ? set.name : set.name + " · " + year
        }
    }

    /// "Base Set · 1999 · #4" — set first: it's what tells two same-named cards apart.
    func caption(for card: CardRecord) -> String {
        let number = "#\(card.number)"
        guard let set = setCaptions[card.setId] else { return number }
        return "\(set) · \(number)"
    }

    private func run() {
        suggesting?.cancel()
        suggestions = []
        let query = SearchQuery.parse(text)
        guard !query.isEmpty else {
            results = []
            sets = []
            translatedNames = [:]
            prices = [:]
            eurPrices = [:]
            return
        }
        let found = try? store.search(query, names: names())
        results = found?.cards ?? []
        sets = (try? store.sets(named: query)) ?? []
        translatedNames = found?.translated ?? [:]
        prices = (try? store.previewPrices(cardIds: results.map(\.id))) ?? [:]
        eurPrices = (try? store.previewEur(cardIds: results.map(\.id))) ?? [:]
        if results.isEmpty, sets.isEmpty { suggest() }
    }

    /// Once typing stops on an empty result. Off the main thread, in `SearchSuggestions`.
    private func suggest() {
        let text = text, suggester = suggester, pause = suggestionPause
        suggesting = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let close = await suggester.close(to: text)
            guard !Task.isCancelled, let self, self.text == text else { return }
            self.suggestions = close
        }
    }

    /// Resolve recently viewed ids into catalog rows, with their prices. `cards(ids:)` answers a
    /// SET — it neither preserves the id order nor returns a row for an id the catalog has since
    /// dropped — so the list is rebuilt from the id order and anything missing simply falls out.
    func loadRecents(ids: [String] = AppConfig.recentCardIds) {
        guard !ids.isEmpty else { recents = []; recentPrices = [:]; return }
        let byId = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        recents = ids.compactMap { byId[$0] }
        recentPrices = (try? store.previewPrices(cardIds: recents.map(\.id))) ?? [:]
        recentEurPrices = (try? store.previewEur(cardIds: recents.map(\.id))) ?? [:]
    }
}

struct SearchView: View {
    @Bindable var model: SearchModel
    let store: CatalogStore
    var history: PriceHistoryProviding? = nil
    var collection: CollectionModel? = nil
    var wants: WantsModel? = nil
    var goals: SetGoalsModel? = nil

    /// Recents earn the screen only when there is no query to answer.
    private var showsRecents: Bool { model.text.isEmpty && !model.recents.isEmpty }

    var body: some View {
        // Hoisted out of the row: built per row it would be an O(entries) map and Set build for
        // every visible cell, on a screen that re-renders per keystroke.
        let owned = Set((collection?.entries ?? []).map(\.cardId))
        List {
            if showsRecents {
                Section("Recently viewed") {
                    ForEach(model.recents) { card in
                        row(card, owned: owned, price: model.recentPrices[card.id], eur: model.recentEurPrices[card.id])
                    }
                }
            }
            if !model.sets.isEmpty {
                Section("Sets") { ForEach(model.sets) { setRow($0) } }
            }
            if !model.results.isEmpty {
                Section {
                    ForEach(model.results) { card in
                        row(card, owned: owned, price: model.prices[card.id], eur: model.eurPrices[card.id],
                            translated: model.translatedNames[card.id])
                    }
                } header: {
                    if !model.sets.isEmpty { Text("Cards") }
                }
            }
        }
        .overlay {
            // Not while recents are showing — the whole point is that the landing has something
            // on it, and an overlay would cover what it just gained.
            if !model.suggestions.isEmpty {
                didYouMean
            } else if model.results.isEmpty, model.sets.isEmpty, !showsRecents {
                ContentUnavailableView(
                    model.text.isEmpty ? "Search the catalog" : "No matches",
                    systemImage: "magnifyingglass",
                    description: Text(#"Try a name, a set, a move like slash, hp:120, 58/112, or a "quoted card text" phrase — works fully offline. German, Italian, French, Spanish and Portuguese card names work too."#))
            }
        }
        .searchable(text: $model.text, prompt: "Name, set, move, 58/112")
        // Resolved once per appearance: `AppConfig.recentCardIds` is a plain UserDefaults array.
        .task { model.loadRecents() }
        .cardZoomSpace()
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: SetID.self) { setID in
            if let set = try? store.set(id: setID.raw) {
                SetDetailView(model: SetDetailModel(store: store, set: set),
                              entries: collection?.entries ?? [], store: store, collection: collection,
                              wants: wants, goals: goals)
            }
        }
        .navigationDestination(for: CardID.self) { cardID in
            if let card = try? store.card(id: cardID.raw) {
                CardDetailView(model: CardDetailModel(store: store, card: card, history: history ?? CatalogPriceHistory(store: store)),
                               store: store, collection: collection, wants: wants)
                    .cardPageZoom(cardID.zoom)
            }
        }
    }

    /// A typo is one tap from what was meant, with the rest of the search kept as typed.
    private var didYouMean: some View {
        ContentUnavailableView {
            Label("No matches", systemImage: "magnifyingglass")
        } description: {
            Text("Did you mean")
        } actions: {
            ForEach(model.suggestions, id: \.self) { text in
                Button(text) { model.text = text }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Did you mean \(text)?")
                    .accessibilityHint("Searches for it")
            }
        }
    }

    private func setRow(_ set: SetRecord) -> some View {
        NavigationLink(value: SetID(raw: set.id)) {
            HStack(spacing: 12) {
                CardImageView(card: set.repCardId.flatMap { try? store.card(id: $0) }, quality: "low").frame(width: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(set.name).rowName(lines: 2)
                    Text([set.releaseDate.map { String($0.prefix(4)) }, "\(set.total) cards"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// One result. Shared by the results list and the recents section so the two can never drift
    /// into looking like different kinds of thing — they are the same card, found two ways.
    ///
    /// `price` is passed in rather than read from `model.prices`: that dictionary only covers the
    /// current query's results, and a recents row would silently show no price at all.
    private func row(_ card: CardRecord, owned: Set<String>, price: Double?, eur: Double?,
                     translated: String? = nil) -> some View {
        CardLink(card.id) {
            HStack(spacing: 12) {
                CardImageView(card: card, quality: "low").frame(width: 44)
                    .growsIntoCardPage()
                    // Search was the ONE card surface in the app without these — the set grids,
                    // Discover tiles, Movers rows, the scan tray and the wishlist all badge
                    // ownership, and the screen built for "do I already own this?" made you tap
                    // through to find out. Same 44pt thumbnail and 0.85 scale as `MarketMoverRow`,
                    // the precedent for this row size.
                    .overlay(alignment: .topTrailing) {
                        let wanted = wants?.isWanted(card.id) ?? false
                        if owned.contains(card.id) || wanted {
                            CardBadges(owned: owned.contains(card.id), wanted: wanted)
                                .scaleEffect(0.85)
                        }
                    }
                RowWithTrailing {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.name).rowName(lines: 1)
                        if let translated {
                            Text(translated).font(.caption).rowName(lines: 1)
                        }
                        Text(model.caption(for: card))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let hp = card.hp {
                            Text("HP \(hp)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } trailing: {
                    PriceLabel(money: MoneyContext.current.market(usd: price, eur: eur))
                }
            }
        }
    }
}
