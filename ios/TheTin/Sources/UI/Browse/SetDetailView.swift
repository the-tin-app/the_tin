import SwiftUI
import Observation

@MainActor @Observable
final class SetDetailModel {
    let set: SetRecord
    private(set) var cards: [CardRecord] = []
    private(set) var prices: [String: PriceRecord] = [:]
    private(set) var rawTotal: Double = 0
    private(set) var asOf: String?
    private(set) var sealed: [SealedProduct] = []
    var sort: CardSort = .number
    var filter: CardFilter

    /// `filter` is injectable so arriving from a set goal lands straight on what's left, rather
    /// than on everything with the gap two taps away.
    init(store: CatalogStore, set: SetRecord, filter: CardFilter = .all) {
        self.set = set
        self.filter = filter
        // Local SQLite reads are instant and cannot meaningfully fail after install;
        // an empty screen with the set header is the degraded state.
        cards = (try? store.cards(inSet: set.id)) ?? []
        prices = (try? store.prices(cardIds: cards.map(\.id))) ?? [:]
        rawTotal = (try? store.setRawTotal(setId: set.id)) ?? 0
        asOf = prices.values.map(\.asOf).max()
        sealed = (try? store.sealedProducts(setId: set.id)) ?? []
    }

    func completion(entries: [CollectionEntry]) -> (owned: Int, total: Int) {
        GroupStats.setCompletion(entries: entries, setCards: cards, setTotal: set.total)
    }

    func displayed(owned: Set<String>, wanted: Set<String>) -> [CardRecord] {
        // compactMapValues (not mapValues { ?? 0 }): a price row with null raw_usd
        // (EUR/graded only) must be treated as no-price so it sorts to the END, not as $0.
        CardGridSort.apply(cards: cards, prices: prices.compactMapValues(\.rawUsd), owned: owned, wanted: wanted,
                            setDates: [set.id: set.releaseDate ?? ""], sort: sort, filter: filter)
    }
}

struct SetDetailView: View {
    let model: SetDetailModel
    var entries: [CollectionEntry] = []
    let store: CatalogStore
    var history: PriceHistoryProviding? = nil
    var collection: CollectionModel? = nil
    var wants: WantsModel? = nil
    /// Lets this screen start/stop collecting the set. nil in contexts with no goals model.
    var goals: SetGoalsModel? = nil

    // `.top` — shared by the card grid and the sealed-products grid below it, whose names wrap to
    // one or two lines. See the note in `SetsListView`.
    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12, alignment: .top)]
    private static let sortOptions: [CardSort] = [.number, .alphabetical, .cheapest, .expensive]

    @State private var confirmingWishlistAdd = false
    @Environment(\.hidesPrices) private var hidesPrices
    @State private var confirmingWishlistRemove = false

    private var owned: Set<String> { Set(entries.map(\.cardId)) }
    private var wanted: Set<String> { wants?.wanted ?? [] }

    /// This set's cards that are on the wishlist — what a bulk add put there, and what the
    /// undo button takes back off.
    private func wishlistedInSet(wanted: Set<String>) -> [String] {
        model.cards.map(\.id).filter { wanted.contains($0) }
    }

    /// Every card in this set you neither own nor already want — what "add what I'm missing"
    /// actually means. Deliberately the whole set, not the current page: the sort and the grid
    /// are for looking, the button is for the goal.
    private func missingUnwanted(owned: Set<String>, wanted: Set<String>) -> [String] {
        model.cards.filter { !owned.contains($0.id) && !wanted.contains($0.id) }.map(\.id)
    }

    var body: some View {
        let owned = owned
        let wanted = wanted
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                let completion = model.completion(entries: entries)
                Text("\(completion.owned)/\(completion.total) collected")
                    .font(.subheadline).foregroundStyle(.secondary)
                ProgressView(value: Double(completion.owned), total: Double(max(completion.total, 1)))
                if !hidesPrices {
                    HStack {
                        Text("Set raw value: \(MoneyContext.current.usdText(model.rawTotal))")
                        if let asOf = model.asOf { AsOfLabel(date: asOf) }
                    }
                    .font(.footnote)
                }

                if let goals {
                    Button {
                        goals.toggle(model.set.id)
                    } label: {
                        Label(goals.isCollecting(model.set.id)
                              ? "Collecting this set" : "Collect this set",
                              systemImage: goals.isCollecting(model.set.id)
                              ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    // `.bordered` renders the LABEL in the tint over a ~15% fill, so a bare
                    // `.green` here is green text on near-white (~2.2:1), not white-on-green.
                    .tint(goals.isCollecting(model.set.id) ? Color.statusPositive : .accentColor)
                    .padding(.top, 2)
                }

                NavigationLink {
                    CardFlipView(title: model.set.name, cards: model.displayed(owned: owned, wanted: wanted),
                                 store: store, collection: collection, wants: wants)
                } label: {
                    Label("Flip through cards", systemImage: "rectangle.stack")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                // The completion bar's call to action. Only while you're looking at the gap —
                // offering "add everything missing" from the All view would be a trap.
                if model.filter == .missing, wants != nil {
                    let addable = missingUnwanted(owned: owned, wanted: wanted)
                    let wishlisted = wishlistedInSet(wanted: wanted)
                    HStack(spacing: 8) {
                        if !addable.isEmpty {
                            Button { confirmingWishlistAdd = true } label: {
                                Label("Add ^[\(addable.count) card](inflect: true) to wishlist",
                                      systemImage: "heart")
                            }
                            .buttonStyle(.bordered)
                        }
                        // The way back from a bulk add. Without it, undoing "add 120 cards" is
                        // 120 taps — which is exactly what a mis-tap here cost (2026-07-25).
                        if !wishlisted.isEmpty {
                            Button(role: .destructive) { confirmingWishlistRemove = true } label: {
                                Label("Remove ^[\(wishlisted.count) card](inflect: true)",
                                      systemImage: "heart.slash")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(model.displayed(owned: owned, wanted: wanted)) { card in
                        NavigationLink(value: CardID(raw: card.id)) {
                            VStack(spacing: 4) {
                                CardImageView(card: card, quality: "low")
                                    .overlay(alignment: .topTrailing) {
                                        CardBadges(owned: owned.contains(card.id), wanted: wanted.contains(card.id))
                                    }
                                Text(card.name).font(.caption).lineLimit(1)
                                PriceLabel(money: MoneyContext.current.market(model.prices[card.id]))
                            }
                        }
                        .buttonStyle(.plain)
                        .cardQuickActions(card: card, wants: wants, collection: collection, store: store)
                    }
                }

                if !model.sealed.isEmpty {
                    Divider().padding(.vertical, 6)
                    Text("Sealed products").font(.headline)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(model.sealed) { SealedCard(product: $0, collection: collection) }
                    }
                }
            }
            .padding()
        }
        .navigationTitle(model.set.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: Bindable(model).sort) {
                        ForEach(Self.sortOptions) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Filter", selection: Bindable(model).filter) {
                        ForEach(CardFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .navigationDestination(for: CardID.self) { cardID in
            if let card = try? store.card(id: cardID.raw) {
                CardDetailView(model: CardDetailModel(store: store, card: card, history: history ?? CatalogPriceHistory(store: store)),
                               store: store, collection: collection, wants: wants)
            }
        }
        // Plain `String` interpolation, so the inflection markup used on the button itself
        // would render literally here — dialog titles take a String, not a LocalizedStringKey.
        .confirmationDialog(wishlistAddTitle(count: missingUnwanted(owned: owned, wanted: wanted).count),
                            isPresented: $confirmingWishlistAdd, titleVisibility: .visible) {
            let addable = missingUnwanted(owned: owned, wanted: wanted)
            Button("Add to wishlist") { wants?.addMany(addable) }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Says plainly that this is the singles list, not a set goal — the confusion that
            // put 120 unwanted cards on a wishlist (2026-07-25).
            Text("Adds \(model.set.name)'s missing cards to your wishlist as individual singles. To track the set as a goal instead, use “Collect this set”.")
        }
        .confirmationDialog(wishlistRemoveTitle(count: wishlistedInSet(wanted: wanted).count),
                            isPresented: $confirmingWishlistRemove, titleVisibility: .visible) {
            let wishlisted = wishlistedInSet(wanted: wanted)
            Button("Remove from wishlist", role: .destructive) { wants?.removeMany(wishlisted) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Takes \(model.set.name)'s cards off your wishlist. Nothing in your tin is touched.")
        }
    }

    private func wishlistRemoveTitle(count: Int) -> String {
        "Remove \(count) \(count == 1 ? "card" : "cards") from your wishlist?"
    }

    private func wishlistAddTitle(count: Int) -> String {
        "Add \(count) \(count == 1 ? "card" : "cards") to your wishlist?"
    }
}
