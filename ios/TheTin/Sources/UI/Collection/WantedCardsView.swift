import SwiftUI
import UniformTypeIdentifiers

/// List of the user's wanted cards, resolved from the offline catalog by id. Reached only via
/// `WantedRoute`. Sort/search/group + per-card priority/target/notes signals.
///
/// A list, not a grid: a grid cannot carry swipe actions, and clearing a card off the wishlist is
/// the thing people do here most. The rows follow the tin's: swipe left to Remove (reveal then
/// tap — never a full swipe, because a wishlist entry carries a priority, target price and notes
/// that a stray swipe would lose), swipe right to Edit.
struct WantedCardsView: View {
    let store: CatalogStore
    let wants: WantsModel
    var collection: CollectionModel? = nil
    /// Sets being collected — a single that's also covered by one gets a badge so it doesn't read
    /// as a duplicate of the set goal.
    var goals: SetGoalsModel? = nil

    @State private var sort: WishlistSort = .priority
    @State private var search = ""
    @State private var groupBySet = false
    /// Asks unless the user picks otherwise: see `WishlistAutoRemove`.
    @State private var whenAdded = WishlistAutoRemove.choice
    @State private var priorityFilter: WantPriority? = nil   // nil = All priorities
    @State private var editing: CardRecord?
    @State private var printRequest: PrintSheetRequest?
    @State private var exportDoc: CSVDocument?
    @State private var exportName = "the-tin-wishlist"
    /// Rebuilt when the wishlist changes rather than per body pass — see `TradeListView`.
    @State private var shareLink: (url: URL, included: Int)?
    @State private var sharing: SharePayload?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Bundles every store-backed read the screen needs. `fileprivate` so `WishlistCatalog`
    /// (below) can hold one; the view still refers to it unqualified.
    fileprivate struct Resolved {
        var allCards: [CardRecord] = []
        var priceRecords: [String: PriceRecord] = [:]
        var rawUsd: [String: Double] = [:]
        var setsById: [String: SetRecord] = [:]
    }

    /// The catalog reads, cached between body passes. This used to be a computed property called
    /// on the first line of `body` — so a `.searchable` screen re-ran `store.cards`,
    /// `store.prices` AND `store.sets()` (every set in the catalog) on every keystroke, over a
    /// wishlist that can hold hundreds of cards.
    @State private var catalog = WishlistCatalog()

    /// Effective priority of a wanted card — a bare-hearted card (no entry) is Normal.
    private func priority(_ id: String) -> WantPriority { wants.entries[id]?.priority ?? .normal }

    /// Search filter → priority filter → chosen sort.
    private func displayed(_ r: Resolved, owned: [String: Int]) -> [CardRecord] {
        var base = search.isEmpty ? r.allCards
            : r.allCards.filter { $0.name.localizedCaseInsensitiveContains(search)
                || TranslatedNameIndex.bundled.card($0.id, has: search) }
        if let pf = priorityFilter { base = base.filter { priority($0.id) == pf } }
        return WishlistGrid.sorted(cards: base, entries: wants.entries, prices: r.rawUsd,
                                   eurPrices: r.priceRecords.compactMapValues(\.rawEur),
                                   setDates: r.setsById.mapValues { $0.releaseDate ?? "" },
                                   owned: Set(owned.keys), by: sort)
    }

    /// Copies in the tin of each card on this list: any printing, condition or language, since a
    /// wish names a card and none of those.
    private var ownedCounts: [String: Int] {
        var out: [String: Int] = [:]
        for e in collection?.entries ?? [] where wants.isWanted(e.cardId) { out[e.cardId, default: 0] += e.qty }
        return out
    }

    /// What the wishlist would cost at market, in the display currency (raw_eur in euros).
    private func total(_ r: Resolved) -> Money {
        let ctx = MoneyContext.current
        return r.allCards.compactMap { ctx.market(r.priceRecords[$0.id]) }.sum()
    }
    private func atTargetCount(_ r: Resolved) -> Int {
        r.allCards.filter { WishlistGrid.isOnSale($0, entry: wants.entry($0.id), price: r.rawUsd[$0.id],
                                                  eur: r.priceRecords[$0.id]?.rawEur) }.count
    }

    var body: some View {
        let r = catalog.resolve(wanted: wants.wanted, store: store)
        let owned = ownedCounts
        let displayedCards = displayed(r, owned: owned)
        Group {
            if r.allCards.isEmpty {
                ContentUnavailableView {
                    Label { Text("Your wishlist is empty") }
                    icon: { Image(systemName: "heart").foregroundStyle(.pink) } // contrast-ok: glyph, not text
                } description: {
                    // "Hunting" now names a specific opt-in state on its own segment, so this
                    // no longer says it loosely.
                    Text("Tap the heart on any card to add it here.")
                }
            } else {
                List { content(r, displayedCards, owned: owned) }
                    .listStyle(.plain)
            }
        }
        .cardZoomSpace()
        .searchable(text: $search, prompt: "Search wishlist")
        .toolbar {
            sortMenu
            shareMenu(r: r, disabled: r.allCards.isEmpty)
        }
        .fileExporter(isPresented: Binding(get: { exportDoc != nil },
                                           set: { if !$0 { exportDoc = nil } }),
                      document: exportDoc, contentType: .commaSeparatedText,
                      defaultFilename: CollectionCSV.filename(exportName)) { _ in
            exportDoc = nil
        }
        .printSheetFlow($printRequest)
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        // A new catalog artifact can rename a set or reprice every card, and the cache keys off
        // the wishlist alone — so the swap has to invalidate it explicitly, exactly as
        // CollectionView does for `CardSearchIndex`.
        .onChange(of: collection?.catalogGeneration) { catalog.clear() }
        .task(id: wants.entries) { rebuildShareLink(r) }
        .sheet(item: $editing) { card in
            WishlistEditSheet(card: card, price: r.priceRecords[card.id], wants: wants)
        }
    }

    @ViewBuilder private func content(_ r: Resolved, _ cards: [CardRecord], owned: [String: Int]) -> some View {
        // Its own section with no separator, like Movers' header: it is a summary, not a row.
        Section {
            header(r)
                .listRowSeparator(.hidden)
        }
        if groupBySet {
            let grouped = groupedBySet(cards, setsById: r.setsById)
            ForEach(grouped, id: \.setId) { section in
                Section {
                    rows(section.cards, prices: r.priceRecords, owned: owned)
                } header: { sectionHeader(section.name) }
            }
        } else if sort == .priority && priorityFilter == nil {
            // Default view: dividers between High / Normal / Low. `cards` is already
            // priority-sorted, so filtering per group preserves the in-group price order.
            ForEach(WantPriority.allCases) { p in
                let group = cards.filter { priority($0.id) == p }
                if !group.isEmpty {
                    Section {
                        rows(group, prices: r.priceRecords, owned: owned)
                    } header: { sectionHeader("\(p.label) priority") }
                }
            }
        } else if sort == .owned {
            let have = cards.filter { owned[$0.id] != nil }
            let missing = cards.filter { owned[$0.id] == nil }
            if !have.isEmpty {
                Section {
                    rows(have, prices: r.priceRecords, owned: owned)
                } header: { sectionHeader("In your tin") }
            }
            if !missing.isEmpty {
                Section {
                    rows(missing, prices: r.priceRecords, owned: owned)
                } header: { sectionHeader("Not in your tin yet") }
            }
        } else {
            Section { rows(cards, prices: r.priceRecords, owned: owned) }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text).font(.headline).textCase(nil)
    }

    private func header(_ r: Resolved) -> some View {
        let total = total(r)
        let atTarget = atTargetCount(r)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("\(r.allCards.count) cards")
                Text("·").foregroundStyle(.secondary)
                MoneyText(money: total, noData: nil)
                    .animatedNumber(total.single?.value ?? 0)
                if atTarget > 0 {
                    Text("· \(atTarget) at target")
                        .foregroundStyle(Color.statusPositive).font(.caption).bold()
                }
            }
            .font(.subheadline)
            // The share button is an icon now, so the "first N cards" notice that used to be the
            // menu item's own text has nowhere else to live. Without it a 71-card wishlist shares
            // 67 and says nothing — which is how it was found on device, by counting the web page.
            if let shareLink, shareLink.included < r.allCards.count {
                Text("A snapshot link fits the \(shareLink.included) most valuable of these. A live link carries them all.")
                    .font(.caption).foregroundStyle(Color.statusCaution)
            }
            if let asOf = try? store.priceAsOf() { AsOfLabel(date: asOf) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func rows(_ cards: [CardRecord], prices: [String: PriceRecord],
                                   owned: [String: Int]) -> some View {
        ForEach(cards) { card in
            CardLink(card.id) {
                WishlistRow(card: card, price: prices[card.id], entry: wants.entry(card.id),
                            inCollectedSet: goals?.isCollecting(card.setId) ?? false,
                            owned: owned[card.id] ?? 0)
            }
            // Pin the separator to the row's leading edge. By default it follows the thumbnail, so
            // it starts at a different x depending on whether the card art has loaded yet.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            // Reveal-then-tap IS the confirmation, and no full swipe, so it can't fire by
            // accident — the same rule the tin's rows follow. Removal animates the row out
            // (Reduce Motion: it just goes); the haptic comes from `WantsModel.onToggled`, so it
            // is the same thud-and-tick as every other heart in the app.
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) { remove(card) } label: {
                    Label("Remove", systemImage: "heart.slash")
                }
            }
            .swipeActions(edge: .leading) {
                Button { editing = card } label: {
                    Label("Edit", systemImage: "slider.horizontal.3")
                }
                .tint(.accentColor)
            }
            .contextMenu {
                Button { editing = card } label: {
                    Label("Edit wishlist details", systemImage: "slider.horizontal.3")
                }
                Button(role: .destructive) { remove(card) } label: {
                    Label("Remove from Wishlist", systemImage: "heart.slash")
                }
            }
            .accessibilityAction(named: "Edit details") { editing = card }
            .accessibilityAction(named: "Remove from wishlist") { remove(card) }
        }
    }

    /// One door for every way of clearing a card, so the swipe, the long-press menu and VoiceOver
    /// animate identically — and all three offer the card back with its priority, target price and
    /// notes (the toast lives in `AppToasts`, like the tin's own Undo).
    private func remove(_ card: CardRecord) {
        withAnimation(reduceMotion ? nil : .snappy) {
            wants.removeOfferingUndo(card.id, named: card.name)
        }
    }

    private func groupedBySet(_ cards: [CardRecord], setsById: [String: SetRecord]) -> [(setId: String, name: String, cards: [CardRecord])] {
        var order: [String] = []
        var byId: [String: [CardRecord]] = [:]
        for c in cards {
            if byId[c.setId] == nil { order.append(c.setId) }
            byId[c.setId, default: []].append(c)
        }
        return order.map { ($0, setsById[$0]?.name ?? $0, byId[$0] ?? []) }
    }

    @ToolbarContentBuilder private var sortMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(WishlistSort.allCases) { Text($0.label).tag($0) }
                }
                Picker("Priority", selection: $priorityFilter) {
                    Text("All priorities").tag(WantPriority?.none)
                    ForEach(WantPriority.allCases) { Text($0.label).tag(WantPriority?.some($0)) }
                }
                Toggle("Group by set", isOn: $groupBySet)
                Section {
                    // "When", not "if": it acts as a card goes in, and never sweeps the cards
                    // already on both lists.
                    Picker("When I add a card to my tin", selection: Binding(
                        get: { whenAdded }, set: { whenAdded = $0; WishlistAutoRemove.choice = $0 })) {
                        ForEach(WishlistAutoRemove.Choice.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            // Never disabled: "Remove it" above can empty the wishlist, and has to stay reachable
            // to be changed back.
        }
    }

    /// Export (CSV data) and Print (PDF sheet) under one icon. The section titles say what each
    /// produces, so the difference is visible before tapping.
    ///
    /// ⚠️ **Not a `ShareLink`, and not inside the menu** — see `ShareSheet`. This one shipped
    /// broken in v1.0: from build 23 (when iPad shipped) until 2026-08-01, "Link to this list" was
    /// unusable on an iPad, while working fine on every iPhone.
    @ToolbarContentBuilder private func shareMenu(r: Resolved, disabled: Bool) -> some ToolbarContent {
        ToolbarItem {
            // A link a friend can open without the app — the thing you actually paste into
            // Discord before a meetup. Live (encrypted, kept current, revocable) or a snapshot;
            // see `ListShareMenu`.
            ListShareMenu(kind: .want, snapshot: shareLink, total: r.allCards.count,
                          liveItems: { shareItems(r) }, sharing: $sharing)
                .disabled(disabled)
        }
        ToolbarItem {
            Menu {
                Section("Export as CSV (spreadsheet)") {
                    Button("All cards") { exportCSV(r, priority: nil) }
                    ForEach(WantPriority.allCases) { p in
                        Button("\(p.label) priority only") { exportCSV(r, priority: p) }
                    }
                }
                Section("Print (PDF of card images)") {
                    Button("All cards") { printSheet(r, priority: nil) }
                    ForEach(WantPriority.allCases) { p in
                        Button("\(p.label) priority only") { printSheet(r, priority: p) }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("More")
            .disabled(disabled)
        }
    }

    /// The whole wishlist, or just one priority tier. Ignores the on-screen search — "Low priority
    /// only" means the low list, full stop — so Export/Print subsets match their menu labels.
    private func subset(_ r: Resolved, priority p: WantPriority?) -> [CardRecord] {
        p == nil ? r.allCards : r.allCards.filter { priority($0.id) == p }
    }

    /// Most valuable first, so a list too long for a URL keeps the cards worth talking about.
    /// The per-card mapping is `ShareItems.want`, shared with the live link.
    private func shareItems(_ r: Resolved) -> [ShareList.Item] {
        WishlistGrid.sorted(cards: r.allCards, entries: wants.entries, prices: r.rawUsd,
                            setDates: r.setsById.mapValues { $0.releaseDate ?? "" },
                            by: .expensive)
            .map { ShareItems.want($0, entry: wants.entry($0.id), setName: r.setsById[$0.setId]?.name) }
    }

    private func rebuildShareLink(_ r: Resolved) {
        shareLink = try? ShareList.link(kind: .want, items: shareItems(r))
    }

    private func exportCSV(_ r: Resolved, priority p: WantPriority?) {
        exportName = p.map { "the-tin-wishlist-\($0.label.lowercased())" } ?? "the-tin-wishlist"
        exportDoc = CSVDocument(data: CollectionCSV.exportWishlist(
            cards: subset(r, priority: p), sets: r.setsById, prices: r.priceRecords, entries: wants.entries,
            usdPerEur: Currencies.shared.rate?.usdPerEur))
    }

    private func printSheet(_ r: Resolved, priority p: WantPriority?) {
        printRequest = PrintSheet.wantRequest(cards: subset(r, priority: p), store: store)
    }
}

/// The wishlist's catalog reads, held across body passes.
///
/// A reference type held in `@State`, for the same reason `CardSearchIndex` is one: filling it
/// while `body` evaluates isn't a state mutation, so it needs no `.task` round trip and there's
/// no empty first frame to flash through. Two different lifetimes are cached separately — the
/// set table changes only when the catalog artifact does, while cards and prices change whenever
/// the wishlist does. Filtering, sorting and grouping deliberately stay live: they're arithmetic
/// over an array that's already in memory, and caching them would only add ways to go stale.
fileprivate final class WishlistCatalog {
    private var sets: [String: SetRecord]?
    private var wantedKey: Set<String>?
    private var resolved = WantedCardsView.Resolved()

    func resolve(wanted: Set<String>, store: CatalogStore) -> WantedCardsView.Resolved {
        if sets == nil {
            sets = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0) })
        }
        guard wantedKey != wanted else { return resolved }
        let allCards = (try? store.cards(ids: Array(wanted))) ?? []
        let priceRecords = (try? store.prices(cardIds: allCards.map(\.id))) ?? [:]
        // compactMapValues: a null raw_usd (EUR/graded only) is treated as unpriced, not $0.
        resolved = WantedCardsView.Resolved(allCards: allCards, priceRecords: priceRecords,
                                            rawUsd: priceRecords.compactMapValues(\.rawUsd),
                                            setsById: sets ?? [:])
        wantedKey = wanted
        return resolved
    }

    func clear() {
        sets = nil
        wantedKey = nil
        resolved = WantedCardsView.Resolved()
    }
}

/// One wishlist card row: art, name and price, with priority/notes/on-sale signals. Laid out like
/// the Movers and tin rows (44 pt art, name over detail, value trailing).
private struct WishlistRow: View {
    let card: CardRecord
    let price: PriceRecord?
    let entry: WantEntry?
    /// This card's set is one you're collecting, so it's already tracked in the gap. It stays on
    /// the wishlist (you chose it, and it may carry a target price) but says why it's in both.
    var inCollectedSet: Bool = false
    /// Copies of this card already in the tin.
    var owned: Int = 0

    private var onSale: Bool { WishlistGrid.isOnSale(card, entry: entry, price: price?.rawUsd, eur: price?.rawEur) }

    var body: some View {
        HStack(spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 44)
                .growsIntoCardPage()
            RowWithTrailing(minGap: 8) { words } trailing: { priceLabel }
        }
        .accessibilityElement(children: .combine)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(card.name).rowName(lines: 1)
                priorityDot
                noteGlyph
            }
            if owned > 0 {
                Text("\(Image(systemName: "checkmark.circle.fill")) In your tin\(owned > 1 ? " ×\(owned)" : "")")
                    .font(.caption2).foregroundStyle(Color.statusPositive)
                    .rowName(lines: 1)
            }
            if inCollectedSet {
                Text("In a set you collect")
                    .font(.caption2).foregroundStyle(.secondary)
                    .rowName(lines: 1)
            }
        }
    }

    @ViewBuilder private var priorityDot: some View {
        if let p = entry?.priority, p != .normal {
            // Grail gets the filled star, not a fourth colour of the same dot: it's a
            // different kind of statement about a card, and a dot can only carry so much.
            // ⚠️ `.caption2`, not `.system(size: 10)`. This dot and the note glyph below are the
            // ONLY carriers of "grail" and "has notes" on this row — a frozen point size pins them
            // at 10 pt while every word beside them roughly triples at AX5, which is precisely the
            // reader who needs them biggest. A text style scales the symbol for free.
            Image(systemName: p == .grail ? "star.fill" : "circle.fill")
                .font(.caption2)
                .foregroundStyle(dotTint(p))
                .accessibilityLabel("\(p.label) priority")
        }
    }

    private func dotTint(_ p: WantPriority) -> Color {
        switch p {
        case .grail: return .yellow
        case .high: return .red
        case .normal, .low: return .gray
        }
    }

    @ViewBuilder private var noteGlyph: some View {
        if let n = entry?.notes, !n.isEmpty {
            Image(systemName: "note.text")
                .font(.caption2).foregroundStyle(.secondary)
                .accessibilityLabel("Has notes")
        }
    }

    @ViewBuilder private var priceLabel: some View {
        if let market = MoneyContext.current.market(price) {
            HStack(spacing: 2) {
                if onSale { Image(systemName: "target").font(.caption2) }
                MoneyText(money: market)
            }
            .font(.subheadline).monospacedDigit()
            .foregroundStyle(onSale ? Color.statusPositive : Color.primary)
        }
    }
}
