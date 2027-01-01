import SwiftUI
import Charts
import Observation

@MainActor @Observable
final class CardDetailModel {
    enum HistoryState: Equatable {
        case loading
        case loaded([PriceSeries])   // [0] = raw (primary); extras are expert overlays
        case empty
        case unavailable
    }

    let card: CardRecord
    private(set) var setName: String?
    private(set) var year: String?
    private(set) var price: PriceRecord?
    private(set) var conditions: [ConditionPrice] = []
    private(set) var variants: [VariantPrice] = []
    private(set) var matrix: [MatrixPrice] = []
    private(set) var gradedByPrinting: [GradedPrintingPrice] = []
    private(set) var gradedSales: [GradedSale] = []
    private(set) var population: [PopulationRow] = []
    /// Population grouped by grading company (PSA/CGC/Beckett/SGC) for the picker-driven section.
    /// `population` above stays PSA-only — it backs the price-based "Grade it?" ROI, which has no
    /// non-PSA equivalent (no non-PSA graded prices exist in the catalog).
    private(set) var populationGroups: [GraderPopulation] = []
    private(set) var deltas: [DeltaRecord] = []
    /// "Abra → Kadabra → Alakazam" around this card's species; nil when there is no line to draw.
    private(set) var evolution: EvolutionLine?
    /// This card's Pokémon and its other cards with different moves (#197). nil for a Trainer, an
    /// Energy or a card of two Pokémon.
    private(set) var others: (pokemon: PokemonRecord, prints: [OtherPrint])?
    private(set) var historyState: HistoryState = .loading
    /// The active catalog tier — drives how much price history the chart shows and its empty copy.
    let tier: CatalogTier
    /// Expert-tier chart overlays: which condition / PSA grade to chart alongside raw. `nil` = off.
    /// The view re-runs `loadHistory()` when either changes (`.task(id:)`). Menus offer ONLY
    /// dimensions this card has history rows for — a menu of options that plot nothing reads
    /// as broken (2026-07-18 report). Graded history is empty in production until PPT ships
    /// dated series, so the PSA menu is currently hidden for every card.
    private(set) var availableConditions: [Condition] = []
    private(set) var availableGrades: [Grade] = []
    var overlayCondition: Condition?
    var overlayGrade: Grade?
    private let store: CatalogStore
    private let history: PriceHistoryProviding

    /// `init` does NO catalog work. It used to run twelve synchronous GRDB queries, and it is
    /// constructed inside a `navigationDestination` closure — so every push paid all twelve on the
    /// main thread, mid-transition. That is a latent watchdog hang (`0x8BADF00D`), which is
    /// uncatchable and never reaches Crashlytics, and it was the standing suspect for the build-21
    /// hang whose faulting stack was a `NavigationStack` push. `load()` does the reads off-main.
    init(store: CatalogStore, card: CardRecord, history: PriceHistoryProviding) {
        self.card = card
        self.store = store
        self.history = history
        self.tier = CatalogTier(rawValue: AppConfig.catalogTier) ?? .average
    }

    /// Everything the detail screen reads from the catalog, gathered in one off-main hop.
    private struct Loaded: Sendable {
        var setName: String?
        var year: String?
        var price: PriceRecord?
        var conditions: [ConditionPrice] = []
        var variants: [VariantPrice] = []
        var matrix: [MatrixPrice] = []
        var gradedByPrinting: [GradedPrintingPrice] = []
        var gradedSales: [GradedSale] = []
        var population: [PopulationRow] = []
        var populationGroups: [GraderPopulation] = []
        var deltas: [DeltaRecord] = []
        var evolution: EvolutionLine?
        var others: (pokemon: PokemonRecord, prints: [OtherPrint])?
        var availableConditions: [Condition] = []
        var availableGrades: [Grade] = []
    }

    private var isLoaded = false

    /// Idempotent — `.task` re-fires whenever the view reappears, and a second full read of the
    /// catalog per back-swipe is exactly the cost this move was meant to remove.
    func load() async {
        guard !isLoaded else { return }
        let (store, card, tier) = (self.store, self.card, self.tier)
        let out = await Task.detached(priority: .userInitiated) {
            CardDetailModel.read(store: store, card: card, tier: tier)
        }.value

        setName = out.setName
        year = out.year
        price = out.price
        conditions = out.conditions
        variants = out.variants
        matrix = out.matrix
        gradedByPrinting = out.gradedByPrinting
        gradedSales = out.gradedSales
        population = out.population
        populationGroups = out.populationGroups
        deltas = out.deltas
        evolution = out.evolution
        others = out.others
        availableConditions = out.availableConditions
        availableGrades = out.availableGrades
        overlayCondition = out.availableConditions.contains(.nearMint) ? .nearMint : nil
        overlayGrade = out.availableGrades.first   // highest available grade, or nil
        isLoaded = true
    }

    nonisolated private static func read(store: CatalogStore, card: CardRecord,
                                         tier: CatalogTier) -> Loaded {
        var out = Loaded()
        out.price = try? store.price(cardId: card.id)
        out.conditions = (try? store.conditionPrices(cardId: card.id)) ?? []
        out.variants = (try? store.variantPrices(cardId: card.id)) ?? []
        out.matrix = (try? store.matrixPrices(cardId: card.id)) ?? []
        out.gradedByPrinting = (try? store.gradedPrintingPrices(cardId: card.id)) ?? []
        out.gradedSales = (try? store.gradedSales(cardId: card.id)) ?? []
        out.population = (try? store.population(cardId: card.id)) ?? []
        out.populationGroups = (try? store.populationByGrader(cardId: card.id)) ?? []
        out.deltas = (try? store.deltas(cardId: card.id)) ?? []
        // One species only: a tag team ("Pikachu & Zekrom") is two species and has no single line.
        if let dex = (try? store.dexIds(forCards: [card.id]))?[card.id], dex.count == 1 {
            out.evolution = store.evolutionLine(forDex: dex[0])
            if let name = (try? store.pokemonNames(dexIds: dex))?[dex[0]],
               let prints = try? store.otherPrints(of: card, dexId: dex[0]), !prints.isEmpty {
                out.others = (PokemonRecord(dexId: dex[0], name: name, repCardId: nil), prints)
            }
        }
        if tier == .expert {
            out.availableConditions = (try? store.availableConditions(cardId: card.id)) ?? []
            out.availableGrades = (try? store.availableGrades(cardId: card.id)) ?? []
        }
        if let set = try? store.set(id: card.setId) {
            out.setName = set.name
            if let date = set.releaseDate, date.count >= 4 { out.year = String(date.prefix(4)) }
        }
        return out
    }

    func delta(_ kind: DeltaRecord.Kind, _ key: String = "") -> DeltaRecord? {
        deltas.first { $0.kind == kind && $0.key == key }
    }

    /// Sales count backing a PSA grade's price — nil when the catalog has no graded_sales row.
    func salesCount(_ grade: Grade) -> Int? {
        gradedSales.first { $0.grade == grade.rawValue }?.salesCount
    }

    func loadHistory() async {
        do {
            let raw = try await history.rawHistory(cardId: card.id)
            guard !raw.isEmpty else { historyState = .empty; return }
            var series = [PriceSeries(name: "Raw", points: raw)]
            // Expert tier only: overlay the selected condition / PSA grade history. Those tables
            // are dropped below expert, so the queries only run here — never on casual/average.
            if tier == .expert {
                if let cond = overlayCondition,
                   let pts = try? store.conditionHistory(cardId: card.id, condition: cond), !pts.isEmpty {
                    series.append(PriceSeries(name: cond.label, points: pts))
                }
                if let grade = overlayGrade,
                   let pts = try? store.gradedHistory(cardId: card.id, grade: String(grade.numeric)), !pts.isEmpty {
                    series.append(PriceSeries(name: grade.label, points: pts))
                }
            }
            historyState = .loaded(series)
        } catch {
            historyState = .unavailable
        }
    }
}

struct CardDetailView: View {
    /// ⚠️ `@State`, NOT a passed-in `@Bindable`. Every call site builds this model inside a
    /// `navigationDestination` closure, and that closure re-runs whenever the PARENT screen's body
    /// re-evaluates — which hearting a card does, because the parent reads the same `WantsModel`.
    /// A stored property would take the fresh, empty model; `.task` (no id) does not re-fire, so
    /// `load()` never runs again and the screen falls to "No sales data for this card" until you
    /// back out and re-enter. `@State` keeps the first model for the life of this pushed screen.
    /// (Invisible before the read moved out of `init` — a rebuilt model used to arrive populated.)
    @State private var model: CardDetailModel
    let store: CatalogStore
    var collection: CollectionModel? = nil
    var wants: WantsModel? = nil
    /// The copy or printing the route was about — a scanned label, a tin row, a Movers row.
    /// Scopes the printing menu and tints the matching condition tile; nil when the route that
    /// opened this screen knew nothing about a particular copy.
    var highlight: CardHighlight? = nil
    /// Whether a copy's divider name links to the divider. Off over the scanner, see `dividerLink`.
    var linksDividers = true

    init(model: CardDetailModel, store: CatalogStore,
         collection: CollectionModel? = nil, wants: WantsModel? = nil,
         highlight: CardHighlight? = nil, linksDividers: Bool = true) {
        _model = State(wrappedValue: model)
        self.store = store
        self.collection = collection
        self.wants = wants
        self.highlight = highlight
        self.linksDividers = linksDividers
    }

    @State private var showingAddSheet = false
    @State private var sharing: SharePayload?
    @State private var editingEntry: CollectionEntry?
    /// Label printing is owned by the app, not this screen — see `AppModel.labelRequest`.
    @Environment(AppModel.self) private var app: AppModel?
    /// Collecting mode: the price block, history, "Grade it?" and the paid line all go. What's
    /// left is the card — art, what it is, your copies, its population and where to find it.
    @Environment(\.hidesPrices) private var hidesPrices
    @State private var editingWishlist = false
    @State private var selectedPrinting: String?
    @State private var gradingFee: Double = AppConfig.gradingFeeUsd
    @FocusState private var gradingFeeFocused: Bool
    @State private var marketplaceURL: MarketplaceURL?
    /// Selected grading company in the population section; nil resolves to the first group (PSA).
    @State private var selectedGrader: String?
    /// The company the Graded prices show; nil = PSA when it has prices, else the first with any.
    @State private var gradedCompany: GradingCompany?

    /// Identifiable wrapper so `.sheet(item:)` can present a plain URL.
    private struct MarketplaceURL: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    private static let priceColumns = [GridItem(.adaptive(minimum: 88), spacing: 8)]

    /// The printing the price header is scoped to, when the card has more than one priced
    /// printing. Defaults to the printing the route was about, else the finish the rarity
    /// heuristic says this card is, else the cheapest.
    private var currentPrinting: VariantPrice? {
        Self.headlinePrinting(variants: model.variants, rarity: model.card.rarity,
                              selected: selectedPrinting, highlighted: highlight?.printing)
    }

    /// `currentPrinting`'s resolution, static so it's testable without a view host. The user's
    /// pick wins; then the printing the route said this is about (a label, a tin row, a Movers
    /// row); then the rarity heuristic; then the cheapest.
    ///
    /// The route's printing is resolved HERE rather than seeded into `selectedPrinting` on appear:
    /// `model.variants` is filled by `load()`, so an .onAppear seed would race an empty array and
    /// silently do nothing. ⚠️ `row(in:)`, never `==` and never a bare `matches` — a PPT key
    /// ("Reverse Holofoil") never equals a CardVariant rawValue, and `.holo` `matches` "Cosmos
    /// Holo" too, so a first-match over cheapest-first rows opened a plain holo on the promo.
    static func headlinePrinting(variants: [VariantPrice], rarity: String?, selected: String?,
                                 highlighted: CardVariant?) -> VariantPrice? {
        guard variants.count > 1 else { return nil }
        if let selected, let v = variants.first(where: { $0.printing == selected }) { return v }
        if let v = highlighted?.row(in: variants) { return v }
        return CardVariant.defaultFor(rarity: rarity).row(in: variants) ?? variants.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CardImageView(card: model.card, quality: "high")
                    // Cap, then re-centre. Uncapped, iPad renders the card ~820pt wide and
                    // pushes every price a full screen below the fold. 420 never binds on
                    // iPhone — the widest content width we ship is ~408pt (17 Pro Max).
                    .frame(maxWidth: 420)
                    .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    Text(model.card.name).font(.title2.bold())
                    if let setName = model.setName {
                        Text(model.year.map { "\(setName) · \($0)" } ?? setName)
                            .font(.subheadline.weight(.medium))
                    }
                    Text("#\(model.card.number) · \(model.card.rarity ?? "—") · \(model.card.artist ?? "Unknown artist")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    // What kind of card it is (#197): "Stage 1 · Psychic · HP 80". Each part only
                    // when the catalog has it — a Trainer has none of the three.
                    let kind = [model.card.detail?.stage.map(CardFacts.humanStage),
                                model.card.types.isEmpty ? nil : model.card.types.joined(separator: "/"),
                                model.card.hp.map { "HP \($0)" }].compactMap { $0 }
                    if !kind.isEmpty {
                        Text(kind.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }

                ownedSection
                if let collection {
                    CardAddRow(card: model.card, store: store, collection: collection, wants: wants,
                               owned: !ownedEntries.isEmpty, addToTin: { showingAddSheet = true })
                }

                if let price = model.price, !hidesPrices {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Text("Prices").font(.headline); Spacer(); AsOfLabel(date: price.asOf) }
                        // Multi-printing cards get a dropdown; the headline price is scoped to it.
                        if model.variants.count > 1 {
                            Menu {
                                ForEach(model.variants) { v in
                                    Button {
                                        selectedPrinting = v.printing
                                    } label: {
                                        if v.printing == currentPrinting?.printing {
                                            Label("\(v.printing) · \(MoneyContext.current.usdText(v.usd))",
                                                  systemImage: "checkmark")
                                        } else {
                                            Text("\(v.printing) · \(MoneyContext.current.usdText(v.usd))")
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(currentPrinting?.printing ?? "Printing")
                                        .font(.subheadline.weight(.semibold))
                                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.quaternary.opacity(0.4), in: Capsule())
                            }
                            .tint(.primary)
                        }
                        // Headline number: the selected printing's market price when the card has
                        // multiple printings; else raw market, else the NM condition price
                        // (a separate feed — raw can be null while NM has a value; NM ≈ raw market).
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let printing = currentPrinting {
                                MoneyText(money: MoneyContext.current.usd(printing.usd))
                                    .font(.system(.title, design: .rounded).weight(.bold))
                                Text("\(printing.printing) · market").font(.caption).foregroundStyle(.secondary)
                                DeltaBadge(record: model.delta(.printing, printing.printing))
                            } else if let raw = MoneyContext.current.market(price) {
                                // In euros this is Cardmarket's own raw price, not a conversion.
                                MoneyText(money: raw)
                                    .font(.system(.title, design: .rounded).weight(.bold))
                                Text(MoneyContext.current.display == .eur && price.rawEur != nil
                                     ? "raw market · Cardmarket" : "raw market")
                                    .font(.caption).foregroundStyle(.secondary)
                                DeltaBadge(record: model.delta(.raw))
                            } else if let nm = model.conditions.first(where: { $0.condition == .nearMint })?.usd {
                                MoneyText(money: MoneyContext.current.usd(nm))
                                    .font(.system(.title, design: .rounded).weight(.bold))
                                Text("NM · near mint market").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("No raw price").font(.title3).foregroundStyle(.secondary)
                                Text("raw market").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let low = price.lowUsd {
                            Text("low \(MoneyContext.current.usdText(low))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        cardmarketLine(price)
                        // Liquidity: how many sellers/listings back the market price right now.
                        // PPT sometimes reports a literal 0 for a count it doesn't really have
                        // (e.g. "22 sellers · 0 listings" — 22 sellers implies listings > 0), so
                        // treat 0 as no-data and drop that half; hide the line if both drop out.
                        let liquidity = [price.sellers.flatMap { $0 > 0 ? "\($0) sellers" : nil },
                                         price.listings.flatMap { $0 > 0 ? "\($0) listings" : nil }]
                            .compactMap { $0 }
                        if !liquidity.isEmpty {
                            Text(liquidity.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        // App-wide period selector for the change badges (headline, graded tiles,
                        // condition tiles). Shown only when the card has delta data at all.
                        if model.deltas.contains(where: { $0.hasData }) {
                            HStack(spacing: 8) {
                                Text("Change vs").font(.caption2).foregroundStyle(.secondary)
                                DeltaPeriodPicker().fixedSize()
                            }
                        }
                        // Printing-scoped slices — empty when the card has one printing, or when
                        // the selected printing has no matrix/graded rows (PPT gap-fill varies).
                        let printingMatrix = currentPrinting.map { p in model.matrix.filter { $0.printing == p.printing } } ?? []
                        // Bridge the two printing vocabularies: currentPrinting is a PPT
                        // price_by_variant key ("1st Edition Holofoil"), graded_by_printing labels
                        // come from TCGdex types via pptPrintingName ("1st Edition") — exact
                        // equality never meets, CardVariant.matches does (mirrors GroupStats).
                        // e.g. "Unlimited Holofoil"→.holo→matches "Holofoil"; "1st Edition
                        // Holofoil"→.firstEdition→matches "1st Edition"; "Unlimited"→.regular→
                        // matches "Normal".
                        // A print run ("Cosmos Holo") maps to itself, so it shows no graded rows
                        // rather than borrowing plain Holofoil's — graded_by_printing has none.
                        let printingVariant = currentPrinting.flatMap { p in CardVariant(rawValue: p.printing) }
                        let printingGraded = printingVariant.map { v in model.gradedByPrinting.filter { v.matches(printing: $0.printing) } } ?? []
                        // Graded (PSA) prices — only grades with data appear. When the selected
                        // printing has its own graded row for a grade, that value replaces the
                        // card-level one; otherwise the card-level value is shown as a fallback.
                        // Gating on the card-level psaN column is safe even for printing-only
                        // rows: applyExport writes both the card-level psaN column and the
                        // graded_by_printing row from the same ebay sale, so a grade with a
                        // per-printing row always also has a card-level column set.
                        let graded = Grade.allCases.filter { price.gradedOnly($0) != nil }
                        let companies = Self.gradedCompanies(price)
                        if !companies.isEmpty {
                            let company = gradedCompany.flatMap { companies.contains($0) ? $0 : nil } ?? companies[0]
                            HStack {
                                Text("Graded").font(.subheadline.bold())
                                Spacer()
                                if companies.count > 1 {
                                    Picker("Grading company", selection: Binding(get: { company },
                                                                                 set: { gradedCompany = $0 })) {
                                        ForEach(companies) { Text($0.label).tag($0) }
                                    }
                                    .pickerStyle(.menu)
                                }
                            }
                            LazyVGrid(columns: Self.priceColumns, spacing: 8) {
                                // Whole PSA grades come from price_latest, with change arrows. The
                                // rest is graded_price: every other grader, and PSA's half grades,
                                // main printing only (price_delta is PSA-only). One list, so 7.5
                                // stands between 7 and 8.
                                ForEach(Self.gradedTiles(price, company)) { tile in
                                    switch tile {
                                    case .whole(let grade):
                                        let perPrinting = printingGraded.first { $0.grade == grade.rawValue }?.usd
                                        PriceTile(label: grade.label, value: perPrinting ?? price.gradedOnly(grade),
                                                  delta: model.delta(.psa, String(grade.numeric)),
                                                  footnote: model.salesCount(grade).map { "\($0) sale\($0 == 1 ? "" : "s")" })
                                    case .slab(let slab):
                                        PriceTile(label: slab.label, value: slab.price.usd,
                                                  footnote: Self.slabFootnote(slab.price))
                                    }
                                }
                            }
                            if company == .psa, let p = currentPrinting, printingGraded.isEmpty, !graded.isEmpty {
                                Text("Shown for the card overall — no \(p.printing)-specific graded sales.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if company != .psa || !Self.slabTiles(price, company).isEmpty {
                                Text("\(company.label) prices are for the card's main printing\(price.rawPrinting.map { " (\($0))" } ?? "").")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        // Ungraded per-condition prices (NM/LP/MP/HP/DMG). When the selected
                        // printing has matrix rows, tiles show that printing's own condition
                        // prices (with matrix deltas); otherwise fall back to card-level tiles.
                        if !model.conditions.isEmpty || !printingMatrix.isEmpty {
                            Text("By condition").font(.subheadline.bold())
                            if let p = currentPrinting, !printingMatrix.isEmpty {
                                LazyVGrid(columns: Self.priceColumns, spacing: 8) {
                                    ForEach(Condition.allCases.compactMap { c in printingMatrix.first { $0.condition == c } }) { cell in
                                        PriceTile(label: cell.condition.label, value: cell.usd,
                                                  delta: model.delta(.matrix, "\(p.printing)|\(cell.condition.rawValue)")
                                                      ?? model.delta(.condition, cell.condition.rawValue),
                                                  highlighted: cell.condition == highlight?.condition?.catalog)
                                    }
                                }
                            } else {
                                LazyVGrid(columns: Self.priceColumns, spacing: 8) {
                                    ForEach(model.conditions) { cp in
                                        PriceTile(label: cp.condition.label, value: cp.usd,
                                                  delta: model.delta(.condition, cp.condition.rawValue),
                                                  footnote: cp.salesCount.map { "\($0) sale\($0 == 1 ? "" : "s")" },
                                                  highlighted: cp.condition == highlight?.condition?.catalog)
                                    }
                                }
                                if let p = currentPrinting, !model.conditions.isEmpty {
                                    Text("Shown for the card overall — no \(p.printing)-specific condition prices.")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if !hidesPrices {
                    Text("No sales data for this card").font(.subheadline).foregroundStyle(.secondary)
                }

                priceHistorySection

                CardPlaySection(card: model.card)

                evolutionSection

                if let others = model.others {
                    OtherPrintsSection(pokemon: others.pokemon, prints: others.prints, store: store,
                                       collection: collection, wants: wants)
                }

                // "Grade it?" — grading-ROI verdict beside the population section. Hidden when
                // compute() returns nil (no PSA rows, no graded prices, or no baseline).
                if let roi = gradingROI, !hidesPrices {
                    gradeItSection(roi)
                    GraphExplainer(text: GradingTips.Graph.gradeIt)
                }

                gradingTipsSection

                // Graded population by company — collapsed by default at the bottom; most people
                // don't dig into grade distributions. PSA/CGC/Beckett/SGC share one section via a
                // company picker. The collapsed "N graded · X% gem" summary tracks the selection.
                if !model.populationGroups.isEmpty {
                    let selected = model.populationGroups.first { $0.grader == selectedGrader }
                        ?? model.populationGroups[0]
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            if model.populationGroups.count > 1 {
                                Picker("Grader", selection: Binding(get: { selected.grader },
                                                                    set: { selectedGrader = $0 })) {
                                    ForEach(model.populationGroups) { g in
                                        Text(Self.companyLabel(g.grader)).tag(g.grader)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                            let maxCount = max(selected.rows.map(\.count).max() ?? 1, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(selected.rows) { row in
                                    PopulationBar(grade: row.displayGrade, count: row.count, maxCount: maxCount)
                                }
                                GraphExplainer(text: GradingTips.Graph.population)
                                if currentPrinting != nil {
                                    Text("Population counts are for the card overall — graders don't split printings here.")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        HStack(spacing: 8) {
                            Text("Population").font(.headline)
                            if let total = selected.totalPopulation {
                                Text("\(total) graded").font(.caption).foregroundStyle(.secondary)
                            }
                            if let gem = selected.gemRate {
                                Text("· \(gem, format: .percent.precision(.fractionLength(0))) gem")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .tint(.secondary)
                }

                marketplaceSection
            }
            .padding()
        }
        .cardZoomSpace()   // for its other prints
        .navigationTitle(model.card.name)
        .navigationBarTitleDisplayMode(.inline)
        // The header (art, name, number, artist) comes straight off `card`, so it draws on the
        // first frame and the price sections fill in behind it — the body was already written
        // against optionals and empty arrays, so no spinner and no gating is needed.
        .task { await model.load() }
        .task(id: "\(model.overlayCondition?.rawValue ?? "-")|\(model.overlayGrade?.rawValue ?? "-")") {
            // Folded into the existing task rather than given a `.task` of its own: this view's
            // toolbar and sheet chain is already split out of `body` to stay inside the type
            // checker's budget, and `SettingsView` failed the build outright this week for adding
            // exactly one modifier too many. Opening a card IS viewing it, so this is the honest
            // moment; re-running on an overlay change is harmless, the id de-duplicates.
            AppConfig.recordRecentCard(model.card.id)
            await model.loadHistory()
        }
        .toolbar { detailToolbar }
        .sheet(item: $marketplaceURL) { SafariSheet(url: $0.url) }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $showingAddSheet) {
            if let collection {
                NavigationStack {
                    EntryFormView(card: model.card, groups: collection.groups, existing: nil,
                                  variants: model.variants, conditions: model.conditions,
                                  matrix: collection.matrixByCard[model.card.id] ?? [],
                                  price: model.price,
                                  onCreateGroup: { await collection.createGroup(name: $0) }) { entry in
                        await collection.saveEntry(entry)
                    }
                }
            }
        }
        .sheet(isPresented: $editingWishlist) {
            wishlistEditSheet
        }
    }

    // Split out of the `.sheet` modifier for the same reason as `detailToolbar` below — keeps
    // the surrounding modifier chain's expression small enough for the type checker.
    @ViewBuilder private var wishlistEditSheet: some View {
        if let wants {
            WishlistEditSheet(
                card: model.card,
                price: (try? store.prices(cardIds: [model.card.id]))?[model.card.id],
                wants: wants)
        }
    }

    // Broken out of `body` — combined with the rest of the modifier chain it pushed the type
    // checker over its time budget ("unable to type-check this expression in reasonable time").
    @ToolbarContentBuilder private var detailToolbar: some ToolbarContent {
        if let wants {
            ToolbarItem {
                Button { wants.toggle(model.card.id) } label: {
                    Image(systemName: wants.isWanted(model.card.id) ? "heart.fill" : "heart")
                        .wishlistHeartFeel(isWanted: wants.isWanted(model.card.id))
                }
                .accessibilityLabel(wants.isWanted(model.card.id)
                                    ? "Remove from wishlist" : "Add to wishlist")
            }
            if wants.isWanted(model.card.id) {
                ToolbarItem {
                    Button { editingWishlist = true } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Edit wishlist details")
                }
            }
        }
        if collection != nil {
            ToolbarItem {
                Button { showingAddSheet = true } label: { Image(systemName: "plus.square.on.square") }
                    .accessibilityLabel("Save to collection")
            }
        }
        ToolbarItem {
            // Not a `ShareLink` — see `ShareSheet`. This was the last one left, and it was left
            // because it looked immune: it worked on an iPad Pro simulator while the list screens
            // failed. That was an artefact of the SIMULATOR'S OS, not of this call site. On the
            // real iPad (A10, iOS 18.7.9) it collapses to an ellipsis bubble and never opens.
            Button {
                sharing = SharePayload(url: CardShareLink.url(card: model.card,
                                                              setName: model.setName))
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Share card")
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") { gradingFeeFocused = false }
        }
    }

    /// Every copy of this card already in the tin, newest first. Empty when the screen has no
    /// collection (Discover-only contexts) or the card isn't owned.
    private var ownedEntries: [CollectionEntry] {
        (collection?.entries ?? [])
            .filter { $0.cardId == model.card.id }
            .sorted { $0.addedAt > $1.addedAt }
    }

    /// "In your tin" — the card-shop answer to *do I already own this?*. Without it the only
    /// ownership signal lived on the grids you tapped through, never on the card itself, so the
    /// question could only be answered by leaving the screen and searching the tin. Each copy
    /// says what it is and taps through to its edit sheet; where it's filed is a link to that
    /// divider (#197 — "a button so I can go directly to where the card is").
    @ViewBuilder private var ownedSection: some View {
        let entries = ownedEntries
        if !entries.isEmpty {
            let copies = entries.cardCount
            VStack(alignment: .leading, spacing: 6) {
                Label("In your tin — ^[\(copies) copy](inflect: true)", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Button { editingEntry = entry } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(sleeveText(entry)).font(.caption)
                                        Spacer()
                                        // THIS copy's change — the number its tin row and Movers
                                        // showed. The headline above quotes the printing's market;
                                        // a scanned copy is priced on printing × condition, a
                                        // different series, so without this the % you tapped on
                                        // appeared nowhere on the screen it opened.
                                        DeltaBadge(record: GroupStats.unitDelta(entry, records: model.deltas, price: model.price))
                                        Image(systemName: "pencil").font(.caption2).foregroundStyle(.tertiary)
                                    }
                                    paidLine(entry)
                                    TagLine(tags: entry.tagNames)
                                    if entry.languageValue != .en, !hidesPrices {
                                        // No dollar price for this copy: Cardmarket's, marked.
                                        HStack(spacing: 4) {
                                            EuroPriceLabel(value: GroupStats.euroValue(entry, price: model.price))
                                        }
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Edit this copy")
                            // A sibling of the edit button, not a glyph inside it: a tappable control
                            // nested in another button is a hit-testing coin flip. This is the screen
                            // you are on right after adding a card, so the verb belongs here rather
                            // than back on the list you'd have to navigate to.
                            Button {
                                app?.labelRequest = LabelPrintRequest(title: model.card.name,
                                                                      entries: [entry])
                            } label: {
                                Image(systemName: "qrcode").font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .accessibilityLabel("Print label for this copy")
                        }
                        dividerLink(entry)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            // Anchored here, not on the root: the root already stacks three presentations
            // (marketplace, add, wishlist) and stacked presentations on one view are exactly
            // what SwiftUI silently drops (see StagingReviewView's "tap twice, no prompt").
            .sheet(item: $editingEntry) { entry in
                if let collection {
                    NavigationStack {
                        EntryFormView(card: model.card, groups: collection.groups, existing: entry,
                                      variants: model.variants, conditions: model.conditions,
                                      matrix: model.matrix,
                                      price: model.price,
                                      onDelete: { await collection.deleteEntry(id: $0.id) }) { updated in
                            await collection.saveEntry(updated)
                        }
                    }
                }
            }
        }
    }

    /// The other market's raw price, beside the headline: Cardmarket's euros under a dollar
    /// headline, TCGplayer's dollars under a euro one. Two real markets — in dollars the euro line
    /// is Cardmarket's own figure, never a conversion. In euros the TCGplayer line IS converted, so
    /// it carries the "≈" every converted amount does.
    ///
    /// `raw_eur` is the ONLY euro column the catalog has; every other price (`price_by_variant`,
    /// `price_by_condition`, `price_matrix`, `graded_by_printing`, `psa1..psa10`, `price_history`,
    /// `sealed_product`) is dollars. In euros those are converted at the ECB rate and marked
    /// (`MoneyContext`), which is what lets one currency setting cover the whole screen honestly.
    ///
    /// Coverage is good — 19,437 of 20,933 rows on the served catalog, slightly better than
    /// `raw_usd` — and 1,082 cards carry a euro price with no dollar one at all.
    ///
    /// `raw_eur` is a card-level raw price with no per-printing counterpart, so on a
    /// multi-printing card it says so rather than appearing to describe the selected printing —
    /// same caveat the graded, condition and history sections already carry.
    @ViewBuilder private func cardmarketLine(_ price: PriceRecord) -> some View {
        let ctx = MoneyContext.current
        if ctx.display == .usd, let eur = price.rawEur {
            HStack(spacing: 4) {
                Text(MoneyFormat.plain(eur, .eur)).monospacedDigit()
                Text(currentPrinting == nil ? "Cardmarket" : "Cardmarket · card overall")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cardmarket price \(MoneyFormat.plain(eur, .eur))"
                                + (currentPrinting == nil ? "" : ", for the card overall"))
        } else if ctx.display == .eur, currentPrinting == nil, price.rawEur != nil,
                  let usd = ctx.usd(price.rawUsd) {
            HStack(spacing: 4) {
                Text(ctx.text(usd)).monospacedDigit()
                Text("TCGplayer").foregroundStyle(.secondary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("TCGplayer price \(ctx.spoken(usd))")
        }
    }

    /// "paid $360 → $520 · +44%" — how this copy has done since you bought it.
    ///
    /// The card screen renders a graded price ladder, a condition matrix, a population histogram
    /// and a whole expected-value grading model, and until now said nothing at all about the one
    /// number on it that is actually yours. You typed the price in; it reached a portfolio chart
    /// line and two PDFs and never came back to the card.
    ///
    /// Both sides are ROW totals, deliberately: `pricePaid` is spec-locked as the total for the
    /// entry and `entryValue` already multiplies by qty, so a ×4 row compares four copies against
    /// what four copies cost. Dividing to a per-copy figure would be the same percentage with an
    /// extra chance to be wrong. Shown only when `entryValue` is non-nil — that's the
    /// exactly-priced gate, so a copy whose condition has no price of its own says nothing rather
    /// than comparing your money against a fallback estimate.
    @ViewBuilder private func paidLine(_ entry: CollectionEntry) -> some View {
        let ctx = MoneyContext.current
        if let paidAmount = entry.paidWithGrading, let now = collection?.entryMoney(entry), !hidesPrices {
            // What you paid, in the display currency (converted if you typed the other one). With
            // no rate the two can be in different currencies: both are shown, with no percentage.
            let paid = ctx.money(paidAmount, entry.currencyValue)
            let change = MoneyMath.change(from: paid, to: now)
            let graded = (entry.gradingFeeUsd ?? 0) > 0 ? " with grading" : ""
            HStack(spacing: 4) {
                Text("paid \(ctx.text(paid))\(graded)")
                Image(systemName: "arrow.right").font(.system(size: 8))
                Text(ctx.text(now))
                if let change {
                    Text("· \(change >= 0 ? "+" : "−")\(abs(change), format: .percent.precision(.fractionLength(0)))")
                        .foregroundStyle(change >= 0 ? Color.statusPositive : Color.statusNegative)
                }
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Paid \(ctx.spoken(paid))\(graded), now worth \(ctx.spoken(now))"
                                + (change.map { ", \($0 >= 0 ? "up" : "down") \(abs($0).formatted(.percent.precision(.fractionLength(0))))" } ?? ""))
        }
    }

    /// "×2 · Reverse Holo · NM · Pulled" — what the user recorded about this copy. Deliberately
    /// diverges from `CollectionEntryRow`'s row string (`GroupDetailView.swift`), which stops at
    /// condition/grade and never appends the source — a scope call for the list row, not a bug.
    /// The source is appended only when recorded; nil adds nothing rather than saying "unknown".
    private func sleeveText(_ entry: CollectionEntry) -> String {
        var parts = ["×\(entry.qty)"]
        if entry.languageValue != .en { parts.append(entry.languageValue.appLabel) }
        if let v = entry.variantValue { parts.append(v.label) }
        if let g = entry.gradeValue { parts.append(g.label) }
        else if let c = entry.condition { parts.append(c) }
        if let via = entry.acquiredViaValue { parts.append(via.shortLabel) }
        return parts.joined(separator: " · ")
    }

    /// "Abra → Kadabra → Alakazam" (#197). Each species opens its Pokédex page — every card of it,
    /// which is also the ask's "other Abra cards". Pushed by destination, not by value: this screen
    /// lives in seven stacks and only the Pokédex list's registers `DexID`.
    @ViewBuilder private var evolutionSection: some View {
        if let line = model.evolution {
            VStack(alignment: .leading, spacing: 8) {
                Text("Evolution").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(line.stages.enumerated()), id: \.offset) { index, stage in
                            if index > 0 {
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            // A branch stacks, up to three to a column, so "Gloom → Vileplume /
                            // Bellossom" can't read as Bellossom evolving from Vileplume — and
                            // Eevee's eight stay a block rather than a screen-tall list.
                            HStack(alignment: .top, spacing: 6) {
                                ForEach(Array(stride(from: 0, to: stage.count, by: 3)), id: \.self) { start in
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(stage[start..<min(start + 3, stage.count)]) { mon in
                                            evolutionChip(mon, isCurrent: mon.dexId == line.current)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func evolutionChip(_ mon: PokemonRecord, isCurrent: Bool) -> some View {
        NavigationLink {
            SpeciesPage(mon: mon, store: store, collection: collection, wants: wants)
        } label: {
            Text(mon.name)
                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(isCurrent ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.4)),
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityHint("Shows every \(mon.name) card")
    }

    /// Where this copy is filed. A sibling under the edit button, never inside it — same
    /// hit-testing reason as the label button. Plain text where a jump can't land: no app model,
    /// or a screen presented over the scanner (`linksDividers`), where switching to the Tin tab
    /// would happen behind the sheet.
    @ViewBuilder private func dividerLink(_ entry: CollectionEntry) -> some View {
        let name = Text(dividerName(entry)).font(.caption)
        if let app, linksDividers {
            Button { app.openPinned(.divider(entry.groupId)) } label: {
                HStack(spacing: 3) {
                    Image(systemName: isDeck(entry) ? "rectangle.portrait.on.rectangle.portrait" : "rectangle.stack").font(.caption2)
                    name
                    Image(systemName: "chevron.right").font(.caption2)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityHint(isDeck(entry) ? "Opens this deck box in your tin" : "Opens this divider in your tin")
        } else {
            name.foregroundStyle(.secondary)
        }
    }

    private func isDeck(_ entry: CollectionEntry) -> Bool {
        collection?.decks.contains { $0.id == entry.groupId } == true
    }

    private func dividerName(_ entry: CollectionEntry) -> String {
        entry.groupId.isEmpty ? "No divider"
            : (collection?.groups.first { $0.id == entry.groupId }?.name ?? "No divider")
    }

    /// Price-history area of the detail screen. Loaded → interactive chart. Empty on the casual
    /// tier → a download-size notice (history is intentionally stripped there; copy must never
    /// read as an upsell — everything is free); empty otherwise → "not enough history yet".
    /// Unavailable → offline/error.
    @ViewBuilder private var priceHistorySection: some View {
        if !hidesPrices { priceHistory }
    }

    /// Tips for grading this card, each labelled with what it rests on (COPIES.md §6).
    @ViewBuilder private var gradingTipsSection: some View {
        let tips = GradingTips.forCard(psa: model.population, year: model.year.flatMap(Int.init))
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(tips) { tip in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tip.basis.label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Text(tip.text).font(.subheadline)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Text("Grading tips").font(.headline)
        }
    }

    @ViewBuilder private var priceHistory: some View {
        switch model.historyState {
        case .loading:
            ProgressView("Loading price history…")
        case .loaded(let series):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Price history").font(.headline)
                    Spacer()
                    if model.tier == .expert { overlayPickers }
                }
                Text("Weekly market price").font(.caption).foregroundStyle(.secondary)
                let shown = MoneyContext.current.series()
                PriceHistoryChart(series: series.map { s in
                                      PriceSeries(name: s.name, points: s.points.map {
                                          PricePoint(date: $0.date, value: shown.value($0.value)) })
                                  },
                                  currency: shown.currency, converted: shown.converted)
                    .id(shown)
                if let note = shown.note {
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                }
                GraphExplainer(text: GradingTips.Graph.priceHistory)
                if currentPrinting != nil {
                    Text("History is for the card overall — PPT has no per-printing history.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        case .empty where model.tier == .casual:
            VStack(alignment: .leading, spacing: 6) {
                Label("Price history isn't in the Small catalog", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.medium))
                Text("Choose the Standard or Complete catalog in Settings to see this card's price graph. Every option is free.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        case .empty:
            Label("Not enough price history yet — check back soon", systemImage: "clock")
                .font(.footnote).foregroundStyle(.secondary)
        case .unavailable:
            Label("No price history yet", systemImage: "chart.line.uptrend.xyaxis")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Expert-tier overlay selectors: one condition + one PSA grade (each can be off). Chips
    /// mirror the printing menu; dot color matches the chart line for that overlay. Each menu
    /// only appears when this card actually has history for that dimension, and only offers
    /// the values with rows — an option that plots nothing reads as broken.
    @ViewBuilder private var overlayPickers: some View {
        HStack(spacing: 6) {
            if !model.availableConditions.isEmpty {
                Menu {
                    Picker("Condition", selection: $model.overlayCondition) {
                        Text("Off").tag(Condition?.none)
                        ForEach(model.availableConditions) { Text($0.label).tag(Condition?.some($0)) }
                    }
                } label: {
                    overlayChip(model.overlayCondition?.label ?? "Condition",
                                dot: model.overlayCondition != nil ? .teal : nil)
                }
            }
            if !model.availableGrades.isEmpty {
                Menu {
                    Picker("Grade", selection: $model.overlayGrade) {
                        Text("Off").tag(Grade?.none)
                        ForEach(model.availableGrades) { Text($0.label).tag(Grade?.some($0)) }
                    }
                } label: {
                    overlayChip(model.overlayGrade?.label ?? "Grade",
                                dot: model.overlayGrade != nil ? .orange : nil)
                }
            }
        }
        .tint(.primary)
    }

    private func overlayChip(_ title: String, dot: Color?) -> some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(title).font(.caption.weight(.semibold))
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.quaternary.opacity(0.4), in: Capsule())
    }

    /// The user's first raw (ungraded) copy of this card. Its condition drives the baseline and
    /// the played-cards warning; graded copies are skipped — they're already graded.
    private var ownedRawEntry: CollectionEntry? {
        collection?.entries.first { $0.cardId == model.card.id && $0.grade == nil }
    }

    /// Baseline = what this copy sells for raw: the owned copy's unit value when owned
    /// (entryValue multiplies by qty, so price a qty-1 copy), else NM market, else raw market.
    private var gradingROI: GradingROI? {
        guard let price = model.price else { return nil }
        let baseline: Double?
        if let entry = ownedRawEntry {
            var one = entry
            one.qty = 1
            baseline = GroupStats.entryValue(one, price: price, variants: model.variants,
                                             conditions: model.conditions,
                                             matrix: model.matrix,
                                             gradedByPrinting: model.gradedByPrinting)
        } else {
            baseline = model.conditions.first(where: { $0.condition == .nearMint })?.usd ?? price.rawUsd
        }
        return GradingROI.compute(population: model.population, price: price, baseline: baseline,
                                  fee: gradingFee, ownedCondition: ownedRawEntry?.conditionValue)
    }

    /// One display row of the Grade It math. Grades ≤5 collapse into a single "PSA ≤5" row
    /// (their combined odds are usually tiny); `price` for the tail is the mass-weighted mean
    /// so probability × price still equals the summed EV contribution.
    private struct GradeRow: Identifiable {
        let label: String
        let probability: Double
        let price: Double
        let value: Double
        let isEstimate: Bool
        var id: String { label }
    }

    /// Display name for a grading company. The catalog stores "BECKETT" upper-cased; the rest
    /// (PSA/CGC/SGC) are acronyms that already read correctly.
    private static func companyLabel(_ grader: String) -> String {
        grader == "BECKETT" ? "Beckett" : grader
    }

    private static func gradeRows(_ roi: GradingROI) -> [GradeRow] {
        func row(_ b: GradingROI.Bucket) -> GradeRow {
            GradeRow(label: b.grade.label, probability: b.probability, price: b.price,
                     value: b.probability * b.price, isEstimate: b.isEstimate)
        }
        let head = roi.buckets.filter { $0.grade.numeric > 5 }
        let tail = roi.buckets.filter { $0.grade.numeric <= 5 }
        guard tail.count >= 2 else { return (head + tail).map(row) }
        let p = tail.reduce(0) { $0 + $1.probability }
        let v = tail.reduce(0) { $0 + $1.probability * $1.price }
        return head.map(row) + [GradeRow(label: "Grade ≤5", probability: p, price: p > 0 ? v / p : 0,
                                         value: v, isEstimate: tail.contains(where: \.isEstimate))]
    }

    /// The language the eBay searches name: the copy this page was opened from, or — opened from
    /// anywhere else — the one language every copy you still own of this card is in. English
    /// otherwise, which adds nothing to the search.
    private var ebayLanguage: CardLanguage {
        if let l = highlight?.language { return l }
        let owned = Set((collection?.entries ?? []).filter { $0.cardId == model.card.id }.map(\.languageValue))
        return owned.count == 1 ? owned.first! : .en
    }

    /// Marketplace links (approved mockup variant A): disclosure rows below PSA Population,
    /// each opening an in-app Safari sheet. Plain URLs — no affiliate params.
    private var marketplaceSection: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 0) {
                marketplaceRow("eBay — current listings", systemImage: "cart",
                               url: MarketplaceLinks.ebayCurrent(name: model.card.name,
                                                                setName: model.setName,
                                                                number: model.card.number,
                                                                language: ebayLanguage))
                Divider()
                marketplaceRow("eBay — sold listings", systemImage: "checkmark.seal",
                               url: MarketplaceLinks.ebaySold(name: model.card.name,
                                                             setName: model.setName,
                                                             number: model.card.number,
                                                             language: ebayLanguage))
                Divider()
                marketplaceRow("TCGPlayer — card page", systemImage: "tag",
                               url: MarketplaceLinks.tcgplayer(tcgplayerId: model.card.tcgplayerId,
                                                              name: model.card.name,
                                                              number: model.card.number))
                Text("Opens in-app. Searches use card name, set, and number.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            .padding(.top, 6)
        } label: {
            Text("Shop & sold prices").font(.headline)
        }
        .tint(.secondary)
    }

    private func marketplaceRow(_ title: String, systemImage: String, url: URL) -> some View {
        Button { marketplaceURL = MarketplaceURL(url: url) } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline)
                    .frame(width: 26, height: 26)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                Text(title).font(.subheadline)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.tertiary)
            }
            // 26pt icon + 8pt above and below is a 42pt row — two short of the 44pt HIG minimum,
            // which is exactly the size where a miss feels like the app ignored you rather than
            // like you missed. `minHeight` rather than more padding so the row doesn't grow when
            // Dynamic Type has already pushed it past 44.
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "≈" for an interpolated grade price — once: a converted amount already starts with it.
    static func estimate(_ isEstimate: Bool, _ text: String) -> String {
        isEstimate && !text.hasPrefix("≈") ? "≈" + text : text
    }

    private func verdictHeadline(_ roi: GradingROI) -> String {
        let amount = MoneyContext.current.usdText(abs(roi.evNet), fraction: 0)
        switch roi.verdict {
        case .grade:      return "Worth grading — expected +\(amount) after fees"
        case .borderline: return "Borderline — about break-even after fees"
        case .keep:       return "Keep it raw — expected −\(amount) after fees"
        }
    }

    @ViewBuilder private func gradeItSection(_ roi: GradingROI) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text(verdictHeadline(roi))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(roi.verdict == .grade ? AnyShapeStyle(Color.statusPositive)
                                                           : AnyShapeStyle(.primary))
                    .padding(.top, 6)
                // Expected-value math: per-grade odds × PSA price. "≈" marks interpolated
                // prices (mockup variant A: tilde + single amber footnote; grades ≤5 collapse
                // into one tail row so thin low-grade pop doesn't become six noise rows).
                ForEach(Self.gradeRows(roi)) { row in
                    HStack {
                        Text(row.label)
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 68, alignment: .leading)
                        Text("\(row.probability, format: .percent.precision(.fractionLength(0))) × \(Self.estimate(row.isEstimate, MoneyContext.current.usdText(row.price)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Text(Self.estimate(row.isEstimate, MoneyContext.current.usdText(row.value)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(row.isEstimate ? AnyShapeStyle(Color.statusCaution)
                                                            : AnyShapeStyle(.primary))
                    }
                }
                HStack {
                    Text("Expected graded value").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.estimate(roi.hasEstimates, MoneyContext.current.usdText(roi.ev)))
                        .font(.caption.weight(.semibold)).monospacedDigit()
                }
                if roi.hasEstimates {
                    Text("≈ estimated from nearby grades — no recorded sales at that grade.")
                        .font(.caption2).foregroundStyle(Color.statusCaution)
                }
                if let gem = roi.gemRate {
                    HStack {
                        Text("Gem rate").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(gem, format: .percent.precision(.fractionLength(0))).font(.caption)
                    }
                }
                HStack {
                    Text("Breakeven").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(roi.breakevenGrade.map { "needs a \($0.label) or better to beat raw" }
                         ?? "no grade beats selling raw")
                        .font(.caption)
                }
                HStack {
                    Text("Assumed grading fee").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    // A typed amount: grading companies charge dollars, so the assumed fee is
                    // typed and kept in dollars whatever the display currency (the math is in
                    // dollars too, and only its results are converted).
                    TextField("Fee", value: $gradingFee, format: .currency(code: Currency.usd.code))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.caption.monospacedDigit())
                        .frame(width: 90)
                        .focused($gradingFeeFocused)
                        .onChange(of: gradingFee) { _, newValue in
                            AppConfig.gradingFeeUsd = newValue   // clamped $0–$500 by the setter
                        }
                }
                if roi.playedWarning {
                    Text("Your copy is moderately played or worse — played cards rarely gem.")
                        .font(.caption2).foregroundStyle(Color.statusCaution)
                }
                Text("Estimate only — not what this specific copy will cost. Once you grade it, record the actual fee on the entry for accurate cost-basis and insurance reports.")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Odds use the full graded population (\(roi.totalPopulation) graded) — copies people chose to grade; your card's odds depend on its condition.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        } label: {
            HStack(spacing: 8) {
                Text("Grade it?").font(.headline)
                if roi.lowConfidence {
                    Text("low data")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.yellow.opacity(0.25), in: Capsule())
                }
            }
        }
        .tint(.secondary)
    }
}

/// One PSA grade as a proportional bar (width relative to the most-populated grade), so the
/// population reads as a distribution at a glance instead of a long table of raw counts.
private struct PopulationBar: View {
    let grade: String
    let count: Int
    let maxCount: Int

    var body: some View {
        HStack(spacing: 8) {
            Text("Grade \(grade)")
                .font(.subheadline.monospacedDigit())
                .frame(width: 68, alignment: .leading)
            GeometryReader { geo in
                Capsule().fill(.tint)
                    .frame(width: max(geo.size.width * CGFloat(count) / CGFloat(maxCount), 3))
            }
            .frame(height: 10)
            Text("\(count)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }
}

/// A compact price cell: label above the value, laid out in a grid so grade/condition prices
/// read as a scannable set of tiles rather than a long vertical list.
extension CardDetailView {
    /// Companies with graded prices for this card, PSA first.
    static func gradedCompanies(_ price: PriceRecord) -> [GradingCompany] {
        let withSlabs = Set(price.slabs.compactMap(\.company))
        let psa = Grade.allCases.contains { price.gradedOnly($0) != nil } || withSlabs.contains(.psa)
        return GradingCompany.allCases.filter { $0 == .psa ? psa : withSlabs.contains($0) }
    }

    struct SlabTile { let key: String; let label: String; let price: SlabPrice }

    /// One tile per `graded_price` row for `company`, lowest grade first, a 10's tiers after it.
    static func slabTiles(_ price: PriceRecord, _ company: GradingCompany) -> [SlabTile] {
        price.slabs.filter { $0.company == company && $0.grade != nil }
            .sorted { ($0.grade!, $0.tier.map { SlabTier.allCases.firstIndex(of: $0)! + 1 } ?? 0)
                    < ($1.grade!, $1.tier.map { SlabTier.allCases.firstIndex(of: $0)! + 1 } ?? 0) }
            .map { p in
                let grade = "Grade \(SlabValuation.gradeText(p.grade!))"
                return SlabTile(key: p.key + "|" + p.label,
                                label: p.tier.map { "\(grade) \($0.label)" } ?? grade, price: p)
            }
    }

    /// A price under "Graded": a whole PSA grade, or a `graded_price` row.
    enum GradedTile: Identifiable {
        case whole(Grade), slab(SlabTile)

        var id: String {
            switch self {
            case .whole(let grade): return grade.rawValue
            case .slab(let slab): return slab.key
            }
        }
        var label: String {
            switch self {
            case .whole(let grade): return grade.label
            case .slab(let slab): return slab.label
            }
        }
        fileprivate var grade: Double {
            switch self {
            case .whole(let grade): return Double(grade.numeric)
            case .slab(let slab): return slab.price.grade ?? 0
            }
        }
    }

    /// Every graded price for `company`, lowest grade first, PSA's half grades among its whole ones.
    static func gradedTiles(_ price: PriceRecord, _ company: GradingCompany) -> [GradedTile] {
        let slabs = slabTiles(price, company).map(GradedTile.slab)
        guard company == .psa else { return slabs }
        var tiles = Grade.allCases.filter { price.gradedOnly($0) != nil }.map(GradedTile.whole)
        // Both lists are in order already, so each row goes in before the first higher grade.
        for slab in slabs {
            tiles.insert(slab, at: tiles.firstIndex { $0.grade > slab.grade } ?? tiles.endIndex)
        }
        return tiles
    }

    /// "12 sales", plus "last sale Mar 2025" when that is over 90 days ago.
    static func slabFootnote(_ p: SlabPrice, now: Date = Date()) -> String {
        let sales = "\(p.salesCount) sale\(p.salesCount == 1 ? "" : "s")"
        guard p.lastSaleIsOld(now: now), let last = p.lastSaleText else { return sales }
        return "\(sales) · \(last)"
    }
}

private struct PriceTile: View {
    let label: String
    let value: Double?
    var delta: DeltaRecord? = nil
    var footnote: String? = nil
    /// This is the condition a scanned label says the copy in your hand is in.
    var highlighted: Bool = false

    var body: some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            if let value {
                MoneyText(money: MoneyContext.current.usd(value))
                    .font(.subheadline.weight(.semibold))
            } else {
                Text("—").font(.subheadline).foregroundStyle(.secondary)
            }
            DeltaBadge(record: delta)
            if let footnote {
                Text(footnote).font(.caption2).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if highlighted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }
}

/// A species' Pokédex page, built only once it's on screen. `NavigationLink(destination:)`
/// constructs its destination with the link, and `PokemonDetailModel.init` reads the catalog
/// synchronously — so building it inline ran those reads for every evolution chip on every pass
/// of the card screen's body, on the main thread.
struct SpeciesPage: View {
    let mon: PokemonRecord
    let store: CatalogStore
    let collection: CollectionModel?
    let wants: WantsModel?
    @State private var model: PokemonDetailModel?

    var body: some View {
        Group {
            if let model {
                PokemonDetailView(model: model, entries: collection?.entries ?? [], store: store,
                                  collection: collection, wants: wants)
                    .buildsCardPages(store: store, collection: collection, wants: wants)
            } else {
                Color.clear
            }
        }
        .navigationTitle(mon.name)   // drawn before the model lands; the page sets the same one
        .onAppear { if model == nil { model = PokemonDetailModel(store: store, mon: mon) } }
    }
}
