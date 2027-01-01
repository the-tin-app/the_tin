import StoreKit
import SwiftUI
import TipKit

/// Reviews staged drafts before they become owned: per-card price, variant, condition,
/// card, count, grade, remove, and routing to a group / new group / the Tin. Editing here defers all per-scan
/// taps out of the rapid capture loop (spec D5).
struct StagingReviewView: View {
    @Bindable var staging: ScanStagingStore
    let collection: CollectionModel
    let store: CatalogStore
    /// Drives the "do I need this?" line on each row. Optional so previews/tests can omit it.
    var wants: WantsModel? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hidesPrices) private var hidesPrices
    @State private var routing: ScanDraft?     // draft being routed
    @State private var sheet: TraySheet?       // the one sheet over this screen
    /// Where this tray's scan plates live. Injectable so tests and previews can point elsewhere.
    var platesDir: URL = ScanStagingPaths.default().platesDir
    @State private var newGroupName = ""
    /// Who the "New divider" alert is naming a divider for — one draft, or the whole tray.
    @State private var showingNewGroup: FilingTarget?
    @State private var showingClearConfirm = false
    @State private var routingAll = false
    /// Drafts the last filing couldn't write; 0 = no error showing.
    @State private var failedToFile = 0
    /// Why a deck box couldn't take them, in its own words. nil = no such message showing.
    @State private var deckFull: String?
    /// True once something in this tray was actually filed — the moment a tip note may appear.
    @State private var filedSomething = false
    /// Cards filed from this review, and whether any failed to file: what makes a good scan
    /// session for the App Store rating pop-up (`RatingPromptModel`).
    @State private var filedThisReview = 0
    @State private var hadFilingError = false
    @Environment(RatingPromptModel.self) private var rating: RatingPromptModel?
    @Environment(\.requestReview) private var requestReview
    // Batch-fetched once on open (same tables the collection UI uses); drive draft repricing.
    @State private var tables = TradePrices()
    // Gate: only a load where all three fetches actually succeeded may drive a reprice —
    // an empty-but-successful dict still counts as loaded (see loadPricesAndReprice doc).
    @State private var pricesLoaded = false

    var body: some View {
        List {
            // Answers the centring line rather than pointing at a control, so it sits above the
            // rows that carry it. Suppressed on an empty tray — there is no line to explain yet.
            if !staging.drafts.isEmpty { TipView(CenteringReviewTip()) }
            if filedSomething && staging.drafts.isEmpty {
                SupportNote(moment: .scanFiled).listRowSeparator(.hidden)
            }
            Section {
                ForEach(staging.drafts) { draft in
                    DraftRow(draft: draft, store: store,
                             knowledge: ScanKnowledge.of(cardId: draft.cardId,
                                                         entries: collection.entries,
                                                         wanted: wants?.wanted ?? []),
                             variantPrices: tables.variantsByCard[draft.cardId] ?? [],
                             value: draftMoney(draft),
                             onLanguage: { staging.updateLanguage(id: draft.id, $0); repriceAll() },
                             onVariant: { staging.updateVariant(id: draft.id, $0); repriceAll() },
                             onCondition: { staging.updateCondition(id: draft.id, $0); repriceAll() },
                             onRemove: { staging.remove(id: draft.id) },
                             onRoute: { routing = draft },
                             onMeasure: { sheet = .measure(draft) },
                             onEdit: { sheet = .edit(draft) },
                             onChangeCard: { sheet = .changeCard(draft) })
                }
            } header: {
                if !staging.drafts.isEmpty {
                    HStack {
                        Text("^[\(staging.cardCount) card](inflect: true)")
                        Spacer()
                        // The rows' own figures summed, in the display currency — copies in other
                        // languages included at Cardmarket's price.
                        if !hidesPrices {
                            let total = staging.drafts.compactMap { draftMoney($0) }.sum()
                            Text(MoneyContext.current.text(total.isEmpty ? Money(0, MoneyContext.current.display) : total))
                                .accessibilityLabel(MoneyContext.current.spoken(total))
                        }
                    }
                    if !hidesPrices,
                       let note = ConversionNote.text(staging.drafts.compactMap { draftMoney($0) }.sum(),
                                                      rate: MoneyContext.current.rate) {
                        Text(note).textCase(nil)
                    }
                }
            }
        }
        .task { loadPricesAndReprice() }
        .overlay {
            if staging.drafts.isEmpty {
                ContentUnavailableView("Nothing staged", systemImage: "tray",
                                       description: Text("Scanned cards will appear here to review."))
            }
        }
        .navigationTitle("Review scans")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    NavigationLink {
                        ShowModeView(staging: staging, collection: collection, store: store)
                    } label: { Label("Show mode — price this stack", systemImage: "dollarsign.circle") }
                    NavigationLink {
                        OpeningLogView(staging: staging, collection: collection, store: store)
                    } label: { Label("These came from a box I opened", systemImage: "shippingbox.and.arrow.backward") }
                } label: { Label("More", systemImage: "ellipsis.circle") }
                .disabled(staging.drafts.isEmpty)
            }
            // #199: a stack of scans usually goes behind ONE divider, and filing them one row at a
            // time was the whole complaint. Only with 2+ drafts — for one, the row's own "File
            // in…" is the same thing. Dialog anchored on the button for the reason "Clear all"
            // gives below.
            //
            // Plain "\(n) cards", never `^[…](inflect: true)`: a confirmationDialog title is a plain
            // String and printed that markup raw (device, 2026-10-04). With 2+ drafts the plural is
            // always right anyway. Hidden while the New divider alert is up: its text field raises
            // the keyboard, and this bottom-bar button showed through the keyboard's glass.
            ToolbarItem(placement: .bottomBar) {
                if staging.drafts.count > 1, showingNewGroup == nil {
                    Button("File all \(staging.cardCount) cards in…") { routingAll = true }
                        .buttonStyle(.borderedProminent)
                        .confirmationDialog("File all \(staging.cardCount) cards in…",
                                            isPresented: $routingAll, titleVisibility: .visible) {
                            routeAllDialogActions
                        }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                // Confirm before wiping the whole tray. Anchored on the button, NOT the root view:
                // a second .confirmationDialog stacked on the root (already carries the routing one
                // + two alerts) is the case SwiftUI silently drops — the "tap twice, no prompt" bug.
                Button("Clear all", role: .destructive) { showingClearConfirm = true }
                    .disabled(staging.drafts.isEmpty)
                    .confirmationDialog("Clear all staged cards?", isPresented: $showingClearConfirm,
                                        titleVisibility: .visible) {
                        Button("Clear ^[\(staging.cardCount) card](inflect: true)",
                               role: .destructive) { staging.clear() }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("This removes every scan from the review list. It can't be undone.") }
            }
        }
        .confirmationDialog("File this card in…", isPresented: routingIsPresented, titleVisibility: .visible) {
            routeDialogActions
        }
        .supportMoment(.scanFiled, when: filedSomething && staging.drafts.isEmpty)
        .alert("New divider", isPresented: newGroupIsPresented) {
            newGroupAlertActions
        }
        .sheet(item: $sheet) { sheetContent($0) }
        .alert(failedToFile > 1 ? "Couldn't file \(failedToFile) cards" : "Couldn't file that card",
               isPresented: commitErrorIsPresented) {
            commitErrorAlertActions
        } message: {
            Text(deckFull.map { "\($0) \(failedToFile > 1 ? "They're" : "It's") still in your staging tray." }
                 ?? (failedToFile > 1 ? "They're still in your staging tray — try again."
                                  : "It's still in your staging tray — try again."))
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: TraySheet) -> some View {
        switch sheet {
        case .measure(let draft):
            NavigationStack { centeringEditor(draft) }
        case .edit(let draft):
            NavigationStack {
                TrayCardEditor(draft: draft, store: store, wants: wants) { save($0) }
            }
        case .changeCard(let draft):
            NavigationStack {
                TradeCatalogPicker(store: store, wants: wants, title: "Which card is it?",
                                   startingText: (try? store.card(id: draft.cardId))?.name ?? "") { card in
                    var changed = draft
                    changed.changeCard(to: card, in: store)
                    save(changed)
                    self.sheet = nil
                }
            }
        }
    }

    @ViewBuilder private func centeringEditor(_ draft: ScanDraft) -> some View {
        if let name = draft.plateFile,
           let image = UIImage(contentsOfFile: platesDir.appendingPathComponent(name).path) {
            CenteringEditorView(plate: image, initial: draft.centering) { measured in
                staging.updateCentering(id: draft.id, measured)
            }
        } else {
            // The plate went missing under us — a purge, or a write that failed after the
            // draft was saved. Say so; an empty editor would read as a broken screen.
            ContentUnavailableView("Scan image missing", systemImage: "photo",
                                   description: Text("Re-scan this card to measure it."))
        }
    }

    /// An edited draft goes back in the tray and is priced again. The price tables are read again
    /// too: a changed card is one they may not hold.
    private func save(_ draft: ScanDraft) {
        staging.update(draft)
        loadPricesAndReprice()
    }

    /// Bridges the optional `routing` draft to the `Bool` the confirmation dialog needs.
    private var routingIsPresented: Binding<Bool> {
        Binding(get: { routing != nil }, set: { if !$0 { routing = nil } })
    }

    private var commitErrorIsPresented: Binding<Bool> {
        Binding(get: { failedToFile > 0 }, set: { if !$0 { failedToFile = 0; deckFull = nil } })
    }

    /// Bridges the optional `showingNewGroup` target to the `Bool` the alert needs.
    private var newGroupIsPresented: Binding<Bool> {
        Binding(get: { showingNewGroup != nil }, set: { if !$0 { showingNewGroup = nil } })
    }

    @ViewBuilder
    private var routeDialogActions: some View {
        if let draft = routing {
            Button("No divider") { Task { await commit(draft, to: .tin) } }
            ForEach(collection.fileableGroups) { g in
                Button(g.name) { Task { await commit(draft, to: .group(g.id)) } }
            }
            Button("New divider…") { showingNewGroup = .one(draft); routing = nil }
            Button("Cancel", role: .cancel) { routing = nil }
        }
    }

    @ViewBuilder
    private var routeAllDialogActions: some View {
        Button("No divider") { Task { await commitAll(to: .tin) } }
        ForEach(collection.fileableGroups) { g in
            Button(g.name) { Task { await commitAll(to: .group(g.id)) } }
        }
        Button("New divider…") { showingNewGroup = .all }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder
    private var newGroupAlertActions: some View {
        TextField("Name", text: $newGroupName)
        Button("Create") {
            let target = showingNewGroup; let name = newGroupName.trimmingCharacters(in: .whitespaces)
            showingNewGroup = nil; newGroupName = ""
            guard let target, !name.isEmpty else { return }
            switch target {
            case .one(let draft): Task { await commit(draft, to: .newGroup(name)) }
            case .all: Task { await commitAll(to: .newGroup(name)) }
            }
        }
        Button("Cancel", role: .cancel) { showingNewGroup = nil; newGroupName = "" }
    }

    @ViewBuilder
    private var commitErrorAlertActions: some View {
        Button("OK", role: .cancel) {}
    }

    /// Asked before filing, so a full deck box is a reason and not a failure to retry.
    private func deckFullMessage(adding n: Int, to destination: RouteDestination) -> String? {
        guard case .group(let id) = destination else { return nil }
        return collection.deckFullMessage(adding: n, to: id)
    }

    private func commit(_ draft: ScanDraft, to destination: RouteDestination) async {
        if let full = deckFullMessage(adding: draft.qty, to: destination) {
            deckFull = full
            failedToFile = draft.qty
            return
        }
        if await collection.commitScan(draft, to: destination) {
            staging.remove(id: draft.id)   // only leave staging on a confirmed write
            filedSomething = true
            filedThisReview += 1
        } else {
            failedToFile = draft.qty       // keep the draft; let the user retry
            hadFilingError = true
        }
        considerRating()
    }

    /// Same rule as `commit`, for the whole tray: only drafts with a confirmed write leave it.
    private func commitAll(to destination: RouteDestination) async {
        let drafts = staging.drafts
        let cards = drafts.reduce(0) { $0 + $1.qty }
        if let full = deckFullMessage(adding: cards, to: destination) {
            deckFull = full
            failedToFile = cards
            return
        }
        let filed = await collection.commitScans(drafts, to: destination)
        for id in filed { staging.remove(id: id) }
        if !filed.isEmpty { filedSomething = true }
        failedToFile = drafts.reduce(0) { $0 + (filed.contains($1.id) ? 0 : $1.qty) }
        filedThisReview += filed.count
        if failedToFile > 0 { hadFilingError = true }
        considerRating()
    }

    /// The tray just emptied by filing: maybe ask iOS for the rating pop-up. Decided here, in the
    /// same main-actor turn as the filing, so the visit is spent before the tip note's moment
    /// (`supportMoment(.scanFiled…)`) gets to ask. Asked a moment later, once the tray's own
    /// change has landed on screen.
    private func considerRating() {
        guard staging.drafts.isEmpty, filedThisReview > 0, let rating,
              rating.scanSessionFinished(filed: filedThisReview, failed: hadFilingError ? 1 : 0)
        else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            requestReview()
        }
    }

    /// Batch-fetch the price tables for every staged card, then reprice all drafts with the
    /// shared resolution (GroupStats.unitPrice). A query THROWING is not the same as a query
    /// returning no rows: only commit + reprice when all three fetches succeed (an empty-but-
    /// successful dict still counts). On any throw — on open, or later from an edit callback
    /// via repriceAll's own gate — we keep the blind scan-time snapshots instead of nil-ing
    /// them out; repriceAll refuses to run at all until one successful load has landed.
    private func loadPricesAndReprice() {
        let ids = Array(Set(staging.drafts.map(\.cardId)))
        guard !ids.isEmpty,
              let p = try? store.prices(cardIds: ids),
              let v = try? store.variantPrices(cardIds: ids),
              let c = try? store.conditionPrices(cardIds: ids) else { return }
        // Old-artifact fallback per store convention (matrix/graded reads throw pre-migration).
        tables = TradePrices(prices: p, variantsByCard: v, conditionsByCard: c,
                             matrixByCard: (try? store.matrixPrices(cardIds: ids)) ?? [:],
                             gradedByPrintingByCard: (try? store.gradedPrintingPrices(cardIds: ids)) ?? [:])
        // The scan-time variant is a blind defaultFor(rarity:) guess and can name a finish the
        // card isn't actually printed in (Tomas, 2026-07-21: Tyranitar δ defaulted to Regular but
        // only comes in Holo/Reverse Holo). Now that the real printings are loaded, snap any such
        // draft to the first finish it IS offered in, so the row shows a real finish + real price.
        for d in staging.drafts {
            let offered = EntryFormView.offeredVariants(catalog: v[d.cardId] ?? [])
            if !offered.contains(d.variant), let first = offered.first {
                staging.updateVariant(id: d.id, first)
            }
        }
        pricesLoaded = true
        repriceAll()
    }

    /// One row's value in the display currency, all its copies together: what the tin will say once
    /// it is filed (`TradePrices.trayValue`). Until the tables are in, the price the scan read.
    private func draftMoney(_ d: ScanDraft) -> Money? {
        let ctx = MoneyContext.current
        guard pricesLoaded else {
            return d.languageValue == .en ? ctx.usd(d.priceUsdSnapshot.map { $0 * Double(d.qty) }) : nil
        }
        var tables = tables
        tables.ctx = ctx
        return tables.trayValue(d)
    }

    /// Unpriced selections fall back to raw Near Mint inside `GroupStats` — the same silent fallback
    /// the collection UI uses (spec: no caveat text). No-op until loadPricesAndReprice has completed
    /// a fully-successful load (see its doc) — guards the per-edit callers too, so a failed open
    /// can't get nil-ed by an edit.
    private func repriceAll() {
        guard pricesLoaded else { return }
        staging.reprice { tables.unitUsd($0) }
    }
}

/// What the review screen is filing: one row's draft, or every draft in the tray.
private enum FilingTarget: Equatable {
    case one(ScanDraft)
    case all
}

/// What the review screen shows over itself. One value and one `.sheet`, because SwiftUI silently
/// drops a second `.sheet` on the same view.
private enum TraySheet: Identifiable {
    case measure(ScanDraft)
    case edit(ScanDraft)
    case changeCard(ScanDraft)

    var id: String {
        switch self {
        case .measure(let d): return "measure-\(d.id)"
        case .edit(let d): return "edit-\(d.id)"
        case .changeCard(let d): return "change-\(d.id)"
        }
    }
}

private struct DraftRow: View {
    let draft: ScanDraft
    let store: CatalogStore
    @Environment(\.hidesPrices) private var hidesPrices
    /// Copies already in the tin + wishlist state for this card — "do I need this?" answered
    /// on the row, so a stack of scans can be triaged without opening each card.
    let knowledge: ScanKnowledge
    let variantPrices: [VariantPrice]   // card's real PPT printings — filters the finish picker
    /// The draft's price in the display currency (`draftMoney`).
    let value: Money?
    let onLanguage: (CardLanguage) -> Void
    let onVariant: (CardVariant) -> Void
    let onCondition: (CardCondition) -> Void
    let onRemove: () -> Void
    let onRoute: () -> Void
    let onMeasure: () -> Void
    let onEdit: () -> Void
    let onChangeCard: () -> Void

    private var card: CardRecord? { try? store.card(id: draft.cardId) }
    private var title: String { card?.name ?? draft.cardId }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Card art = at-a-glance confirmation the scan found the right card.
            // Tapping it opens the editor: it is what a wrong scan gets wrong. Hidden from
            // VoiceOver, which has the Edit button beside it.
            Button(action: onEdit) {
                CardImageView(card: card, quality: "low").frame(width: 58)
                    .overlay(alignment: .topTrailing) {
                        if knowledge.isNotable {
                            CardBadges(owned: knowledge.ownedCount > 0, wanted: knowledge.wanted)
                                .scaleEffect(0.85)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    RowWithTrailing {
                        HStack {
                            Text(title).font(.headline)
                            if draft.qty > 1 {
                                Text("×\(draft.qty)").font(.subheadline).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("\(draft.qty) copies")
                            }
                        }
                    } trailing: {
                        if hidesPrices {
                            EmptyView()
                        } else if draft.languageValue != .en {
                            CopyPriceLabel(language: draft.languageValue, value: value)
                        } else if let value {
                            MoneyText(money: value).foregroundStyle(.secondary)
                        } else { Text("—").foregroundStyle(.secondary) }
                    }
                }
                // Which printing of the name this is, so a wrong one can be spotted without the art.
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let card { Text(store.setAndNumber(card)).foregroundStyle(.secondary) }
                    Button("Edit", action: onEdit)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .fixedSize()
                        .accessibilityLabel("Edit \(title)")
                        .accessibilityHint("Change the card, the count or the grade")
                }
                .font(.caption)
                if let caption = knowledge.caption {
                    Text(caption)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(knowledge.wanted
                                         ? Color.statusWishlist : Color.statusPositive)
                }
                // Only ever shows a number a person has placed — see `Centering`. Without a plate
                // there is nothing to drag lines on, so the row says nothing rather than offering
                // a control that opens an empty screen.
                // Nor on a row of several: the measurement belongs to the one that was scanned.
                if draft.plateFile != nil, draft.qty == 1 {
                    Button(action: onMeasure) {
                        Label(draft.centering.map { "Centering \($0.summary)" } ?? "Measure centering",
                              systemImage: "square.dashed")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(draft.centering == nil ? Color.accentColor : .secondary)
                    .accessibilityLabel(draft.centering?.spokenSummary ?? "Measure centering")
                    .accessibilityHint("Opens the scan so you can place the border lines")
                }
                // Plain tinted menus (no borders/icons) so labels never hyphenate on
                // narrow rows; approved mockup option A, CTA wording "File in…".
                // The language the scanner read. A guess says so ("English?"), because a wrong
                // language is a wrong price: picking one here settles it.
                Menu {
                    ForEach(CardLanguage.pickerOrder) { l in Button(l.appLabel) { onLanguage(l) } }
                } label: {
                    menuLabel(draft.languageValue.appLabel + (draft.languageUnsure == true ? "?" : ""))
                }
                .accessibilityLabel("Language, \(draft.languageValue.appLabel)\(draft.languageUnsure == true ? ", not sure" : "")")
                if let note = CardLanguage.betaNote(for: draft.languageValue) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // One line where it fits. A grade or a longer printing beside it, or larger text, cut
                // the button down to "Fi…", so then it goes under them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { printing; gradeOrCondition; Spacer(minLength: 0); file }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 16) { printing; gradeOrCondition }
                        file
                    }
                }
                .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .swipeActions {
            Button("Remove", role: .destructive, action: onRemove)
            Button("Change card", action: onChangeCard).tint(.accentColor)
        }
    }

    private var printing: some View {
        Menu {
            ForEach(EntryFormView.validVariants(catalog: variantPrices, current: draft.variant)) {
                v in Button(v.label) { onVariant(v) }
            }
        } label: { menuLabel(draft.variant.label) }
    }

    private var file: some View {
        Button("File in…", action: onRoute).buttonStyle(.borderedProminent)
    }

    /// A raw card's condition, set here. A slab's grade takes its place, set in the editor.
    @ViewBuilder private var gradeOrCondition: some View {
        if let grade = ShareItems.gradeText(draft.entry()) {
            Button(action: onEdit) { Text(grade).font(.subheadline) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityHint("Opens this scan, where you can change the grade")
        } else {
            Menu {
                ForEach(CardCondition.allCases) { c in Button(c.rawValue) { onCondition(c) } }
                Divider()
                Button("Graded…", action: onEdit)
            } label: { menuLabel(draft.condition.rawValue) }
        }
    }

    /// Menu label as tinted text + a small picker chevron (affordance without a border).
    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 3) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
        }
        .font(.subheadline)
    }
}
