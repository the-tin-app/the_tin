import SwiftUI
import Observation
import TipKit

@MainActor @Observable
final class CollectionModel {
    private let repository: CollectionRepository
    private let store: CatalogStore
    /// Portfolio-history model, app-lifetime so its series cache survives screen pushes.
    let portfolio: PortfolioModel
    /// Where a filed scan's centring picture is read from and written to. Injected so tests commit
    /// drafts without touching Application Support.
    var photoStore: PhotoStore = .live()
    var stagingPlatesDir: URL = ScanStagingPaths.default().platesDir
    private(set) var groups: [CardGroup] = []
    /// Where cards physically live — binders, the display case, storage (COPIES.md §1).
    private(set) var places: [Place] = []
    /// The cards you own. **Sold copies are filtered out of this**, which is what gives roughly
    /// forty consumers — GroupStats, Movers, PortfolioHistory, ScanKnowledge, set completion, the
    /// widget, every grid badge — the right answer without knowing the feature exists.
    private(set) var entries: [CollectionEntry] = [] {
        // Launch-tab signal: MainTabView reads this synchronously at init (the entries stream
        // hasn't delivered yet there) to open on The Tin once a collection exists.
        didSet { UserDefaults.standard.set(!entries.isEmpty, forKey: "hasCards") }
    }
    /// Every row the repository holds, owned and sold alike. Only for the places that genuinely
    /// mean "everything on file": whole-collection rewrites (undo) and CSV export. Using
    /// `entries` for either of those would silently drop every sold row from the file.
    private(set) var allEntries: [CollectionEntry] = []
    /// Copies that have left, most recently gone first.
    private(set) var soldEntries: [CollectionEntry] = []
    /// The sealed products you own, sold boxes filtered out — same owned/sold split as `entries`,
    /// made in the one place so no consumer has to remember it.
    private(set) var sealed: [SealedEntry] = []
    /// Every sealed row on file, owned and sold alike. Only for whole-collection rewrites (undo,
    /// backup) and CSV export, where dropping the sold rows would look like a successful save.
    private(set) var allSealed: [SealedEntry] = []
    /// tcgplayer_id → catalog product, for the sealed you own. Loaded only when there IS sealed:
    /// `allSealedProducts()` is a full table scan over ~2,500 rows, and a tin with no boxes must
    /// not pay for it on every entries-stream emission.
    private(set) var sealedProducts: [Int: SealedProduct] = [:]
    /// What the sealed you own is worth, in the same best-effort terms as `tinValue`.
    private(set) var sealedValue: (total: Money, priced: Int, boxes: Int) = (.zero, 0, 0)
    private(set) var prices: [String: PriceRecord] = [:]
    private(set) var variantsByCard: [String: [VariantPrice]] = [:]
    private(set) var conditionsByCard: [String: [ConditionPrice]] = [:]
    private(set) var matrixByCard: [String: [MatrixPrice]] = [:]
    private(set) var gradedByPrintingByCard: [String: [GradedPrintingPrice]] = [:]
    private(set) var deltasByCard: [String: [DeltaRecord]] = [:]
    /// Derived value read-outs, recomputed once per entries/prices change instead of per access.
    /// Every one of these used to be a computed property, and every one was read from inside
    /// `body`: `CollectionView.groupRow` called `groupValue` for each divider on each body pass
    /// (an O(n) filter plus a full `GroupStats.totalValue` every time — 40 dividers over 5,000
    /// entries is 200k filter steps to draw one list), and `tradeLink` called `tradeEntries`,
    /// which SORTS the trade subset, purely to render its count. They change exactly when the
    /// entries stream fires or the catalog is swapped, which is where they're now computed.
    ///
    /// In the display currency (`MoneyContext`), copies in every language included; recomputed
    /// when the currency or the saved rate changes (`observeCurrency`).
    private(set) var valuesByGroup: [String: (total: Money, pricedCards: Int, totalCards: Int)] = [:]
    private(set) var tinValue: (total: Money, pricedCards: Int, totalCards: Int) = (.zero, 0, 0)
    /// The tin total in dollars, English copies only — the figure the portfolio series and the
    /// widget are built on, which have no other-language or euro history to draw.
    private(set) var tinValueUsd: Double = 0
    /// The context the cached values were computed in.
    private(set) var moneyContext: MoneyContext = .dollars
    /// Copies you've marked as available to trade, most valuable first — your spares are the
    /// currency of this hobby, and the app had no notion of them.
    private(set) var tradeEntries: [CollectionEntry] = []
    /// What the last week did to the tin, for News first on the Tin tab. Always the week, whatever
    /// window Movers is on. Cached with the totals for the reason they are: the tin's body reads it.
    private(set) var weekMoves = Movers.Summary()
    /// What the trade list is worth, in the same best-effort terms as the tin total.
    private(set) var tradeValue: (total: Money, pricedCards: Int, totalCards: Int) = (.zero, 0, 0)
    /// Whether the entries stream has delivered at least once. `entries` starts empty and is
    /// filled asynchronously, so `entries.isEmpty` on its own cannot tell "you own nothing" from
    /// "we haven't read the file yet".
    private(set) var hasLoadedEntries = false
    /// Whether the LAST launch ended holding cards. Captured at init, not read on demand: a plain
    /// `UserDefaults` read inside a computed property is invisible to SwiftUI's observation (the
    /// same trap that made the Watching dot survive visiting its screen), and the value can't
    /// change before the first emission anyway.
    private let hadCardsLastLaunch = UserDefaults.standard.bool(forKey: "hasCards")

    /// True only between launch and the entries stream's first emission, and only for a tin that
    /// had cards last time. `CollectionView`'s empty branch states "Your tin is empty" out loud,
    /// which is a lie told to exactly the people who own the most — a first run has
    /// `hadCardsLastLaunch == false` and falls straight through to the real empty state.
    var isAwaitingFirstLoad: Bool { !hasLoadedEntries && hadCardsLastLaunch }

    private var streamTasks: [Task<Void, Never>] = []
    /// Mirrors the header's numbers to the home-screen widget. nil until AppModel injects one
    /// (and in unit tests that don't care) — publishing is then a no-op.
    var widgetWriter: WidgetSnapshotWriter?
    /// In-flight off-main widget-snapshot compute; cancelled/superseded on the next entries-stream
    /// emission. The task itself is the detached compute (see `publishWidgetSnapshot`), so
    /// `cancel()` genuinely stops it — checked before the expensive series compute, and again
    /// inside the MainActor hop immediately before `schedule(...)` (not before the hop: a check
    /// before the `await MainActor.run` suspension point can pass, then lose a race to a
    /// superseding task before it resumes, and schedule a stale write anyway).
    private var widgetSnapshotTask: Task<Void, Never>?

    init(repository: CollectionRepository, store: CatalogStore) {
        self.repository = repository
        self.store = store
        self.portfolio = PortfolioModel(store: store)
        moneyContext = MoneyContext.current
        observeCurrency()
    }

    /// Re-total when the display currency or the saved rate changes — a Settings switch, or a rate
    /// arriving after the screen first drew without one.
    private func observeCurrency() {
        withObservationTracking { _ = Currencies.shared.context } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.moneyContext = MoneyContext.current
                self.recomputeValues()
                self.reloadSealedValue()
                self.observeCurrency()
            }
        }
    }

    // MARK: Colors (TinColors)

    /// As saved, where a color nobody picked is missing. `groups` and `places` always have one.
    private var savedGroups: [CardGroup] = []
    private var savedPlaces: [Place] = []

    private func receive(_ now: [CardGroup]) {
        savedGroups = now
        groups = TinColors.filled(now)
        recomputeSmartMembers()
    }

    private func receive(_ now: [Place]) {
        savedPlaces = now
        places = TinColors.filled(now).sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Before a divider or deck box changes or goes: the others keep the colors they have.
    private func keepGroupColors(_ change: (inout [CardGroup]) -> Void) async {
        var next = savedGroups
        change(&next)
        for g in TinColors.keeping(groups, in: next) { try? await repository.updateGroup(g) }
    }

    private func keepPlaceColors(_ change: (inout [Place]) -> Void) async {
        var next = savedPlaces
        change(&next)
        for p in TinColors.keeping(places, in: next) { try? await repository.savePlace(p) }
    }

    /// A binder or case about to be made, with a color none of the others has. One that arrives with
    /// a color of its own, from a shared link, keeps it unless it's taken.
    func tinted(_ new: Place) -> Place {
        var p = new
        if places.contains(where: { $0.tintKind == p.tintKind && $0.tint == p.tint }) { p.tint = nil }
        p.tint = TinColors.filled(places + [p]).last?.tint
        return p
    }

    func start() async {
        guard streamTasks.isEmpty else { return }
        streamTasks.append(Task { [weak self] in
            guard let stream = self?.repository.groupsStream() else { return }
            for await groups in stream { self?.receive(groups) }
        })
        streamTasks.append(Task { [weak self] in
            guard let stream = self?.repository.placesStream() else { return }
            for await places in stream { self?.receive(places) }
        })
        streamTasks.append(Task { [weak self] in
            guard let stream = self?.repository.entriesStream() else { return }
            for await all in stream {
                // The one place the owned/sold split is made. Everything downstream reads a list
                // that is already correct, rather than each consumer remembering to exclude sold
                // rows — which is the version of this feature that would have quietly broken the
                // tin total the first time somebody added a screen.
                self?.hasLoadedEntries = true
                self?.allEntries = all
                self?.entries = all.filter { !$0.isSold }
                self?.soldEntries = all.filter(\.isSold).sorted {
                    ($0.soldAt ?? .distantPast) > ($1.soldAt ?? .distantPast)
                }
                self?.reloadPrices()
                self?.publishWidgetSnapshot()
            }
        })
        streamTasks.append(Task { [weak self] in
            guard let stream = self?.repository.sealedStream() else { return }
            for await all in stream {
                self?.allSealed = all
                self?.sealed = all.filter { !$0.isSold }
                self?.reloadSealedProducts()
            }
        })
    }

    /// Re-read the catalog rows behind the sealed you own, then re-total. Skips the table scan
    /// entirely when there's no sealed — which is every tin that hasn't used the feature.
    private func reloadSealedProducts() {
        guard !allSealed.isEmpty else {
            sealedProducts = [:]
            sealedValue = (Money(0, moneyContext.display), 0, 0)
            return
        }
        // Keyed off `allSealed`, not `sealed`: a SOLD box still needs its product name for the
        // CSV export and the report, even though it contributes nothing to the value.
        let wanted = Set(allSealed.map(\.productId))
        let all = (try? store.allSealedProducts()) ?? []
        sealedProducts = Dictionary(uniqueKeysWithValues:
            all.filter { wanted.contains($0.tcgplayerId) }.map { ($0.tcgplayerId, $0) })
        reloadSealedValue()
    }

    /// Sealed prices are dollars: converted (and marked) in euros.
    private func reloadSealedValue() {
        let v = sealed.marketValue(products: sealedProducts)
        sealedValue = (moneyContext.money(v.total, .usd), v.priced, v.boxes)
    }

    /// The catalog artifact was swapped under the live store (daily update installed
    /// mid-session) — recompute everything cached from it.
    func catalogDidChange() {
        catalogGeneration += 1   // views keying caches (card names) off the catalog watch this
        reloadPrices()
        reloadSealedProducts()
        publishWidgetSnapshot()
    }
    private(set) var catalogGeneration = 0

    /// True when the catalog store can't be read (corrupt/missing DB) — the single honest
    /// signal for the ~26 silently-degrading `try?` catalog reads across collection views:
    /// every read funnels through the same store, so if prices fail here, names fail there.
    private(set) var catalogUnavailable = false

    private func reloadPrices() {
        let ids = Array(Set(entries.map(\.cardId)))
        // The base price read is the health signal; variant/condition reads may legitimately
        // come up empty on minimal catalogs and still degrade per-call.
        do {
            prices = try store.prices(cardIds: ids)
            catalogUnavailable = false
        } catch {
            prices = [:]
            catalogUnavailable = true
        }
        variantsByCard = (try? store.variantPrices(cardIds: ids)) ?? [:]
        conditionsByCard = (try? store.conditionPrices(cardIds: ids)) ?? [:]
        matrixByCard = (try? store.matrixPrices(cardIds: ids)) ?? [:]
        gradedByPrintingByCard = (try? store.gradedPrintingPrices(cardIds: ids)) ?? [:]
        deltasByCard = (try? store.deltas(cardIds: ids)) ?? [:]
        recomputeValues()
    }

    /// One bucketing pass over `entries`, then one `totalValue` per bucket — O(2n) for the whole
    /// screen, where per-divider `groupValue` calls were O(n × dividers).
    private func recomputeValues() {
        var byGroup: [String: [CollectionEntry]] = [:]
        for entry in entries { byGroup[entry.groupId, default: []].append(entry) }
        valuesByGroup = byGroup.mapValues { totalValue($0) }
        recomputeSmartMembers()
        tinValue = totalValue(entries)
        tinValueUsd = GroupStats.totalValue(entries: entries, prices: prices,
                                            variantsByCard: variantsByCard, conditionsByCard: conditionsByCard,
                                            matrixByCard: matrixByCard,
                                            gradedByPrintingByCard: gradedByPrintingByCard).total
        let forTrade = entries.filter(\.isForTrade)
        tradeEntries = GroupStats.sortedByValueDescending(
            entries: forTrade, prices: prices,
            variantsByCard: variantsByCard, conditionsByCard: conditionsByCard,
            matrixByCard: matrixByCard, gradedByPrintingByCard: gradedByPrintingByCard)
        tradeValue = totalValue(forTrade)
        weekMoves = Movers.summary(entries: entries, prices: prices, deltasByCard: deltasByCard,
                                   variantsByCard: variantsByCard, conditionsByCard: conditionsByCard,
                                   matrixByCard: matrixByCard, gradedByPrintingByCard: gradedByPrintingByCard,
                                   period: .d7)
    }

    /// `GroupStats.totalValue` with this model's price tables already threaded in.
    private func totalValue(_ entries: [CollectionEntry]) -> (total: Money, pricedCards: Int, totalCards: Int) {
        GroupStats.totalMoney(entries: entries, prices: prices,
                              variantsByCard: variantsByCard, conditionsByCard: conditionsByCard,
                              matrixByCard: matrixByCard, gradedByPrintingByCard: gradedByPrintingByCard,
                              ctx: moneyContext)
    }

    func entries(in groupId: String) -> [CollectionEntry] {
        if let smart = smartMembers[groupId] { return smart }
        return entries.filter { $0.groupId == groupId }
    }

    /// Dividers a card can be filed behind. Smart dividers pick their own members.
    var fileableGroups: [CardGroup] { groups.filter { !$0.isSmart } }
    private func isSmart(_ groupId: String) -> Bool { groups.contains { $0.id == groupId && $0.isSmart } }

    /// Members of each smart divider, recomputed with the values (they can depend on price).
    private(set) var smartMembers: [String: [CollectionEntry]] = [:]

    private func recomputeSmartMembers() {
        guard groups.contains(where: \.isSmart) else { smartMembers = [:]; return }
        let ids = Array(Set(entries.map(\.cardId)))
        let cards = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        smartMembers = SmartDividers.members(groups: groups, entries: entries, cards: cards,
                                             value: { [self] in entryValue($0) })
        for (id, members) in smartMembers { valuesByGroup[id] = totalValue(members) }
    }

    func saveGroup(_ group: CardGroup) async {
        await keepGroupColors { all in
            if let i = all.firstIndex(where: { $0.id == group.id }) { all[i] = group }
        }
        await write("save the divider") { try await repository.updateGroup(group) }
    }

    func createSmartGroup(name: String, rule: DividerRule, tag: String? = nil, color: Int? = nil) async -> String {
        let id = await createGroup(name: name)
        guard !id.isEmpty, var g = groups.first(where: { $0.id == id }) ?? Optional(CardGroup(
            id: id, name: name, sortOrder: (groups.map(\.sortOrder).max() ?? 0) + 1, createdAt: Date())) else { return id }
        g.rule = rule
        g.ruleTag = tag
        if let color { g.color = color }
        await saveGroup(g)
        return id
    }

    var allOwnedEntries: [CollectionEntry] { entries.sorted { $0.addedAt > $1.addedAt } }
    var ungroupedEntries: [CollectionEntry] { entries.filter { $0.groupId == "" } }
    /// Every tag on a card you own. Computed when a picker asks: tags have no list of their own.
    var usedTags: [String] { CardTags.used(in: entries) }

    /// Value of one entry, using everything the user saved (grade → condition → printing). nil
    /// when the recorded condition has no price of its own (e.g. DMG with no `price_by_condition`
    /// row) — display should read "no data", not silently substitute an NM/raw estimate.
    func entryValue(_ entry: CollectionEntry) -> Double? {
        let variants = variantsByCard[entry.cardId] ?? []
        let conditions = conditionsByCard[entry.cardId] ?? []
        let matrix = matrixByCard[entry.cardId] ?? []
        let gradedByPrinting = gradedByPrintingByCard[entry.cardId] ?? []
        guard GroupStats.isPricedExactly(entry, price: prices[entry.cardId], variants: variants, conditions: conditions,
                                         matrix: matrix, gradedByPrinting: gradedByPrinting)
        else { return nil }
        return GroupStats.entryValue(entry, price: prices[entry.cardId], variants: variants, conditions: conditions,
                                     matrix: matrix, gradedByPrinting: gradedByPrinting)
    }

    /// What a row shows for one entry: `entryValue`'s exactness rule, in the display currency,
    /// any language (`GroupStats.entryMoney`).
    func entryMoney(_ entry: CollectionEntry) -> Money? {
        let variants = variantsByCard[entry.cardId] ?? []
        let conditions = conditionsByCard[entry.cardId] ?? []
        let matrix = matrixByCard[entry.cardId] ?? []
        let graded = gradedByPrintingByCard[entry.cardId] ?? []
        if entry.languageValue == .en,
           !GroupStats.isPricedExactly(entry, price: prices[entry.cardId], variants: variants,
                                       conditions: conditions, matrix: matrix, gradedByPrinting: graded) {
            return nil
        }
        return GroupStats.entryMoney(entry, price: prices[entry.cardId], variants: variants,
                                     conditions: conditions, matrix: matrix, gradedByPrinting: graded,
                                     ctx: moneyContext)
    }

    /// A divider's value. Served from `valuesByGroup`; a divider with no entries has no bucket
    /// and reads as zero, which is what an empty divider is worth.
    func groupValue(_ groupId: String) -> (total: Money, pricedCards: Int, totalCards: Int) {
        valuesByGroup[groupId] ?? (Money(0, moneyContext.display), 0, 0)
    }

    /// The catalog's price date — prices always carry their as-of stamp (Caption Ledger Rule).
    var priceAsOf: String? { try? store.priceAsOf() }

    /// One snapshot per tin-total recompute — the same numbers the Collection header shows,
    /// plus 7-day movement from the portfolio series when history data exists (average/expert
    /// tier; empty history ⇒ value-only snapshot, widget hides the Δ row and sparkline — gated
    /// on `series.cardsWithHistory > 0`, not just `points.count`: with zero history coverage
    /// `PortfolioHistory.series` still buckets ≥2 points from `ownedDates` alone, flat at the
    /// current value — a real-looking but informationless "trend").
    ///
    /// The history-fetch + `PortfolioHistory.series` compute is one SQL query per priced card —
    /// too slow to run synchronously on @MainActor on every entries-stream emission. `widgetSnapshotTask`
    /// itself IS the detached compute (mirroring `PortfolioModel.refresh`), so a superseded
    /// emission's `cancel()` genuinely stops the in-flight work — checked before the expensive
    /// series compute, and again *inside* the `MainActor.run` closure right before `schedule(...)`,
    /// not just the final write. That second check must live inside the closure, not before the
    /// `await`: a superseding `publishWidgetSnapshot` call also runs on the MainActor (it does
    /// `cancel()` then creates the new task), so it can't interleave mid-closure — check-then-schedule
    /// is atomic and a stale compute can never overwrite a newer snapshot. Snapshotting
    /// `v`/`entries`/`prices`/etc. synchronously on @MainActor before creating the task (and
    /// cancelling the old one first) is what makes that guarantee hold from the very first line.
    /// Also called when collecting mode changes, which moves no data but changes what the widget shows.
    func publishWidgetSnapshot() {
        guard widgetWriter != nil else { return }
        widgetSnapshotTask?.cancel()
        // The widget prints one number: the tin total when it is one amount in the display
        // currency; otherwise (no rate yet, two currencies) the dollar total of English copies.
        let shown: (value: Double, currency: Currency, converted: Bool) =
            tinValue.total.single.map { ($0.value, $0.currency, tinValue.total.converted) }
            ?? (tinValueUsd, .usd, false)
        let seriesFactor: Double? = shown.currency == .usd ? 1 : moneyContext.seriesFactor
        let entries = self.entries
        let prices = self.prices
        let variantsByCard = self.variantsByCard
        let conditionsByCard = self.conditionsByCard
        let matrixByCard = self.matrixByCard
        let gradedByPrintingByCard = self.gradedByPrintingByCard
        let asOf = prices.values.map(\.asOf).max()   // "yyyy-MM-dd" sorts lexicographically
        let store = self.store   // @unchecked Sendable — safe to hand to a detached task
        widgetSnapshotTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let ids = Array(Set(entries.map(\.cardId)))
            let histories = (try? store.priceHistory(cardIds: ids)) ?? [:]
            let series = PortfolioHistory.series(entries: entries, histories: histories,
                                                 prices: prices, variantsByCard: variantsByCard,
                                                 conditionsByCard: conditionsByCard,
                                                 matrixByCard: matrixByCard,
                                                 gradedByPrintingByCard: gradedByPrintingByCard)
            var delta7d: Double?
            var sparkline: [Double]?
            if series.points.count >= 2, series.cardsWithHistory > 0, let last = series.points.last {
                let cutoff = last.date.addingTimeInterval(-7 * 86_400)
                if let base = series.points.last(where: { $0.date <= cutoff }), base.value > 0 {
                    delta7d = (last.value - base.value) / base.value
                }
                // The series is dollars; in euros it is drawn at today's rate, or not at all.
                sparkline = seriesFactor.map { k in series.points.suffix(12).map { $0.value * k } }
            }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self?.widgetWriter?.schedule(WidgetSnapshot(
                    totalValue: shown.value,
                    cardCount: entries.cardCount,
                    delta7d: delta7d,
                    sparkline: sparkline,
                    asOf: asOf,
                    updatedAt: Date(),
                    hidesPrices: CollectingMode.isOn ? true : nil,
                    currency: shown.currency == .usd ? nil : shown.currency.code,
                    converted: shown.converted ? true : nil))
            }
        }
    }

    /// Set when a collection write fails (disk full, etc.); MainTabView presents it as an
    /// alert wherever the user is. The repository rolls failed writes back, so "wasn't saved"
    /// is literally what the UI now shows.
    var writeError: WriteError?
    struct WriteError: Equatable { let message: String }

    /// Run a repository write; on failure surface an alert phrased around `what`
    /// ("save the card", "delete the divider") and report false.
    @discardableResult
    private func write(_ what: String, _ body: () async throws -> Void) async -> Bool {
        do { try await body(); return true }
        catch {
            writeError = WriteError(message: "Couldn't \(what) — nothing was changed. Check free storage and try again.")
            return false
        }
    }

    // MARK: Undo

    /// The last destructive change, kept just long enough to offer it back. Every delete dialog
    /// in the app said "this can't be undone" — and it couldn't, so one mis-swipe on a graded copy
    /// meant retyping the grade, the fee, the date and the shop it came from.
    struct UndoableDelete: Equatable, Identifiable {
        let id = UUID()
        /// "Removed Charizard ex" — what the toast says happened.
        let message: String
        let groups: [CardGroup]
        let entries: [CollectionEntry]
        /// Rows the change CREATED (a stack split into pocket-sized copies), removed on undo.
        var mintedIds: [String] = []
        /// The changed rows as the change left them, so undo takes back only what it did
        /// (`UndoRestore`). Empty = `entries` simply go back as they were.
        var written: [CollectionEntry] = []
        /// Sealed products removed or changed, as they were; `writtenSealed` as the change left
        /// them, and `sealedOrder` the ids in the order they stood.
        var sealed: [SealedEntry] = []
        var writtenSealed: [SealedEntry] = []
        var sealedOrder: [String] = []
        /// When this offer lapses. Stamped by `offerUndo`, and carried on the offer rather than
        /// left to the toast so the countdown bar stays HONEST: SwiftUI can tear the toast down
        /// and rebuild it mid-window (the entries stream re-evaluates that subtree right after a
        /// delete — see `undoExpiry` below), and a view-owned timer would restart from full and
        /// promise time that isn't there. The deadline is the truth; the bar just reads it.
        var expiresAt: Date = .distantFuture
        /// How long it was on offer for in all, so the bar knows what full is.
        var window: Duration = ToastWindow.undo
    }
    private(set) var undoable: UndoableDelete?

    /// Counts down the offer. Owned by the model, NOT by a `.task` on the toast view: SwiftUI
    /// cancels a view task whenever it tears the view down or re-identifies it, and the entries
    /// stream fires immediately after a delete — re-evaluating exactly that subtree. The cancelled
    /// `try? await Task.sleep` then swallowed its own CancellationError and fell straight through
    /// to the clear, so the offer was raised and wiped inside a frame and no toast was ever
    /// visible, at any placement. (Same trap `publishWidgetSnapshot` guards against, and the same
    /// "policy belongs in the model where a test can reach it" lesson as the scanner's auto-pause.)
    private var undoExpiry: Task<Void, Never>?


    func clearUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoable = nil
    }

    /// Raise an undo offer and start its countdown, replacing any offer already standing.
    private func offerUndo(_ offer: UndoableDelete) {
        undoExpiry?.cancel()
        var offer = offer
        let window = ToastWindow.undo(assisted: ToastWindow.isAssisted)
        offer.window = window
        offer.expiresAt = Date().addingTimeInterval(window.seconds)
        undoable = offer
        SpokenAloud.say(SpokenAloud.undoOffer(offer.message))
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: window)
            // A cancelled sleep means a NEWER offer superseded this one (or someone took the
            // undo). Clearing here would wipe that newer offer — the exact bug this moved to fix.
            guard !Task.isCancelled else { return }
            self?.undoable = nil
            self?.undoExpiry = nil
        }
    }

    /// Put back exactly what was removed, ids and all, in one write. `replaceAll` is the only
    /// repository call that preserves ids (it exists for backup restore) — `createGroup`/`addEntry`
    /// would mint new ones, which would orphan the entries pointing at the old group id.
    func undoLastDelete() async {
        guard let undone = undoable else { return }
        undoExpiry?.cancel()
        undoExpiry = nil
        undoable = nil

        var restoredGroups = groups
        for group in undone.groups {
            // Replace when it still exists: filing a divider into a binder can change its settings.
            if let i = restoredGroups.firstIndex(where: { $0.id == group.id }) { restoredGroups[i] = group }
            else { restoredGroups.append(group) }
        }
        // The snapshot carries the original sortOrder, so a restored divider lands back in its
        // old position rather than at the end.
        restoredGroups.sort { $0.sortOrder < $1.sortOrder }

        // `allEntries`, NOT `entries`: this hands `replaceAll` the complete file. Built from the
        // sold-filtered list it would rewrite the collection without a single sold row in it —
        // pressing Undo would silently delete your entire sale history.
        let restoredEntries = UndoRestore.entries(allEntries, before: undone.entries, written: undone.written,
                                                  minted: Set(undone.mintedIds))
        // `replaceAll` rewrites the whole file — omitting sealed here would make pressing Undo on
        // a deleted divider silently destroy every sealed product in the tin. `allSealed`, NOT
        // `sealed`, for the same reason as `allEntries` above: the owned list leaves out opened
        // and sold boxes, and passing it erased them. Unchanged unless the undo is of a box.
        let restoredSealed = UndoRestore.sealed(allSealed, before: undone.sealed, written: undone.writtenSealed,
                                                order: undone.sealedOrder)
        await write("undo that") {
            try await repository.replaceAll(groups: restoredGroups, entries: restoredEntries,
                                            sealed: restoredSealed)
        }
    }

    private func cardName(_ cardId: String) -> String {
        (try? store.card(id: cardId))?.name ?? "card"
    }

    @discardableResult
    func createGroup(name: String) async -> String {
        var id = ""
        await write("create the divider") { id = try await repository.createGroup(name: name) }
        return id
    }
    func renameGroup(id: String, name: String) async {
        await write("rename the divider") { try await repository.renameGroup(id: id, name: name) }
    }
    func deleteGroup(id: String, keepingEntries: Bool = false) async {
        let group = groups.first { $0.id == id }
        // Snapshot BEFORE the write: with `keepingEntries` these rows survive with groupId "",
        // and the pre-delete copies are what remember which divider they belonged to.
        var affected = entries.filter { $0.groupId == id }
        if !keepingEntries {
            // Sold rows behind it go too, so check every row, not just the owned ones.
            let removing = allEntries.filter { $0.groupId == id }
            guard let off = await takeDownRecords(removing) else { return }
            affected = affected.map { e in off.first { $0.id == e.id } ?? e }
        }
        await keepGroupColors { $0.removeAll { $0.id == id } }
        let ok = await write("delete the divider") {
            try await repository.deleteGroup(id: id, keepingEntries: keepingEntries)
        }
        guard ok, let group else { return }
        let n = affected.cardCount
        offerUndo(UndoableDelete(
            message: keepingEntries || affected.isEmpty
                ? "Deleted “\(group.name)”"
                : "Deleted “\(group.name)” and \(n) \(n == 1 ? "card" : "cards")",
            groups: [group], entries: affected))
    }
    /// Take a deck box apart: its cards go back to No divider, joining identical copies there, and
    /// the box goes. Undo puts the box back with every card in it.
    func disbandDeck(_ deck: CardGroup) async {
        let out = DeckFiling.move(entries(in: deck.id).map { DeckStatus.Pick(entryId: $0.id, qty: $0.qty) },
                                  to: "", entries: entries)
        let inBox = allEntries.filter { $0.groupId == deck.id }   // sold copies too; read before the write refiles them
        await keepGroupColors { $0.removeAll { $0.id == deck.id } }
        let ok = await write("disband the deck") {
            if !out.isEmpty { try await repository.applyEntryEdits(updated: out.changed, deletedIds: out.deleted) }
            // `keepingEntries`: sold copies recorded in this box stay on file too.
            try await repository.deleteGroup(id: deck.id, keepingEntries: true)
        }
        guard ok else { return }
        let restored = Set(out.originals.map(\.id))
        offerUndo(UndoableDelete(message: "Disbanded “\(deck.name)”", groups: [deck],
                                 entries: out.originals + inBox.filter { !restored.contains($0.id) }))
    }
    func reorderGroups(ids: [String]) async {
        await write("reorder the dividers") { try await repository.reorderGroups(orderedIds: ids) }
    }

    func canMoveDivider(_ group: CardGroup, _ step: DividerOrder.Step) -> Bool {
        DividerOrder.stepping(group.id, step, in: dividers.map(\.id)) != nil
    }

    /// The same move as dragging it past one neighbour, saved the same way.
    func moveDivider(_ group: CardGroup, _ step: DividerOrder.Step) async {
        guard let ids = DividerOrder.stepping(group.id, step, in: dividers.map(\.id)) else { return }
        let ok = await write("reorder the dividers") { try await repository.reorderGroups(orderedIds: ids) }
        if ok { SpokenAloud.say(DividerOrder.spoken(group.name, step, id: group.id, in: ids)) }
    }

    /// A new card filed behind a divider that names a place goes there (opt-in per divider).
    func homePlace(behind groupId: String) -> PlaceRef? {
        guard let placeId = groups.first(where: { $0.id == groupId })?.defaultPlaceId,
              places.physical.contains(where: { $0.id == placeId }) else { return nil }
        return PlaceRef(placeId: placeId)
    }

    @discardableResult
    func saveEntry(_ entry: CollectionEntry) async -> Bool {
        var entry = entry
        let previous = allEntries.first { $0.id == entry.id }
        // Nothing is filed behind a smart divider; it picks its own members.
        if isSmart(entry.groupId) { entry.groupId = previous?.groupId ?? "" }
        if previous == nil, entry.place == nil { entry.place = homePlace(behind: entry.groupId) }
        // `allEntries`: a sold row edited from the Gone section is not in `entries`, and looking
        // there would send an existing id down the *add* path — minting a duplicate of a row that
        // already exists rather than updating it.
        if let old = allEntries.first(where: { $0.id == entry.id }) {
            // The one save every edit passes through, so it's where a move or a condition change
            // becomes a dated event in the copy's history (COPIES.md, Tomas 2026-12-23).
            let entry = CopyHistory.recordingChanges(from: old, to: entry)
            let ok = await write("save the card") { try await repository.updateEntry(entry) }
            if ok, !entry.isSold, entry.qty > old.qty {
                onAcquired?(AcquiredCopy(entryId: entry.id, cardId: entry.cardId, count: entry.qty - old.qty))
            }
            return ok
        } else {
            var rowId = entry.id
            let ok = await write("save the card") { rowId = try await addOrIncrement(entry) }
            if ok, !entry.isSold { onAcquired?(AcquiredCopy(entryId: rowId, cardId: entry.cardId, count: entry.qty)) }
            return ok
        }
    }

    /// Fires once a write has put another copy of a card in the tin: the form, "Add another copy",
    /// the binder check, and everything that files a scan (the tray, a box opening, Show mode, the
    /// cards you took in a trade). Set by AppModel, which owns what follows: the wishlist's switch,
    /// and the questions about the wishlist and a planned pocket (`AddedCards`).
    ///
    /// Deliberately NOT fired by the paths that rewrite records rather than add a card you just
    /// got: CSV import (`addEntries`), restoring a backup, sync, undo, bringing a sold card back,
    /// or filing copies you already own into pockets. Importing an old export must not empty a
    /// wishlist.
    var onAcquired: ((AcquiredCopy) -> Void)?

    /// The one place a *new* entry lands, so every add path behaves the same: an identical plain
    /// copy already in the tin gets its quantity bumped instead of gaining a second ×1 row it
    /// can't be told apart from (see `CollectionEntry.isSameCopy`). CSV import is deliberately
    /// not routed here — it's append-only into its own divider by design.
    /// Returns the row the copy ended up on.
    private func addOrIncrement(_ entry: CollectionEntry) async throws -> String {
        if var twin = entries.first(where: { $0.isSameCopy(as: entry) }) {
            twin.qty += entry.qty
            try await repository.updateEntry(twin)
            return twin.id
        }
        try await repository.addEntry(entry)
        return entry.id
    }

    /// Batch add (CSV import) — one repository write + one stream notification for the whole
    /// set, instead of N round trips through `saveEntry`.
    func addEntries(_ entries: [CollectionEntry]) async {
        await write("import the cards") { try await repository.addEntries(entries) }
    }

    /// One more of exactly this copy — same printing, condition, grade and cost basis.
    ///
    /// Pulling a second identical card out of a pack is the most ordinary thing that happens to a
    /// collection, and it cost a row tap, a mode switch or a swipe, a sheet, a stepper and a Save.
    /// Goes through `saveEntry`, so the id is known and it takes the update path rather than
    /// minting a second row that can't be told apart from the first.
    func addCopy(_ entry: CollectionEntry) async {
        var bumped = entry
        bumped.qty += 1
        await saveEntry(bumped)
    }

    // MARK: Copy IDs and publishing (COPIES.md §4)

    var copyPublisher = CopyPublisher()

    /// Give each of these copies an ID (and its record link) in one write. Returns them as saved;
    /// an empty array if the write failed, so no label is printed with an ID the tin doesn't hold.
    func issueCopyIDs(_ copies: [CollectionEntry]) async -> [CollectionEntry] {
        guard !copies.isEmpty else { return [] }
        let issued = copies.map { CopyPublishing.issueID($0) }
        let ok = await write("save the copy IDs") { try await repository.applyEntryEdits(updated: issued, deletedIds: []) }
        return ok ? issued : []
    }

    enum PublishFailure: Error { case network }

    /// The public record for one copy: name, set and the box it was pulled from, looked up now.
    private func publishInputs(_ e: CollectionEntry) -> (name: String?, set: String?, pulledFrom: String?) {
        let card = try? store.card(id: e.cardId)
        let set = card.flatMap { try? store.set(id: $0.setId) }?.name
        let box = e.openedFrom.flatMap { id in allSealed.first { $0.id == id } }.flatMap { sealedProduct($0)?.name }
        return (card?.name, set, box)
    }

    /// The record exactly as publishing this copy would upload it — for the preview the owner sees
    /// first. Built from the same inputs as `publishCopy`, so the preview can't drift from it.
    func previewRecord(_ entry: CollectionEntry) -> CopyRecord? {
        let inputs = publishInputs(entry)
        return try? CopyPublishing.record(for: CopyPublishing.issueID(entry), cardName: inputs.name,
                                          setName: inputs.set, pulledFrom: inputs.pulledFrom)
    }

    /// Publish (or bring up to date) one copy's record. Saves the entry only after the upload
    /// succeeded, so the switch never says "published" for a record that isn't there.
    @discardableResult
    func publishCopy(_ entry: CollectionEntry) async -> Bool {
        let inputs = publishInputs(entry)
        let published: CollectionEntry
        do {
            published = try await copyPublisher.publish(entry, cardName: inputs.name, setName: inputs.set,
                                                        pulledFrom: inputs.pulledFrom)
        } catch {
            writeError = WriteError(message: Self.publishFailureMessage(error))
            return false
        }
        guard published != entry else { return true }
        return await write("save the card") { try await repository.updateEntry(published) }
    }

    /// Before published copies leave the tin, take their records down. Once a row is deleted its
    /// write secret goes with it, and the label would keep showing the record for up to 400 days
    /// with no way left to stop it. Returns the rows as unpublished (and saved that way, so an
    /// undo or a failed delete never claims a record that isn't there), or nil — after saying why
    /// — if a take-down failed, in which case the caller removes nothing.
    func takeDownRecords(_ rows: [CollectionEntry]) async -> [CollectionEntry]? {
        var out: [CollectionEntry] = []
        var changed: [CollectionEntry] = []
        for e in rows {
            guard e.copyLink?.isPublished == true else { out.append(e); continue }
            guard let off = try? await copyPublisher.unpublish(e) else {
                writeError = WriteError(message: "Couldn't take the public record of \(cardName(e.cardId)) down, so nothing was removed. Check your connection and try again.")
                return nil
            }
            out.append(off); changed.append(off)
        }
        if !changed.isEmpty {
            _ = await write("save the card") { try await repository.applyEntryEdits(updated: changed, deletedIds: []) }
        }
        return out
    }

    /// Keep every published record alive, sold cards included (Tomas, 2026-12-23: "Leave it up").
    /// The server forgets a record 400 days after its last upload; this re-uploads any older than
    /// `CopyPublishing.refreshAfter` (300 days). Runs on launch and on every foreground; cheap —
    /// `publish` returns without a network call for anything recent and unchanged.
    func refreshDuePublishedCopies(now: Date = Date()) async {
        let due = allEntries.filter {
            guard let at = $0.copyLink?.publishedAt else { return false }
            return now.timeIntervalSince(at) >= CopyPublishing.refreshAfter
        }
        for e in due { await refreshPublishedCopy(id: e.id) }
    }

    /// Why Publish didn't work, in words that point at the right fix. A server without the
    /// `/copy` route (every Worker before this feature) answers 404 or 405 — that is not the
    /// owner's connection, and saying so would send them chasing the wrong thing.
    static func publishFailureMessage(_ error: Error) -> String {
        switch error as? LiveShareTransportError {
        case .status(404)?, .status(405)?:
            return "Publishing isn't available yet — The Tin's server hasn't been updated for it. Nothing was published; your card is unchanged."
        case .noAppCheck?, .status(401)?:
            return "Couldn't confirm this is the real The Tin app, so nothing was published. Try again in a minute."
        default:
            return "Couldn't publish this card's record — check your connection and try again. Nothing was changed."
        }
    }

    @discardableResult
    func unpublishCopy(_ entry: CollectionEntry) async -> Bool {
        guard let off = try? await copyPublisher.unpublish(entry) else {
            writeError = WriteError(message: "Couldn't take this card's record down — check your connection and try again. It is still published.")
            return false
        }
        return await write("save the card") { try await repository.updateEntry(off) }
    }

    /// After an edit to a published copy: re-upload if what it says changed (or it's old).
    /// Quiet on failure — the next edit or launch tries again, and the old record stays up.
    func refreshPublishedCopy(id: String) async {
        // A sold card stays published: publishing was the owner's choice, and the record says
        // nothing about the sale. They can unpublish it from the Gone list's edit screen.
        guard let e = allEntries.first(where: { $0.id == id }), e.copyLink?.isPublished == true else { return }
        let inputs = publishInputs(e)
        guard let updated = try? await copyPublisher.publish(e, cardName: inputs.name, setName: inputs.set,
                                                             pulledFrom: inputs.pulledFrom), updated != e else { return }
        _ = await write("save the card") { try await repository.updateEntry(updated) }
    }

    // MARK: Filing into binders (BinderFiling.swift)

    /// Write a filing in one go and offer it back. The undo restores every changed row as it was
    /// and removes the copies split off stacks, so the tin is exactly as before.
    @discardableResult
    func applyFiling(_ r: FilingResult, message: String, groupsBefore: [CardGroup] = []) async -> Bool {
        guard !r.isEmpty else { return true }
        let ok = await write("file the cards") { try await repository.applyEntryEdits(updated: r.changed, deletedIds: r.deleted) }
        guard ok else { return false }
        offerUndo(UndoableDelete(message: message, groups: groupsBefore, entries: r.originals, mintedIds: r.minted))
        return true
    }

    /// New spot numbers for copies that haven't moved: a display case whose grid changed.
    func updateSpots(_ rows: [CollectionEntry]) async -> Bool {
        guard !rows.isEmpty else { return true }
        return await write("save the display case") { try await repository.applyEntryEdits(updated: rows, deletedIds: []) }
    }

    /// The plan for "Put these cards in a binder…": the divider's cards in `options.order`.
    func binderFillPlan(divider groupId: String, binder: Place, options: BinderFill.Options) -> BinderFill.Plan {
        let cards = entries(in: groupId)
        let ids = Array(Set(cards.map(\.cardId)))
        let records = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var dates: [String: String?] = [:]
        let dex = options.order == .dex
            ? ((try? store.dexIds(forCards: ids)) ?? [:]).compactMapValues { $0.min() } : [:]
        let sorted = TinSorting.sorted(cards, by: options.order, card: { records[$0] },
                                       setDate: { id in
                                           if let d = dates[id] { return d }
                                           let d = (try? self.store.set(id: id))?.releaseDate
                                           dates[id] = d
                                           return d
                                       },
                                       value: entryValue, dex: { dex[$0] })
        return BinderFill.plan(sorted, into: binder, all: allEntries, options: options)
    }

    /// Carry out a fill plan, and optionally make the binder the divider's home for new cards.
    @discardableResult
    func fillBinder(_ plan: BinderFill.Plan, binder: Place, divider: CardGroup?, makeHome: Bool) async -> Bool {
        var before: [CardGroup] = []
        if makeHome, var g = divider, !g.isSmart, g.defaultPlaceId != binder.id {
            before = [g]
            g.defaultPlaceId = binder.id
            await saveGroup(g)
        }
        let n = plan.cardCount
        return await applyFiling(plan.result, message: "Filed \(n) \(n == 1 ? "card" : "cards") in \(binder.name)",
                                 groupsBefore: before)
    }

    // MARK: Places

    func place(_ id: String?) -> Place? { id.flatMap { id in places.first { $0.id == id } } }

    /// Owned copies filed at a place, in page/pocket order.
    func entries(atPlace id: String) -> [CollectionEntry] {
        entries.filter { $0.place?.placeId == id }.sorted {
            ($0.place?.page ?? .max, $0.place?.pocket ?? .max) < ($1.place?.page ?? .max, $1.place?.pocket ?? .max)
        }
    }

    @discardableResult
    func savePlace(_ place: Place) async -> Bool {
        await keepPlaceColors { all in
            if let i = all.firstIndex(where: { $0.id == place.id }) { all[i] = place } else { all.append(place) }
        }
        return await write("save the place") { try await repository.savePlace(place) }
    }

    func createPlace(name: String, kind: PlaceKind, shape: BinderShape?) async -> Place? {
        let p = tinted(Place(id: UUID().uuidString, name: name, kind: kind,
                             shape: kind.hasPockets ? (shape ?? .default) : nil,
                             sortOrder: (places.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date()))
        return await savePlace(p) ? p : nil
    }

    /// Cards there keep everything else; they just no longer say where they are.
    func deletePlace(id: String) async {
        await keepPlaceColors { $0.removeAll { $0.id == id } }
        await write("delete the place") { try await repository.deletePlace(id: id) }
    }

    /// Put one copy in a pocket (or a place without a pocket). Through `saveEntry`, so the move is
    /// recorded in the copy's history.
    func file(_ entry: CollectionEntry, at ref: PlaceRef?) async {
        var moved = entry
        moved.place = ref
        await saveEntry(moved)
    }

    func moveEntry(_ entry: CollectionEntry, toGroup groupId: String) async {
        guard !isSmart(groupId) else { return }
        if let full = deckFullMessage(adding: entry.qty, to: groupId) { writeError = WriteError(message: full); return }
        var moved = entry
        moved.groupId = groupId
        await saveEntry(moved)
    }

    /// Refile many cards behind one divider in a single write — the answer to a CSV import that
    /// landed 500 cards in one place. Arrivals fold into an identical plain copy already there,
    /// exactly as a single add does (`CollectionEntry.isSameCopy`), so bulk refiling can't
    /// re-create the duplicate rows that rule exists to prevent.
    func moveEntries(ids: Set<String>, toGroup groupId: String) async {
        guard !isSmart(groupId) else { return }
        let moving = entries.filter { ids.contains($0.id) && $0.groupId != groupId }
        guard !moving.isEmpty else { return }
        if let full = deckFullMessage(adding: moving.cardCount, to: groupId) { writeError = WriteError(message: full); return }
        // Rows already behind the destination divider, plus each arrival as it lands — so two
        // moved copies of the same card fold into each other, not just into a pre-existing row.
        var pool = entries.filter { $0.groupId == groupId && !ids.contains($0.id) }
        let quantityBefore = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0.qty) })
        var deletedIds: [String] = []
        for var entry in moving {
            entry.groupId = groupId
            if let i = pool.firstIndex(where: { $0.isSameCopy(as: entry) }) {
                pool[i].qty += entry.qty
                deletedIds.append(entry.id)
            } else {
                pool.append(entry)
            }
        }
        // Write back arrivals (no prior quantity) and absorbers that grew; leave the rest alone.
        let updated = pool.filter { quantityBefore[$0.id] != $0.qty }
        // As they were: every arrival, and each row already there that took one in.
        let absorbers = Set(updated.map(\.id)).intersection(quantityBefore.keys)
        let originals = moving + entries.filter { absorbers.contains($0.id) }
        let ok = await write("move the cards") {
            try await repository.applyEntryEdits(updated: updated, deletedIds: deletedIds)
        }
        guard ok else { return }
        // No name while a divider made for this move is still on its way from the stream.
        let to = groupId.isEmpty ? " to No divider" : groups.first { $0.id == groupId }.map { " to \($0.name)" } ?? ""
        let n = moving.cardCount
        offerUndo(UndoableDelete(message: "Moved \(n) \(n == 1 ? "card" : "cards")\(to)",
                                 groups: [], entries: originals, written: updated))
    }

    /// Set the same facts on many cards in one write — the bulk sibling of `saveEntry`.
    ///
    /// The arithmetic and the twin fold live in `BulkEdit`, which owns no repository and no view;
    /// this is only the write. One `applyEntryEdits` for the whole selection, so forty cards cost
    /// one round trip and one stream notification rather than forty of each.
    func bulkEdit(ids: Set<String>, _ edit: BulkEdit) async {
        let originals = entries.filter { ids.contains($0.id) }
        let (updated, deletedIds) = edit.apply(to: originals)
        guard !updated.isEmpty else { return }
        let ok = await write("edit the cards") {
            try await repository.applyEntryEdits(updated: updated, deletedIds: deletedIds)
        }
        // Nothing to take back when every card already said what the edit says.
        guard ok, updated != originals else { return }
        let n = originals.cardCount
        offerUndo(UndoableDelete(message: "Edited \(n) \(n == 1 ? "card" : "cards")",
                                 groups: [], entries: originals, written: updated))
    }

    // MARK: Sold / traded away

    /// Record that a copy has gone. Not a delete: the row keeps its card, its condition, its
    /// cost basis and its acquisition detail, and stops counting toward what you own.
    ///
    /// `copies`: how many of the row went; nil is all of them. Part of a stack is split off first
    /// (`CopySplit.take`): what stays keeps the row, its photos, ID and history, and the price paid
    /// and grading fee are shared out between the two.
    ///
    /// Undoable through the same six-second toast as a delete, because the two gestures sit next
    /// to each other and one of them used to be the only option.
    func markSold(_ entry: CollectionEntry, copies: Int? = nil, on date: Date, for amount: Double?,
                  currency: Currency = .usd) async {
        let split = CopySplit.take(copies ?? entry.qty, from: entry, newId: UUID().uuidString)
        var sold = split.part
        sold.soldAt = date
        sold.soldFor = amount
        // The amount is typed in the copy's own currency once it has one; a copy with no amounts
        // yet takes the one it was typed in (dollars are never written).
        if amount != nil, !entry.hasTypedAmount { sold.currency = currency.stored }
        // The copy is gone, so it can't still be on offer — leaving the flag would keep it on a
        // trade list you'd bring to a meetup.
        sold.forTrade = nil
        // Both halves in one write, so nothing can stop between them and leave a copy on both sides.
        let ok = await write("record that sale") {
            if let rest = split.rest {
                try await repository.applyEntryEdits(updated: [rest, sold], deletedIds: [])
            } else {
                try await repository.updateEntry(sold)
            }
        }
        guard ok else { return }
        let some = split.rest == nil ? "" : "\(sold.qty) of \(entry.qty) "
        offerUndo(UndoableDelete(message: "Marked \(some)\(cardName(entry.cardId)) as gone",
                                 groups: [], entries: [entry],
                                 mintedIds: split.rest == nil ? [] : [sold.id],
                                 written: [split.rest ?? sold]))
    }

    /// Put a sold copy back among the cards you own — the sale fell through, or it was a mis-tap.
    func markUnsold(_ entry: CollectionEntry) async {
        var restored = entry
        restored.soldAt = nil
        restored.soldFor = nil
        await write("bring that card back") { try await repository.updateEntry(restored) }
    }

    /// Write the outgoing half of an executed trade — copies gone as sold-with-no-proceeds, plus
    /// the shrunken remainder of any stack traded in part.
    ///
    /// ONE write, deliberately: a stack split across two writes could crash between them and
    /// leave a copy that had both left and stayed. `TradeSession.plan` builds both rows together
    /// for exactly this reason.
    func applyTradePlan(_ plan: TradePlan) async -> Bool {
        guard !plan.updatedEntries.isEmpty else { return true }
        return await write("record that trade") {
            try await repository.applyEntryEdits(updated: plan.updatedEntries, deletedIds: [])
        }
    }

    /// Put the tin back to before the trade — the outgoing half only; the trade screen clears the
    /// incoming drafts out of the tray itself.
    ///
    /// A backup snapshot is written before every execute, but restoring one reverses everything
    /// done since, so it is no answer to "wrong card". This is: the original rows written back
    /// over the sold ones, and any row the plan MINTED (the sold half of a stack traded in part)
    /// deleted — without that, those copies would exist twice.
    func revertTradePlan(_ plan: TradePlan) async -> Bool {
        guard !plan.originalEntries.isEmpty || !plan.mintedIds.isEmpty else { return true }
        return await write("undo that trade") {
            try await repository.applyEntryEdits(updated: plan.originalEntries,
                                                 deletedIds: plan.mintedIds)
        }
    }

    func deleteEntry(id: String) async {
        // Sold rows are deletable too (from the Gone section), so look in the full list — else
        // the write lands but the undo offer never appears.
        guard let found = allEntries.first(where: { $0.id == id }) else { return }
        guard let removed = await takeDownRecords([found])?.first else { return }
        let ok = await write("remove the card") { try await repository.deleteEntry(id: id) }
        guard ok else { return }
        offerUndo(UndoableDelete(message: "Removed \(cardName(removed.cardId))",
                                 groups: [], entries: [removed]))
    }

    // MARK: Sealed products

    /// Add or update a sealed product. `allSealed`, not `sealed`: editing a sold box from a future
    /// "gone" surface must route a known id to `updateSealed` rather than minting a duplicate.
    ///
    /// There is deliberately no add-or-increment twin rule here (`CollectionEntry.isSameCopy`).
    /// Sealed has no condition/grade/printing to compare, so "the same product twice" is just a
    /// quantity — which the form already asks for directly.
    @discardableResult
    /// Log a box opening: each pull is filed as pulled from that box with its share of the box's
    /// price, then the box is marked opened. Returns the drafts filed, so the tray keeps the rest.
    func logOpening(of box: SealedEntry, pulls: [ScanDraft], at date: Date = Date()) async -> Set<String> {
        let (remaining, opened) = OpeningLog.open(box, at: date)
        let count = pulls.reduce(0) { $0 + $1.qty }
        let shares = OpeningLog.shares(boxCost: OpeningLog.boxCost(box), pulls: count)
        var filed = Set<String>()
        var next = 0
        for d in pulls {
            let paid = shares.map { Array($0[next..<(next + d.qty)]).reduce(0, +) }
            next += d.qty
            var draft = d
            draft.acquiredVia = .pulled
            if await commitScan(draft, to: .tin, pricePaid: paid, acquiredAt: date, openedFrom: opened.id,
                                currency: box.currencyValue) {
                filed.insert(d.id)
            }
        }
        guard !filed.isEmpty else { return [] }
        if let remaining { _ = await saveSealed(remaining) }
        _ = await saveSealed(opened)
        return filed
    }

    func saveSealed(_ entry: SealedEntry) async -> Bool {
        if allSealed.contains(where: { $0.id == entry.id }) {
            return await write("save the sealed product") { try await repository.updateSealed(entry) }
        }
        return await write("save the sealed product") { try await repository.addSealed(entry) }
    }

    /// A save from the edit form. Turning three boxes into one is how a box leaves without being
    /// sold or opened, so fewer than before can be undone, like a delete.
    func editSealed(_ entry: SealedEntry) async -> Bool {
        let before = allSealed.first { $0.id == entry.id }
        guard await saveSealed(entry) else { return false }
        if let before, !before.isSold, entry.qty < before.qty {
            offerUndo(UndoableDelete(message: "Changed \(sealedName(entry)) from \(before.qty) to \(entry.qty)",
                                     groups: [], entries: [], sealed: [before], writtenSealed: [entry]))
        }
        return true
    }

    func deleteSealed(id: String) async {
        let order = allSealed.map(\.id)
        let removed = allSealed.first { $0.id == id }
        let ok = await write("remove the sealed product") { try await repository.deleteSealed(id: id) }
        guard ok, let removed else { return }
        offerUndo(UndoableDelete(message: "Removed \(sealedName(removed))",
                                 groups: [], entries: [], sealed: [removed], sealedOrder: order))
    }

    private func sealedName(_ entry: SealedEntry) -> String { sealedProduct(entry)?.name ?? "sealed product" }

    /// The catalog row behind a sealed entry, or nil when this catalog doesn't carry it (an older
    /// artifact, or a product that has since left the feed). Callers show the raw id rather than
    /// dropping the row — you still own the box.
    func sealedProduct(_ entry: SealedEntry) -> SealedProduct? { sealedProducts[entry.productId] }

    // MARK: Trade list

    /// Cards you hold more than one physical copy of. Marking is explicit by design, but an
    /// explicit-only feature opens on a blank screen forever — this is what the empty trade list
    /// offers to flag for you.
    var duplicateCardIds: Set<String> {
        var qtyByCard: [String: Int] = [:]
        for entry in entries { qtyByCard[entry.cardId, default: 0] += entry.qty }
        return Set(qtyByCard.filter { $0.value > 1 }.keys)
    }

    func setForTrade(_ entry: CollectionEntry, _ on: Bool) async {
        var updated = entry
        updated.forTrade = on ? true : nil   // nil, not false — keeps untouched entries clean
        await saveEntry(updated)
    }

    /// Flag every copy of every card you hold more than once — as INDIVIDUAL rows, in one write.
    ///
    /// A ×4 row becomes four ×1 rows, because trading is a per-copy decision: you keep the sharp
    /// one and trade the other three, and each may be in a different condition. Flagging the stack
    /// as a unit couldn't express that. Any money recorded on the row is a total (the form says
    /// "Price paid — total"), so it divides across the copies and the cost basis survives the
    /// split.
    func flagDuplicatesForTrade() async {
        let duplicates = duplicateCardIds
        var updated: [CollectionEntry] = []
        for entry in entries where duplicates.contains(entry.cardId) {
            guard entry.qty > 1 else {
                if !entry.isForTrade {
                    var one = entry
                    one.forTrade = true
                    updated.append(one)
                }
                continue
            }
            let share = { (total: Double?) in total.map { $0 / Double(entry.qty) } }
            for copy in 0..<entry.qty {
                var one = entry
                // The first copy keeps the original row's id, so an undo or a backup that
                // references it still resolves; the rest are new rows.
                one.id = copy == 0 ? entry.id : UUID().uuidString
                one.qty = 1
                one.forTrade = true
                one.pricePaid = share(entry.pricePaid)
                one.gradingFeeUsd = share(entry.gradingFeeUsd)
                updated.append(one)
            }
        }
        guard !updated.isEmpty else { return }
        await write("update your trade list") {
            try await repository.applyEntryEdits(updated: updated, deletedIds: [])
        }
    }

    /// Commit a scanned draft into the owned collection. Returns false on write failure so the
    /// caller can keep the draft in staging and let the user retry. `.tin` = ungrouped (groupId "").
    func commitScan(_ draft: ScanDraft, to destination: RouteDestination,
                    pricePaid: Double? = nil, acquiredAt: Date? = nil, acquiredFrom: String? = nil,
                    openedFrom: String? = nil, currency: Currency = .usd) async -> Bool {
        let groupId: String
        switch destination {
        // The rules every other way in follows: nothing is filed behind a smart divider, which
        // picks its own members, and a deck box stops at 60.
        case .group(let id):
            guard deckFullMessage(adding: draft.qty, to: id) == nil else { return false }
            groupId = isSmart(id) ? "" : id
        case .tin: groupId = ""
        case .newGroup(let name):
            let id = await createGroup(name: name)
            guard !id.isEmpty else { return false }
            groupId = id
        }
        let entryId = UUID().uuidString
        var entry = draft.entry(id: entryId, groupId: groupId, addedAt: Date())
        entry.pricePaid = pricePaid
        entry.acquiredAt = acquiredAt
        entry.acquiredFrom = acquiredFrom
        entry.photos = adoptedPlate(draft, entryId: entryId)
        entry.openedFrom = openedFrom
        // `pricePaid` is in `currency` (a pull's share of a euro box is euros); dollars and a copy
        // with no amount write nothing.
        entry.currency = pricePaid == nil ? nil : currency.stored
        entry.place = homePlace(behind: groupId)
        // Same merge rule as every other add path, but this one keeps its own error handling:
        // the review screen re-presents the failure and keeps the draft, so `write`'s global
        // alert would double up on it.
        do {
            let rowId = try await addOrIncrement(entry)
            onAcquired?(AcquiredCopy(entryId: rowId, cardId: entry.cardId, count: entry.qty))
        } catch { return false }
        return true
    }

    /// Files a whole tray in one place (#199 — "I have to one-by-one put them in a divider").
    /// A `.newGroup` destination is created ONCE and every draft lands in it; routing each draft
    /// through `commitScan` would mint a divider per card. Returns the ids actually filed, so the
    /// caller removes only those from the tray and a partial failure keeps the rest for a retry.
    ///
    /// A deck box without room for the whole tray takes none of it, as "Move to…" does. Asked once
    /// for all of them, because `entries` may not have caught up between two writes.
    func commitScans(_ drafts: [ScanDraft], to destination: RouteDestination) async -> Set<String> {
        let resolved: RouteDestination
        if case .newGroup(let name) = destination {
            let id = await createGroup(name: name)
            guard !id.isEmpty else { return [] }
            resolved = .group(id)
        } else {
            resolved = destination
        }
        if case .group(let id) = resolved,
           deckFullMessage(adding: drafts.reduce(0) { $0 + $1.qty }, to: id) != nil { return [] }
        var filed = Set<String>()
        for draft in drafts {
            if await commitScan(draft, to: resolved) { filed.insert(draft.id) }
        }
        return filed
    }

    /// Copies a measured draft's scan plate into the entry's own photo store, so the picture the
    /// ratios were placed on survives filing.
    ///
    /// The tray deletes a draft's plate the moment the draft goes (`ScanStagingStore.remove`), and
    /// the review screen removes the draft as soon as this commit succeeds — so without a copy
    /// here, filing a card measured in the tray left the ratios behind on a picture nobody could
    /// see and the lines could never be re-placed on. `EntryCenteringSection` reads exactly this
    /// slot to offer "Adjust the lines".
    ///
    /// Nil unless the draft was actually measured: an unmeasured draft must stay byte-identical to
    /// what it was before centring existed, which is the same rule `EntryFormView` follows.
    private func adoptedPlate(_ draft: ScanDraft, entryId: String) -> EntryPhotos? {
        guard draft.centering != nil, let name = draft.plateFile,
              let plate = UIImage(contentsOfFile: stagingPlatesDir.appendingPathComponent(name).path),
              let file = try? photoStore.save(plate, entryId: entryId)
        else { return nil }
        return EntryPhotos(centering: file)
    }
}

struct TinAllCardsRoute: Hashable {}

/// cardId → searchable text ("name · set name · set id · number"), filled lazily while
/// filtering so a search over 800 entries doesn't re-query the catalog per keystroke.
/// A reference type so filling it during body evaluation isn't a state mutation.
/// Shared by CollectionView and GroupDetailView; cleared on catalog swap.
final class CardSearchIndex {
    private var haystacks: [String: String] = [:]
    private var names: [String: String] = [:]
    /// cardId → record, including misses (a `nil` value is a cached "not in this catalog", so a
    /// missing card isn't re-queried on every pass). Double-optional subscript is deliberate.
    private var cards: [String: CardRecord?] = [:]
    /// setId → release date ("yyyy-MM-dd"), misses cached the same way. Set-order sorting asks
    /// for it inside a comparator, which runs n log n times.
    private var releaseDates: [String: String?] = [:]

    /// The catalog record for a card, cached. `CollectionView.riffleCards` spreads up to seven
    /// cards per divider and re-ran this query for every one of them on every body pass — ~280
    /// SQLite reads to draw a 40-divider tin.
    func card(id cardId: String, store: CatalogStore) -> CardRecord? {
        if let cached = cards[cardId] { return cached }
        let record = try? store.card(id: cardId)
        cards[cardId] = record
        return record
    }

    func releaseDate(setId: String, store: CatalogStore) -> String? {
        if let cached = releaseDates[setId] { return cached }
        let date = (try? store.set(id: setId))?.releaseDate
        releaseDates[setId] = date
        return date
    }

    func name(for entry: CollectionEntry, store: CatalogStore) -> String {
        if let cached = names[entry.cardId] { return cached }
        let name = card(id: entry.cardId, store: store)?.name ?? entry.cardId
        names[entry.cardId] = name
        return name
    }

    /// Every query token must appear somewhere in the haystack, so "151", "swsh7 215",
    /// and "brilliant stars charizard" all land. The copy's own tags count too, joined here rather
    /// than cached: the cache is per card, and two copies of one card can be tagged differently.
    /// A token may also be the card's name in another language ("glurak 4"), whichever language
    /// the copy itself is in.
    func matches(_ entry: CollectionEntry, query: String, store: CatalogStore,
                 names: TranslatedNameIndex = .bundled) -> Bool {
        let hay = haystack(for: entry, store: store)
        let tags = entry.tagNames
        return Self.tokenMatch(haystack: tags.isEmpty ? hay : ([hay] + tags).joined(separator: " "), query: query) {
            names.card(entry.cardId, has: $0)
        }
    }

    static func tokenMatch(haystack: String, query: String,
                           orElse: (String) -> Bool = { _ in false }) -> Bool {
        query.split(whereSeparator: \.isWhitespace)
            .allSatisfy { haystack.localizedCaseInsensitiveContains($0) || orElse(String($0)) }
    }

    private func haystack(for entry: CollectionEntry, store: CatalogStore) -> String {
        if let cached = haystacks[entry.cardId] { return cached }
        var parts = [entry.cardId]
        if let card = card(id: entry.cardId, store: store) {
            parts.append(contentsOf: [card.name, card.setId, card.number])
            if let set = try? store.set(id: card.setId) { parts.append(set.name) }
        }
        let hay = parts.joined(separator: " ")
        haystacks[entry.cardId] = hay
        return hay
    }

    func clear() {
        haystacks.removeAll()
        names.removeAll()
        cards.removeAll()
        releaseDates.removeAll()
    }
}

/// Route to a group's swipeable pager. nil groupId = the whole tin ("Everything").
struct TinPagerRoute: Hashable { let groupId: String? }

extension EnvironmentValues {
    /// Opens the swipe deck of one divider, or of the whole tin for nil, as a route on the stack.
    /// Presented with `navigationDestination(isPresented:)` instead, a card opened from the deck
    /// landed underneath it, and only showed once you went back.
    @Entry var flipThroughCards: ((String?) -> Void)? = nil
}

/// Muted index-card tones for everything the tin holds. Which one a thing has when nobody picked it
/// is `TinColors`; `TinColors.names` names them in this order.
enum DividerPalette {
    static let colors: [Color] = [
        Color(red: 0.91, green: 0.84, blue: 0.64),  // manila
        Color(red: 0.66, green: 0.78, blue: 0.88),  // sky
        Color(red: 0.71, green: 0.79, blue: 0.66),  // sage
        Color(red: 0.85, green: 0.65, blue: 0.60),  // clay
        Color(red: 0.73, green: 0.64, blue: 0.79),  // plum
        Color(red: 0.85, green: 0.80, blue: 0.71),  // sand
        Color(red: 0.58, green: 0.77, blue: 0.75),  // teal
        Color(red: 0.86, green: 0.67, blue: 0.75),  // rose
        Color(red: 0.95, green: 0.74, blue: 0.50),  // apricot
        Color(red: 0.55, green: 0.64, blue: 0.82),  // denim
        Color(red: 0.66, green: 0.70, blue: 0.40),  // moss
        Color(red: 0.74, green: 0.62, blue: 0.52),  // cocoa
    ]
    /// Steel tone for the "Everything" stack — the tin itself, not a paper divider.
    static let steel = Color(red: 0.72, green: 0.74, blue: 0.77)

    /// For something that isn't in the tin, like a shared binder being looked at.
    static func color(for id: String) -> Color { colors[TinColors.own(id)] }

    static func color(_ tint: Int?, for id: String) -> Color {
        guard let tint, colors.indices.contains(tint) else { return color(for: id) }
        return colors[tint]
    }
}

extension Tinted {
    /// The color it is drawn in. What `CollectionModel` hands out always has one (`TinColors.filled`).
    var paper: Color { DividerPalette.color(tint, for: id) }
}

/// The Collection tab: your newest cards, what the tin is worth, the screens beside it, then the
/// dividers two by two (`TinLayout.cards`), or the week's news before the dividers (`.news`).
/// Binders, display cases and deck boxes stand under the dividers. What isn't used isn't shown.
/// Hold a divider for its menu, or hold and drag to move it (`DividerStack`), or tap Reorder and pull
/// them by their handles; the arrows button opens `ArrangeDividersSheet`, the same in a plain list.
///
/// A ScrollView, not a List: a List lifts its whole row for a context menu, so holding one of two
/// dividers side by side lit up both (Tomas, 2026-12-31, on build 67). Search results are still a
/// List, for their swipe actions.
struct CollectionView: View {
    /// Where the empty-tin call-to-action routes; the host (MainTabView) switches tabs.
    /// `importCSV` is not a tab — it opens Settings with the file picker already up. It rides on
    /// this enum anyway because the host is the only thing that can present Settings, and inventing
    /// a second callback for one case would be two ways to say "leave this screen".
    enum GetStartedTab { case scan, search, browse, importCSV }

    @Bindable var model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    var onGetStarted: ((GetStartedTab) -> Void)? = nil
    /// Scanner pack already installed — flips the empty-tin CTA from "set up" to "scan".
    var scannerReady = false
    /// The pack itself, for the trade screen: reading a stranger's card onto the table is the one
    /// place outside the Scan tab that needs a live viewfinder, and typing a name you can't see
    /// across a table was the alternative.
    var pack: ScannerPackModel? = nil
    /// Hands the current query to the catalog-wide Search tab. Without it, searching your tin for
    /// something you don't own dead-ended in a note pointing at another tab — the app admitting a
    /// seam instead of crossing it.
    var onSearchCatalog: ((String) -> Void)? = nil
    /// The sets being collected — drives the Wanted screen's Sets segment.
    var goals: SetGoalsModel? = nil
    /// Pushes a stack's flip-through deck (nil = the whole tin). VoiceOver's custom-action
    /// mirror of the context menu's "Flip through cards" — actions can't tap the invisible
    /// NavigationLinks. (Row activation itself opens the list-first landing.)
    var openPager: ((String?) -> Void)? = nil
    /// Goes to a screen from a tile, a divider or a card on this one. See `TinRoute`.
    var open: (TinRoute) -> Void = { _ in }
    /// The scan tray a trade's incoming cards land in. nil disables executing a trade rather
    /// than silently dropping the cards.
    var staging: ScanStagingStore? = nil
    /// Written before a trade mutates anything — the one destructive action on these screens.
    var backup: BackupService? = nil
    /// Lands the user on the tray after a trade, so filing what they just took is the obvious
    /// next step rather than something they discover later.
    var onExecutedTrade: (() -> Void)? = nil
    /// Where a scanned label goes. Routed through the host (and so through `AppModel.openCard`)
    /// rather than pushed straight onto the path, so scanning a sticker in-app and scanning the
    /// SAME sticker with the system Camera cannot end up behaving differently.
    var onOpenLabel: ((LabelPayload) -> Void)? = nil
    /// Opens the settings sheet, which the host owns.
    ///
    /// The gear used to be a SECOND `.toolbar` applied by `RootView` over this view. On iPadOS 18
    /// that combination silently dropped it: the trailing items collapsed into a system overflow
    /// and the separately-declared item never made it in, so Settings — and with it export,
    /// import and backup restore — was unreachable on iPad (reported 2026-07-27). One toolbar,
    /// one set of explicit placements, no merge to get wrong.
    var onOpenSettings: (() -> Void)? = nil
    @State private var newGroupName = ""
    @State private var showingNewGroup = false
    @State private var renamingGroup: CardGroup?
    @AppStorage(TinLayout.storageKey) private var layout = TinLayout.cards
    /// This week's cheaper wishlist cards, loaded only while News first is on.
    @State private var drops: [TinDropItem] = []
    @State private var printRequest: PrintSheetRequest?
    /// Label printing is owned by the app, not this screen — see `AppModel.labelRequest`.
    @Environment(AppModel.self) private var app: AppModel?
    /// ⚠️ The label scanner is the app's THIRD AVCaptureSession and it opens from HERE precisely
    /// because the Tin has no camera running — see QRScannerView's header.
    @State private var showingLabelScanner = false
    @State private var labelScanError: String?
    @State private var showingReport = false
    @State private var showingPlaces = false
    @State private var showingStories = false
    @State private var dividerSettings: DividerSettingsRequest?
    @State private var binderFill: BinderFillRequest?
    @State private var showingGrading = false
    @State private var tinSheet: TinSheet?
    /// A binder or display case being edited, or about to be deleted, from its shelf.
    @State private var editingPlace: Place?
    @State private var deletingPlace: Place?
    /// What was tapped, so its screen grows out of it. See `TinZoom`.
    @State private var zoom = TinZoom()
    /// The dividers have handles out, to be pulled into another order.
    @State private var arranging = false
    @State private var carry = DividerCarry()
    @Namespace private var zoomSpace
    @State private var deletingGroup: CardGroup?
    @State private var searchText = ""
    @State private var editingEntry: CollectionEntry?
    @State private var editingSealed: SealedEntry?
    @Environment(\.hidesPrices) private var hidesPrices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchIndex = CardSearchIndex()

    /// Sheets that make something new or arrange what's there. One at a time, so one `.sheet`.
    private enum TinSheet: String, Identifiable {
        case deck, binder, displayCase, importBinder, arrange
        var id: String { rawValue }
    }

    var body: some View {
        landing
        .searchable(text: $searchText, prompt: "Search by name, set, or number")
        .printSheetFlow($printRequest)
        .collectionReportFlow(isActive: $showingReport, collection: model, store: store)
        .fullScreenCover(isPresented: $showingLabelScanner) { labelScannerCover }
        .navigationTitle("The Tin")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.dividers.count) { if model.dividers.count < 2 { arranging = false } }
        .onChange(of: searchText) { arranging = false }
        // ONE toolbar for this screen, every item explicitly placed. Items used to arrive from two
        // separate `.toolbar` modifiers — these, plus a gear applied by `RootView` — and on
        // iPadOS 18 the gear was dropped rather than collapsed, stranding Settings.
        .toolbar {
            if arranging {
                // Up here too: in a tall tin the one by the title scrolls away.
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { setArranging(false) }.fontWeight(.semibold) }
            } else if !model.dividers.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { tinSheet = .arrange } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("Arrange dividers")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // Settings lives HERE, not only on the gear below.
                    //
                    // On iPadOS 18 a third trailing item is silently dropped — not collapsed into
                    // the overflow, dropped — so the gear never rendered and Settings (and with it
                    // export, import and backup restore) was unreachable on iPad entirely.
                    // Consolidating into one toolbar with explicit placements did NOT fix it;
                    // this is the second attempt, and it takes the route that cannot fail: menu
                    // contents are never subject to toolbar overflow. The gear stays for iPhone,
                    // where it renders fine and is the more discoverable affordance.
                    if let onOpenSettings {
                        Button(action: onOpenSettings) {
                            Label("Settings", systemImage: "gearshape")
                        }
                    }
                    layoutPicker
                    Menu { newMenuItems } label: { Label("New", systemImage: "plus") }
                    // The screens whose tile is hidden because nothing is in them yet.
                    ForEach(doors.hidden) { door in
                        Button { zoom.route = nil; open(.door(door)) } label: { Label(door.title, systemImage: door.systemImage) }
                    }
                    Button { showingPlaces = true }
                        label: { Label("Places", systemImage: "books.vertical") }
                    Button { showingGrading = true }
                        label: { Label("Grading tracker", systemImage: "shippingbox") }
                    Button { showingStories = true }
                        label: { Label("Card stories", systemImage: "book") }
                    Button { showingReport = true }
                        label: { Label("Collection report (PDF)", systemImage: "doc.text") }
                        .disabled(model.entries.isEmpty)
                    // Both label actions live in this menu rather than as their own toolbar items:
                    // the comment above is not hypothetical — a third trailing item is DROPPED on
                    // iPadOS 18, and menu contents are never subject to toolbar overflow.
                    Button { labelScanError = nil; showingLabelScanner = true }
                        label: { Label("Scan a label", systemImage: "qrcode.viewfinder") }
                    Button { app?.labelRequest = LabelPrintRequest(title: "The Tin", entries: model.entries) }
                        label: { Label("Print labels", systemImage: "qrcode") }
                        .disabled(model.entries.isEmpty)
                } label: {
                    // A Label, not a bare Image: when iPadOS folds this into its overflow menu it
                    // renders the label as TEXT, and an image-only label became a blank row you
                    // had to tap on faith to find the report underneath.
                    Label("More", systemImage: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
            if let onOpenSettings {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onOpenSettings) { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .alert("New divider", isPresented: $showingNewGroup) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                let name = newGroupName.trimmingCharacters(in: .whitespaces)
                newGroupName = ""
                guard !name.isEmpty else { return }
                Task { await model.createGroup(name: name) }
            }
            Button("Cancel", role: .cancel) { newGroupName = "" }
        }
        .dividerAlerts(model: model, renaming: $renamingGroup, deleting: $deletingGroup)
        .navigationDestination(for: TinPagerRoute.self) { route in
            GroupPagerView(model: model, store: store, groupId: route.groupId)
        }
        .navigationDestination(for: PortfolioRoute.self) { route in
            PortfolioView(model: model, groupId: route.groupId)
                .tinZoomDestination(.portfolio, zoom, in: zoomSpace)
        }
        .navigationDestination(for: String.self) { groupId in
            DividerScreen(model: model, store: store, startId: groupId, onGetStarted: onGetStarted,
                          zoom: zoom, zoomSpace: zoomSpace)
                .environment(\.flipThroughCards, openPager)
        }
        // The three screens below keep their numbers in collecting mode (#198): a target price is
        // meaningless without the market beside it, and trading is a conversation about value.
        .navigationDestination(for: WantedRoute.self) { route in
            if let wants {
                WantedView(store: store, wants: wants, collection: model, goals: goals,
                           initialScope: route.scope)
                    .keepsPrices()
                    .tinZoomDestination(.door(.wishlist), zoom, in: zoomSpace)
            }
        }
        .navigationDestination(for: WatchingRoute.self) { _ in
            if let wants {
                WatchingView(store: store, wants: wants)
                    .tinZoomDestination(.door(.watching), zoom, in: zoomSpace)
            }
        }
        .navigationDestination(for: TradeRoute.self) { _ in
            TradeListView(model: model, store: store).keepsPrices()
                .tinZoomDestination(.door(.forTrade), zoom, in: zoomSpace)
        }
        .navigationDestination(for: SharedWantListRoute.self) { route in
            SharedWantListView(payload: route.payload, store: store, collection: model)
        }
        .navigationDestination(for: TradeMatchRoute.self) { route in
            TradeMatchView(route: route, store: store, collection: model, wants: wants).keepsPrices()
        }
        .navigationDestination(for: TradeSessionRoute.self) { route in
            TradeSessionView(model: model, store: store, wants: wants, staging: staging,
                             backup: backup, offer: route.offer, seedYours: route.yours, pack: pack,
                             onExecuted: onExecutedTrade)
                .keepsPrices()
        }
        .navigationDestination(isPresented: $showingPlaces) { PlacesView(model: model, store: store, wants: wants) }
        .navigationDestination(for: BinderRoute.self) { route in
            PlaceScreen(model: model, store: store, wants: wants, placeId: route.id)
                .tinZoomDestination(.binder(route.id), zoom, in: zoomSpace)
        }
        .navigationDestination(for: SharedBinderRoute.self) { route in
            SharedBinderView(list: route.list, model: model, store: store)
        }
        .navigationDestination(isPresented: $showingStories) { YearRecapView(model: model, store: store) }
        .sheet(item: $binderFill) { req in
            BinderFillSheet(model: model, store: store, group: req.group)
        }
        .sheet(item: $dividerSettings) { req in
            NavigationStack { DividerSettingsSheet(model: model, store: store, group: req.group) }
        }
        .sheet(item: $tinSheet) { sheetContent($0) }
        .modifier(PlaceShelfSheets(model: model, store: store, editing: $editingPlace, deleting: $deletingPlace))
        .task(id: dropsKey) {
            if let key = dropsKey { drops = await TinDropItem.load(wishlist: key.wishlist, store: store) }
            else { drops = [] }
        }
        .navigationDestination(for: DeckListRoute.self) { route in
            DeckListView(model: model, store: store, wants: wants, deckId: route.deckId)
        }
        .navigationDestination(isPresented: $showingGrading) { GradingTrackerView(model: model, store: store) }
        .navigationDestination(for: TinAllCardsRoute.self) { _ in
            GroupDetailView(model: model, group: nil, store: store, onGetStarted: onGetStarted)
                .tinZoomDestination(.everything, zoom, in: zoomSpace)
        }
        .sheet(item: $editingEntry) { entry in
            if let card = try? store.card(id: entry.cardId) {
                NavigationStack {
                    EntryFormView(card: card, groups: model.groups, existing: entry,
                                  variants: model.variantsByCard[entry.cardId] ?? [],
                                  conditions: model.conditionsByCard[entry.cardId] ?? [],
                                  matrix: model.matrixByCard[entry.cardId] ?? [],
                                  price: model.prices[entry.cardId],
                                  onDelete: { await model.deleteEntry(id: $0.id) }) { updated in
                        await model.saveEntry(updated)
                    }
                }
            }
        }
        .sheet(item: $editingSealed) { entry in
            if let product = model.sealedProduct(entry) {
                NavigationStack {
                    SealedEntryFormView(product: product, existing: entry) {
                        await model.editSealed($0)
                    }
                }
            }
        }
        .navigationDestination(for: CardID.self) { cardID in
            if let card = try? store.card(id: cardID.raw) {
                CardDetailView(model: CardDetailModel(store: store, card: card, history: CatalogPriceHistory(store: store)),
                               store: store, collection: model, wants: wants,
                               highlight: cardID.highlight)
                    .cardPageZoom(cardID.zoom)
            }
        }
        .onChange(of: model.catalogGeneration) { searchIndex.clear() }
    }

    /// Broken out of `body` — and `handleScannedCode` broken out of THIS — for the reason this
    /// file already documents twice: inline, the multi-statement scanner closure inside the
    /// modifier chain sent the type checker away for twenty minutes and never came back.
    private var labelScannerCover: some View {
        NavigationStack {
            QRScannerView(onCode: handleScannedCode)
                .replacedWhenCameraIsOff()
                .ignoresSafeArea()
                // CENTRED, not bottom-aligned. Against a live camera feed a small capsule at the
                // bottom edge reads as chrome and is easy to miss entirely — on the iPad it was
                // never noticed at all (device test, step 8). The middle of the viewfinder is
                // where the user is already looking, because that is where they are aiming.
                // Clears itself, so a stale "that isn't a Tin label" can't sit over a later
                // successful aim. Keyed on the message: a second failure restarts the countdown.
                .scanErrorBanner($labelScanError)
                .navigationTitle("Scan a label")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { showingLabelScanner = false }
                    }
                }
        }
    }

    /// Returns true to stop scanning. A QR that isn't one of our labels returns FALSE so the
    /// viewfinder keeps running — pointing at a random sticker must not dead-end the camera.
    private func handleScannedCode(_ code: String) -> Bool {
        guard let url = URL(string: code), let payload = LabelPayload.parse(url) else {
            withAnimation { labelScanError = "That isn't a Tin label." }
            return false
        }
        showingLabelScanner = false
        onOpenLabel?(payload)
        return true
    }

    // MARK: The two layouts

    /// The tab itself, with the search results laid over it. Over, not instead: the field keeps its
    /// keyboard and the tab is where you left it when the search is cleared.
    private var landing: some View {
        let searching = !searchText.isEmpty
        return ScrollView {
            LazyVStack(spacing: 0) {
                if model.catalogUnavailable { catalogNotice.tinRow() }
                if model.isAwaitingFirstLoad {
                    loadingRows
                } else if model.entries.isEmpty {
                    emptyRows
                } else if layout == .news {
                    newsRows
                } else {
                    cardsRows
                }
            }
            .padding(.vertical, 6)
        }
        .landsDividers(carry)
        .cardZoomSpace()
        .environment(\.tinZoomNamespace, zoomSpace)
        .onAppear { zoom.route = nil }   // back from a screen: the next one may be opened by a link
        .accessibilityHidden(searching)
        .overlay {
            if searching { List { searchResults }.listStyle(.plain) }
        }
    }

    /// Opens a screen out of the thing that was tapped.
    private func go(_ route: TinRoute) {
        zoom.route = route
        open(route)
    }

    private var doors: TinDoors {
        // One number for both kinds of wanting: sets you're completing and single cards.
        TinDoors(wishlist: (wants?.wanted.count ?? 0) + (goals?.setIds.count ?? 0),
                 wishlistCards: wants?.wanted.count ?? 0,
                 forTrade: model.tradeEntries.count,
                 hidesPrices: hidesPrices)
    }

    /// Cards first: what you own leads, its worth is the line under it, and the four or so screens
    /// beside it come before the dividers so none of them is ever below a long list.
    @ViewBuilder private var cardsRows: some View {
        spreadRow(model.allOwnedEntries, slots: 5, fraction: 0.27)
        totalHeader(showsEverything: true).tinRow()
        doorRows
        dividersTitle.tinRow()
        dividerRows()
        underDividers
    }

    /// News first: what changed this week, then the same tin. With nothing to report, or prices
    /// hidden, the week's sections are simply absent: the newest cards and the dividers take their
    /// place, so a quiet week is a short screen and never an empty one.
    @ViewBuilder private var newsRows: some View {
        let moves = hidesPrices ? [] : TinNews.moves(model.weekMoves)
        let drops = hidesPrices ? [] : self.drops
        let added = TinNews.added(model.entries)
        totalHeader(showsEverything: false, addedThisWeek: added.cardCount).tinRow()
        if !moves.isEmpty {
            TinSectionTitle(title: "Moved this week") { Button("Movers") { open(.movers) }.buttonStyle(.borderless) }
                .tinRow()
            TinMovesRow(rows: moves, card: { searchIndex.card(id: $0, store: store) })
                .tinRow()
        }
        if !drops.isEmpty {
            TinSectionTitle(title: "Wishlist drops") {
                Button("Watching") { go(.door(.watching)) }.buttonStyle(.borderless)
            }
            .tinRow()
            TinDropsRow(items: drops).tinRow()
        }
        TinSectionTitle(title: added.isEmpty ? "Newest cards" : "Added this week") { everythingButton }.tinRow()
        spreadRow(added.isEmpty ? model.allOwnedEntries : added, slots: 6, fraction: 0.18)
        dividersTitle.tinRow()
        dividerRows(compact: !(moves.isEmpty && drops.isEmpty))
        underDividers
        doorRows
    }

    /// NOT `emptyTin`: until the stream delivers we don't know the tin is empty, and telling
    /// someone who owns cards that they own none reads as data loss. These are the shapes of what
    /// lands here, so little jumps.
    @ViewBuilder private var loadingRows: some View {
        if layout == .cards {
            CardSpread(slots: 5) {
                ForEach(0..<5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary).zIndex(Double(-i))
                }
            }
            .accessibilityHidden(true)
            .tinRow()
        }
        totalHeader(showsEverything: false).tinRow()
            .redacted(reason: .placeholder)
            .disabled(true) // it's a placeholder figure — don't let it open Portfolio
            .accessibilityHidden(true)
    }

    /// A first-run tin has nothing to total, spread, or file — so the screen's job is to say what a
    /// tin is and offer the ways to fill it. Dividers still show if any exist (deleting the
    /// last card mustn't strand them), and so do decks, sealed and doors with something in them: a
    /// tin holding only sealed products owns no CARDS, but it isn't empty, and a binder can be
    /// planned before the first card is in the tin.
    @ViewBuilder private var emptyRows: some View {
        emptyTin.tinRow()
        dividerRows()
        underDividers
        doorRows
    }

    // MARK: Pieces

    /// Everything else you keep cards in, each kind on its own shelf and only once there is one.
    @ViewBuilder private var underDividers: some View {
        placeShelf("Binders", model.places.binders, new: .binder)
        placeShelf("Display cases", model.places.displayCases, new: .displayCase)
        deckSection
        sealedSection
    }

    @ViewBuilder private func placeShelf(_ title: String, _ places: [Place], new sheet: TinSheet) -> some View {
        if !places.isEmpty {
            PlaceShelf(title: title, places: places, model: model, store: store,
                       open: { go(.binder($0)) }, new: { tinSheet = sheet },
                       editing: $editingPlace, deleting: $deletingPlace)
                .tinRow()
        }
    }

    /// The newest cards, as wide as the screen. Opens Everything, which it is the front of.
    private func spreadRow(_ entries: [CollectionEntry], slots: Int, fraction: CGFloat) -> some View {
        Button { go(.everything) } label: {
            CardSpreadView(cards: riffleCards(entries, limit: slots), slots: slots, fraction: fraction)
                .contentShape(Rectangle())
        }
        .pressableTile()
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button { openPager?(nil) } label: { Label("Flip through cards", systemImage: "rectangle.stack") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your newest cards")
        .accessibilityHint("Shows every card in your tin")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Flip through cards") { openPager?(nil) }
        .tinZoomSource(.everything)
        .tinRow()
    }

    private var everythingButton: some View {
        Button { go(.everything) } label: {
            HStack(spacing: 4) {
                Text("Everything")
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            }
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .accessibilityHint("Shows every card in your tin")
    }

    /// The tin's one headline number: its value, or how many cards in collecting mode.
    private func totalHeader(showsEverything: Bool, addedThisWeek: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Side by side when it fits; a converted or two-currency total can be long, and so can
            // any total at a large type size.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    headline.fixedSize()
                    Spacer(minLength: 12)
                    if showsEverything { everythingButton.fixedSize() }
                }
                VStack(alignment: .leading, spacing: 4) {
                    headline
                    if showsEverything { everythingButton }
                }
            }
            if !hidesPrices && layout == .news { weekLine }
            Text(countLine).font(.footnote).foregroundStyle(.secondary)
            if hidesPrices {
                if addedThisWeek > 0 {
                    Text("\(addedThisWeek) added this week").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                ConversionNote(money: model.tinValue.total + model.sealedValue.total)
                if let asOf = model.priceAsOf { AsOfLabel(date: asOf) }
            }
        }
    }

    @ViewBuilder private var headline: some View {
        let v = model.tinValue
        if hidesPrices {
            // Collecting mode: what you have, not what it's worth — and no Portfolio link, which
            // is a value chart.
            Text("^[\(v.totalCards) card](inflect: true)")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .monospacedDigit()
                .animatedNumber(Double(v.totalCards))
        } else {
            // Sealed is added to the DISPLAYED total but deliberately not folded into `tinValue`
            // itself: forty-odd consumers of that number (GroupStats, the widget, per-divider totals,
            // set completion) all mean "cards", and quietly redefining it would change all of them.
            // This is the one place the two are shown as one figure — and it has to be, because
            // tapping it opens the Portfolio, which totals them together.
            let total = v.total + model.sealedValue.total
            let ctx = MoneyContext.current
            let fraction = MoneyFormat.compactFraction(total)
            Button { go(.portfolio) } label: {
                HStack(spacing: 4) {
                    Text(ctx.text(total, fraction: fraction))
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .animatedNumber(total.single?.value ?? 0)
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tin value, \(ctx.spoken(total, fraction: 0))")
            .accessibilityHint("Shows portfolio value history")
            .tinZoomSource(.portfolio, cornerRadius: 8)
        }
    }

    /// "317 cards · 311 priced · 3 sealed boxes". Coverage is always stated: a total that silently
    /// covers less than it seems to is worse than a gap.
    private var countLine: String {
        let v = model.tinValue, boxes = model.sealedValue.boxes
        var parts = hidesPrices ? ["in your tin"]
            : ["\(v.totalCards) \(v.totalCards == 1 ? "card" : "cards")", "\(v.pricedCards) priced"]
        if boxes > 0 { parts.append("\(boxes) sealed \(boxes == 1 ? "box" : "boxes")") }
        return parts.joined(separator: " · ")
    }

    /// What the week did to the total, or nothing when the catalog carries no change for it: no
    /// data is not the same as no change (Movers makes the same distinction).
    @ViewBuilder private var weekLine: some View {
        let week = model.weekMoves
        if week.cardsWithData > 0 {
            if abs(week.totalImpact) < TinNews.minimumMove {
                Text("No change this week").font(.footnote).foregroundStyle(.secondary)
            } else {
                let up = week.totalImpact > 0
                let amount = MoneyContext.current.usd(abs(week.totalImpact)) ?? .zero
                Label("\(MoneyContext.current.text(amount, fraction: 0)) this week",
                      systemImage: up ? "arrow.up" : "arrow.down")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(up ? Color.statusPositive : Color.statusNegative)
                    .accessibilityLabel("\(up ? "Up" : "Down") \(MoneyContext.current.spoken(amount, fraction: 0)) this week")
            }
        }
    }

    // Watching sits among the doors because it is about the same cards as Wishlist — the wishlist
    // is the list, this is the news. No count on it, deliberately: the screen behind it shows hunts,
    // wishlist drops and grail trends, three subsets that change on their own. Any single number is
    // either wrong or just repeats Wishlist's. It shipped briefly with `wants.wanted.count`, which
    // read as 72 beside Wishlist's 74 (Wishlist also counts set goals) and meant nothing to anyone.
    // The dot carries "there's something new here", the only thing it needs to say.
    @ViewBuilder private var doorRows: some View {
        let doors = self.doors
        let rows = TinDoors.rows(doors.shown, largeType: dynamicTypeSize.isAccessibilitySize)
        ForEach(rows, id: \.first) { row in
            HStack(alignment: .top, spacing: 8) {
                ForEach(row) { door in
                    Button { go(.door(door)) } label: {
                        if door == .watching, let wants {
                            WatchingDoorTile(wishlist: wants.entries, catalog: model.catalogGeneration, store: store)
                        } else {
                            TinDoorTile(door: door, count: doors.count(door))
                        }
                    }
                    .pressableTile()
                    .tinZoomSource(.door(door))
                }
            }
            .tinRow()
        }
        if doors.shown.contains(.watching) { TipView(WatchingTip()).tinRow() }
    }

    /// Always there, with or without a divider: its "New" is where the first of everything is made.
    private var dividersTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            TinSectionTitle(title: "Dividers") {
                // Words, unless the type is too large for both.
                ViewThatFits(in: .horizontal) {
                    dividerButtons.labelStyle(.titleAndIcon)
                    dividerButtons.labelStyle(.iconOnly)
                }
            }
            if arranging {
                Text("Pull a divider up or down by its handle.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.dividers.isEmpty {
                Text("File your cards behind dividers, or start a deck box, a binder or a display case.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var dividerButtons: some View {
        HStack(spacing: 18) {
            if arranging {
                Button("Done") { setArranging(false) }.fontWeight(.semibold)
            } else {
                if model.dividers.count > 1 {
                    Button { setArranging(true) } label: { Label("Reorder", systemImage: "line.3.horizontal") }
                        .accessibilityLabel("Reorder dividers")
                }
                Menu { newMenuItems } label: { Label("New", systemImage: "plus") }
                    .accessibilityLabel("Add a card, or a new divider, deck box, binder or display case")
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
    }

    private func setArranging(_ on: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { arranging = on }
    }

    @ViewBuilder private var newMenuItems: some View {
        // The picture says which way it goes: the camera once it's set up, otherwise by name.
        Button { onGetStarted?(scannerReady ? .scan : .search) }
            label: { Label("Add a card", systemImage: scannerReady ? "camera.viewfinder" : "magnifyingglass") }
        Divider()
        Button { showingNewGroup = true } label: { Label("New divider", systemImage: "folder.badge.plus") }
        Button { dividerSettings = DividerSettingsRequest(group: nil) }
            label: { Label("New smart divider", systemImage: "wand.and.stars") }
        Button { tinSheet = .deck }
            label: { Label("New deck box", systemImage: "rectangle.portrait.on.rectangle.portrait") }
        Button { tinSheet = .binder } label: { Label("New binder", systemImage: "book.closed") }
        Button { tinSheet = .displayCase } label: { Label("New display case", systemImage: icon(.display)) }
        Button { tinSheet = .importBinder }
            label: { Label("Binder from a list…", systemImage: "square.and.arrow.down") }
    }

    /// Cards first or news first. The same choice is in Settings.
    private var layoutPicker: some View {
        Picker(selection: $layout) {
            ForEach(TinLayout.allCases) { Text($0.label).tag($0) }
        } label: {
            Label("Layout", systemImage: "rectangle.3.group")
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder private func sheetContent(_ sheet: TinSheet) -> some View {
        switch sheet {
        case .deck: DeckEditSheet(model: model, store: store, deck: nil)
        case .binder: BinderEditSheet(model: model, store: store, binder: nil)
        case .displayCase: NavigationStack { PlaceEditor(model: model, place: nil, newKind: .display) }
        case .importBinder: BinderImportSheet(model: model, store: store)
        case .arrange: ArrangeDividersSheet(model: model)
        }
    }

    /// What the drops were worked out from; nil while nothing shows them.
    private struct DropsKey: Equatable {
        let wishlist: [String: WantEntry]
        let catalog: Int
    }
    private var dropsKey: DropsKey? {
        guard layout == .news, !hidesPrices, let wants else { return nil }
        return DropsKey(wishlist: wants.entries, catalog: model.catalogGeneration)
    }

    /// First run: say what a tin is, then the ways to put a card in one. The scanner option
    /// names its one-time download up front (it's ~half a gig) so tapping through isn't a
    /// surprise — and drops the download line once the pack is installed.
    private var emptyTin: some View {
        VStack(spacing: 16) {
            // `.largeTitle` + `.imageScale(.large)` lands at ~41 pt and GROWS; `.system(size: 44)`
            // pinned the glyph while the title under it tripled.
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle).imageScale(.large).foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Your tin is empty")
                    .font(.system(.title2, design: .serif).italic().weight(.semibold))
                Text("A tin holds the cards you own — what each one is worth today, and how that value moves. File them behind dividers however you like.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 14) {
                getStartedOption(
                    title: scannerReady ? "Scan a card" : "Set up the scanner",
                    caption: scannerReady
                        ? "Point your camera at a card and The Tin names it."
                        : "One-time download, then your camera names any card.",
                    prominent: true) { onGetStarted?(.scan) }
                getStartedOption(
                    title: "Search for a card",
                    caption: "Type a name or a number and add it by hand.",
                    prominent: false) { onGetStarted?(.search) }
                getStartedOption(
                    title: "Browse sets",
                    caption: "Pick a set and add the cards you have, many at once.",
                    prominent: false) { onGetStarted?(.browse) }
                // The option for everyone who did NOT start collecting today. The choices above
                // assume an empty collection and a card in your hand; someone arriving with 3,000
                // cards in another app or a spreadsheet had nothing here, and the importer that
                // would have taken them — multi-format, and it restores our own export's dividers —
                // was three levels down in Settings. Formats are named because the answer to "will
                // it take mine?" decides whether this is worth tapping.
                getStartedOption(
                    title: "Import a list",
                    caption: "Bring a collection in from a CSV — ours, or an export from another app.",
                    prominent: false) { onGetStarted?(.importCSV) }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28).padding(.horizontal, 8)
    }

    private func getStartedOption(title: String, caption: String, prominent: Bool,
                                  action: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .tint(prominent ? .accentColor : Color(.secondarySystemFill))
                .foregroundStyle(prominent ? Color.white : Color.primary)
            // The button's intrinsic width otherwise stretches the stack and truncates this
            // to one clipped line instead of wrapping.
            Text(caption)
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// The dividers, as tabs in an open tin. `compact` leaves out the card tops: under the week's
    /// news, names and values are what's wanted, and the tin takes half the room.
    @ViewBuilder private func dividerRows(compact: Bool = false) -> some View {
        let groups = model.dividers
        if !groups.isEmpty {
            OpenTin {
                DividerStack(groups: groups, arranging: arranging, carry: carry, reorder: { await model.reorderGroups(ids: $0) }) { group, behind, index in
                    // Without the card tops while they are being put in order, so more of them fit.
                    dividerStrip(group, behind: behind, index: index, compact: compact || arranging)
                }
            }
            .tinRow()
        }
    }

    private func dividerStrip(_ group: CardGroup, behind: CardGroup?, index: Int, compact: Bool) -> some View {
        let entries = newestFirst(group)
        return Button { go(.divider(group.id)) } label: {
            TinStrip(name: group.name, color: group.paper,
                     behind: behind?.paper, index: index,
                     cards: compact ? [] : riffleCards(entries, limit: 8), count: entries.cardCount,
                     value: model.groupValue(group.id).total, compact: compact, arranging: arranging)
        }
        .buttonStyle(TinStripStyle())
        .contentShape([.contextMenuPreview, .dragPreview], RoundedRectangle(cornerRadius: 8))
        .contextMenu { dividerMenu(group, entries) }
        .modifier(DividerAccessibility(actions: spokenActions(group, entries)))
        .dividerMoveActions(model: model, group: group)
        .tinZoomSource(.divider(group.id), cornerRadius: 8)
    }

    private func newestFirst(_ group: CardGroup) -> [CollectionEntry] {
        model.entries(in: group.id).sorted { $0.addedAt > $1.addedAt }
    }

    @ViewBuilder private func dividerMenu(_ group: CardGroup, _ entries: [CollectionEntry]) -> some View {
        Button { renamingGroup = group } label: { Label("Rename", systemImage: "pencil") }
        Button { dividerSettings = DividerSettingsRequest(group: group) }
            label: { Label(group.isSmart ? "Edit rule…" : "Divider settings…", systemImage: "slider.horizontal.3") }
        DividerMoveButtons(model: model, group: group)
        Button { binderFill = BinderFillRequest(group: group) }
            label: { Label("Put these cards in a binder…", systemImage: "book.closed") }
            .disabled(entries.isEmpty)
        Button { openPager?(group.id) } label: { Label("Flip through cards", systemImage: "rectangle.stack") }
        Button { printRequest = PrintSheet.tradeRequest(group: group, model: model, store: store) }
            label: { Label("Trade sheet…", systemImage: "printer") }
            .disabled(entries.isEmpty)
        Button { app?.labelRequest = LabelPrintRequest(title: group.name, entries: entries) }
            label: { Label("Print labels…", systemImage: "qrcode") }
            .disabled(entries.isEmpty)
        Button(role: .destructive) { deletingGroup = group }
            label: { Label("Delete divider", systemImage: "trash") }
    }

    /// A divider is one flattened VoiceOver element, so the menu needs explicit
    /// mirrors (activate = open, as sighted tap).
    private func spokenActions(_ group: CardGroup, _ entries: [CollectionEntry]) -> DividerAccessibility.Actions {
        .init(rename: { renamingGroup = group },
              flip: { openPager?(group.id) },
              tradeSheet: {
                  if !entries.isEmpty { printRequest = PrintSheet.tradeRequest(group: group, model: model, store: store) }
              },
              delete: { deletingGroup = group })
    }

    /// The distinct cards a row spreads, newest first. Reads through `searchIndex`'s card cache —
    /// this runs for every divider on every body pass, so uncached it was the single biggest
    /// source of SQLite traffic on the tin's landing screen.
    private func riffleCards(_ entries: [CollectionEntry], limit: Int) -> [CardRecord] {
        var seen = Set<String>()
        var out: [CardRecord] = []
        for e in entries where seen.insert(e.cardId).inserted {
            if let c = searchIndex.card(id: e.cardId, store: store) { out.append(c) }
            if out.count == limit { break }
        }
        return out
    }

    /// Honest degraded state when the catalog store can't be read: without it, names fall
    /// back to raw card ids and prices just vanish, which reads as data loss. Same visual
    /// pattern as PortfolioView's history notice.
    private var catalogNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Couldn't read the card catalog", systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.medium))
            Text("Card names and prices can't be shown right now — your tin itself is safe. Restart the app, or re-download the catalog in Settings.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    /// Deck boxes, as a row of boxes beside the dividers. Hidden until there is one, for the reason
    /// the sealed section below gives; the first is made from the More menu or a card's own screen.
    @ViewBuilder private var deckSection: some View {
        if !model.decks.isEmpty {
            DeckBoxRow(model: model, store: store, open: { go(.divider($0)) },
                       new: { tinSheet = .deck }).tinRow()
        }
    }

    /// Sealed products you own, as a section under the dividers.
    ///
    /// Hidden entirely when empty — an empty section advertising a feature you aren't using is
    /// noise, and sealed is a feature most collectors will never touch.
    @ViewBuilder private var sealedSection: some View {
        if !model.sealed.isEmpty {
            SealedSectionHeader(value: model.sealedValue).tinRow()
            ForEach(model.sealed) { entry in
                SealedRow(entry: entry, product: model.sealedProduct(entry))
                    .tinRow()
                    .contentShape(Rectangle())
                    .onTapGesture { editingSealed = entry }
                    // Hold-then-tap IS the confirmation, as reveal-then-tap is on the card rows.
                    .contextMenu {
                        Button { editingSealed = entry } label: { Label("Edit", systemImage: "pencil") }
                        Button(role: .destructive) { Task { await model.deleteSealed(id: entry.id) } }
                            label: { Label("Remove", systemImage: "trash") }
                    }
                    .accessibilityAction(named: "Edit") { editingSealed = entry }
                    .accessibilityAction(named: "Remove") {
                        Task { await model.deleteSealed(id: entry.id) }
                    }
            }
        }
    }

    /// Whole-tin search: "do I own this?" answered from the Tin root — a card-shop moment,
    /// so tap shows the card (art + price); editing is the deliberate second gesture
    /// (leading swipe / context menu). Rows carry the divider the copy lives behind.
    @ViewBuilder private var searchResults: some View {
        let matches = model.entries
            .filter { searchIndex.matches($0, query: searchText, store: store) }
            .sorted { $0.addedAt > $1.addedAt }
        if matches.isEmpty {
            ContentUnavailableView {
                Label("No matches for “\(searchText)” in your tin", systemImage: "magnifyingglass")
            } description: {
                Text("This searches the cards you own, by name, set, and number.")
            } actions: {
                if let onSearchCatalog {
                    Button("Search the whole catalog") { onSearchCatalog(searchText) }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            ForEach(matches) { entry in
                CardLink(copy: entry) {
                    CollectionEntryRow(
                        card: try? store.card(id: entry.cardId),
                        entry: entry,
                        dividerName: dividerName(entry),
                        value: model.entryMoney(entry))
                }
                // Reveal-then-tap IS the confirmation (Notes/Reminders): a dialog after the swipe
                // made the row vanish, come back, and ask again. No full swipe, so it can't fire
                // by accident.
                .swipeActions(allowsFullSwipe: false) {
                    Button("Remove", role: .destructive) {
                        Task { await model.deleteEntry(id: entry.id) }
                    }
                }
                .swipeActions(edge: .leading) {
                    Button { editingEntry = entry } label: { Label("Edit", systemImage: "pencil") }
                    Button {
                        app?.labelRequest = LabelPrintRequest(title: cardName(entry), entries: [entry])
                    } label: { Label("Label", systemImage: "qrcode") }
                        .tint(.teal)
                }
                .contextMenu {
                    Button { editingEntry = entry } label: { Label("Edit entry", systemImage: "pencil") }
                    Button {
                        app?.labelRequest = LabelPrintRequest(title: cardName(entry), entries: [entry])
                    } label: { Label("Print label", systemImage: "qrcode") }
                }
            }
        }
    }

    private func dividerName(_ entry: CollectionEntry) -> String {
        entry.groupId.isEmpty ? "No divider"
            : (model.groups.first { $0.id == entry.groupId }?.name ?? "No divider")
    }

    private func cardName(_ entry: CollectionEntry) -> String {
        searchIndex.name(for: entry, store: store)
    }
}

private extension View {
    /// One row of the tab, with its margins.
    ///
    /// Capped and re-centred, the same way card detail caps its art. Uncapped, an iPad stretches
    /// every tray to ~1000pt while the card spread still occupies ~220pt of it — a very wide,
    /// mostly empty box with the count and value stranded at the far right. 700 never binds on
    /// iPhone: the widest content width we ship is ~408pt on the 17 Pro Max.
    /// `alignment: .leading` on the inner frame is load-bearing. `.frame(maxWidth:)` centres its
    /// content by default, so capping the header — a `VStack(alignment: .leading)` narrower than
    /// the row — silently centred the tin total and shifted it right of where it had always sat.
    /// Rows whose content already fills the width (the riffle trays, the pinned links) don't
    /// notice either way.
    func tinRow() -> some View {
        self.frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.vertical, 6)
    }
}
