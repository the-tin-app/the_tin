import SwiftUI
import TipKit

/// One entry of the collection as a list row: art thumbnail, name, sleeve details, value —
/// plus which divider it lives behind when the list spans the whole tin.
struct CollectionEntryRow: View {
    let card: CardRecord?
    let entry: CollectionEntry
    var dividerName: String? = nil
    /// "Evolving Skies · #189", on the lists where which printing of a name it is decides a trade.
    var printing: String? = nil
    /// In the display currency (`CollectionModel.entryMoney`). For a copy in another language it
    /// is Cardmarket's all-languages euro price, and the row says so.
    let value: Money?
    var delta: DeltaRecord? = nil
    /// Sold rows have no current value *by definition*, so they leave the price column empty
    /// rather than claiming the catalog failed them.
    var hidesNoData: Bool = false

    /// "×2 · Reverse Holo · NM · PSA 9", leaving out what isn't known.
    static func details(_ entry: CollectionEntry) -> String {
        var parts = ["×\(entry.qty)"]
        if entry.languageValue != .en { parts.append(entry.languageValue.appLabel) }
        if let variant = entry.variantValue { parts.append(variant.label) }
        if let condition = entry.condition { parts.append(condition) }
        if let grade = entry.gradeValue { parts.append(grade.label) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if let card {
                CardImageView(card: card, quality: "low").frame(width: 44)
                RowWithTrailing {
                    VStack(alignment: .leading) {
                        Text(card.name).rowName(lines: 2)
                        if let printing { Text(printing).font(.caption).foregroundStyle(.secondary) }
                        Text(Self.details(entry))
                            .font(.caption).foregroundStyle(.secondary)
                        if let dividerName {
                            Text(dividerName).font(.caption2).foregroundStyle(.secondary)
                        } else if let from = entry.acquiredFrom, !from.isEmpty {
                            Text("from \(from)").font(.caption2).foregroundStyle(.secondary)
                        }
                        TagLine(tags: entry.tagNames)
                    }
                } trailing: {
                    TrailingColumn {
                        CopyPriceLabel(language: entry.languageValue, value: value, hidesNoData: hidesNoData)
                        DeltaBadge(record: delta)
                    }
                }
            } else {
                Text(entry.cardId).font(.caption.monospaced())
            }
        }
    }
}

/// A divider's list-first landing (or the whole tin's when `group` is nil — "Everything":
/// No divider on top, then everything behind dividers): summary plaque, that stack's
/// performance over time, then the cards themselves. The swipe deck (`GroupPagerView`) is the
/// explicit "Flip through" mode. Searchable, so "do I own this?" is answerable from any list.
struct GroupDetailView: View {
    /// List rows, or a grid of card art (#193). Persisted, unlike the sort and filter: it's how
    /// you like to look at cards, not a question you're asking this one divider.
    private enum Layout: String, CaseIterable, Identifiable {
        case list = "Show as list", grid = "Show as grid"
        var id: String { rawValue }
        var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
    }

    /// What tapping a row does. A mode rather than a per-row chip: the chip had to be squeezed in
    /// between the card name and its price on every row forever, to serve a verb used on a handful
    /// of them. Per-screen and not persisted — a remembered mode means coming back a week later to
    /// a tin where taps mysteriously don't open cards.
    private enum RowTap: String, CaseIterable, Identifiable {
        case details = "Tap opens details", edit = "Tap opens edit"
        var id: String { rawValue }
    }

    /// The selection as it stood when Edit details… was tapped. Identifiable so flipping it
    /// presents the sheet, the same shape as `LabelPrintRequest` and `PrintSheetRequest`.
    ///
    /// It carries the entries rather than re-reading them, because the sheet shows two counts —
    /// how many cards this applies to, and how many already hold a value it would replace — and
    /// those must keep describing the rows you ticked. Reading live, `finishSelecting()` empties
    /// the selection before the sheet finishes dismissing, so the last thing you'd see is the
    /// screen telling you it applied to nothing.
    private struct BulkEditRequest: Identifiable {
        let entries: [CollectionEntry]
        let ids: Set<String>
        /// "Set place…" rather than "Edit details…".
        var setsPlace = false
        let id = UUID()
    }

    @Bindable var model: CollectionModel
    let group: CardGroup?   // nil = the whole tin ("Everything")
    let store: CatalogStore
    @State private var sort: TinSort = .newest
    @State private var filter = TinFilter()
    @AppStorage("tinLayout") private var layout: Layout = .list
    @State private var rowTap: RowTap = .details
    @State private var searchText = ""
    @State private var editingEntry: CollectionEntry?
    @State private var printRequest: PrintSheetRequest?
    /// Label printing is owned by the app, not this screen — see `AppModel.labelRequest`.
    @Environment(AppModel.self) private var app: AppModel?
    var onGetStarted: ((CollectionView.GetStartedTab) -> Void)? = nil
    /// Swaps this divider for another, from its tab. nil = no tabs.
    var bringForward: ((String) -> Void)? = nil
    @State private var searchIndex = CardSearchIndex()
    // Bulk refiling — stock List multi-select, the same gesture Photos and Files use.
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var choosingDestination = false
    @State private var bulkEditing: BulkEditRequest?
    @State private var showingNewDivider = false
    @State private var newDividerName = ""
    @State private var sellingEntry: CollectionEntry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hidesPrices) private var hidesPrices
    /// The "Gone" section starts closed: it's history, not inventory, and on a collection sold
    /// down over years it would otherwise be the biggest thing on the screen.
    @State private var showingGone = false
    /// Deck boxes only: what the screen is presenting (`DeckSummaryRows`).
    @State private var deckScreen = DeckScreen()
    /// Deck boxes only: the cards laid out in piles. Off = the list or the grid, as anywhere else.
    @AppStorage("deckInPiles") private var deckInPiles = true
    /// Out of the tin, or out of its box. See `ObjectMotion`.
    @State private var isOpen = false
    /// "Flip through", from the row under the divider's sheet.
    @State private var flipping = false

    var body: some View {
        Group {
            if let group, showsPiles { deckBody(group) }
            else if showsGrid { gridBody }
            else { listBody.modifier(DividerListStyle(isDivider: isDivider)) }
        }
        .opensAsObject($isOpen)
        .navigationDestination(isPresented: $flipping) {
            GroupPagerView(model: model, store: store, groupId: group?.id)
        }
        .searchable(text: $searchText, prompt: group == nil ? "Search by name, set, or number" : "Search this divider")
        // The title carries the selection state — the count is the feedback that ticking worked,
        // and "Select cards" says what to do before anything is ticked.
        // In edit mode the title says so. Without it the only signals are the missing chevrons and
        // a checkmark two taps deep in a menu — you would find out by tapping a card and getting
        // the wrong screen, which is the failure this mode exists to avoid in the other direction.
        .navigationTitle(isSelecting
                         ? (selection.isEmpty ? "Select cards"
                            : "\(Self.cardCount(selectedEntries.cardCount)) selected")
                         : (rowTap == .edit ? "\(title) · Editing" : title))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.entries) {
            await model.portfolio.refresh(entries: model.allEntries, prices: model.prices,
                                          variantsByCard: model.variantsByCard,
                                          conditionsByCard: model.conditionsByCard,
                                          matrixByCard: model.matrixByCard,
                                          gradedByPrintingByCard: model.gradedByPrintingByCard,
                                          usdPerEur: model.moneyContext.rate?.usdPerEur)
        }
        .environment(\.editMode, $editMode)
        .toolbar { detailToolbar }
        .confirmationDialog("Move \(Self.cardCount(selectedEntries.cardCount)) to…",
                            isPresented: $choosingDestination, titleVisibility: .visible) {
            destinationDialogActions
        }
        .alert("New divider", isPresented: $showingNewDivider) {
            newDividerAlertActions
        }
        .sheet(item: $bulkEditing) { bulkSheet($0) }
        .printSheetFlow($printRequest)
        .modifier(DeckScreenSheets(model: model, store: store, deck: group, screen: $deckScreen))
        // A deck reads by type and stage, not by when each card was added (#195: never force a
        // custom order). Only until the owner picks another sort.
        .onAppear {
            guard group?.isDeck == true, !deckScreen.sorted else { return }
            deckScreen.sorted = true
            sort = .type
        }
        .onChange(of: model.catalogGeneration) { searchIndex.clear() }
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
        .sheet(item: $sellingEntry) { entry in
            NavigationStack {
                MarkSoldSheet(card: try? store.card(id: entry.cardId), entry: entry,
                              marketValue: model.entryMoney(entry)) { copies, date, amount, currency in
                    await model.markSold(entry, copies: copies, on: date, for: amount, currency: currency)
                }
            }
        }
    }

    private var isDivider: Bool { group.map { !$0.isDeck } ?? false }
    /// Ticking and searching are a list's jobs.
    private var showsPiles: Bool { group?.isDeck == true && deckInPiles && !isSelecting && searchText.isEmpty }

    /// Grid only when there's a grid to show: selecting ticks rows in the list (a grid has no
    /// selection), and search results are a list in either mode.
    private var showsGrid: Bool { layout == .grid && !isSelecting && searchText.isEmpty && !scope.isEmpty }

    private var listBody: some View {
        List(selection: listSelection) {
            if searchText.isEmpty {
                if let group, group.isDeck, !isSelecting {
                    Section { DeckSummaryRows(model: model, store: store, deck: group, screen: $deckScreen) }
                }
                if let group, isDivider, !isSelecting { Section { dividerTop(group) } }
                if scope.isEmpty {
                    // A deck box is filled from the tin, by the rows above.
                    if group?.isDeck != true { emptyState }   // instead of a "$0.00 · Priced 0 of 0" ledger for nothing
                } else {
                // `EditCardTip` can't anchor to the toolbar Menu it explains — `.popoverTip` on a
                // `Menu` inside a `ToolbarItem` doesn't present (confirmed by direct test), and
                // there's no lower control to point at instead. Inline at the top of the list, so
                // it explains the menu above from below rather than pointing at it.
                if !isSelecting { TipView(EditCardTip()) }
                // While selecting, the cards ARE the screen: the plaque + performance chart push
                // the first row below the fold, which reads as "there's nothing here to tick".
                if !isSelecting, !isDivider { statsSection }
                if filter.isActive { Section { filterSummary } }
                if let group {
                    entriesSection(sortedAll(visible(model.entries(in: group.id))), header: nil, showDivider: false)
                } else {
                    entriesSection(sortedAll(visible(model.ungroupedEntries)), header: "No divider", showDivider: false)
                    entriesSection(sortedAll(visible(model.entries.filter { !$0.groupId.isEmpty })),
                                   header: "Behind dividers", showDivider: true)
                }
                }
                // Outside the empty branch on purpose: sell your last card and the stack IS
                // empty of things you own, but the history of what was there is exactly what
                // you'd have come looking for.
                if !isSelecting { goneSection }
            } else {
                searchResults
            }
        }
    }

    private var scope: [CollectionEntry] {
        group.map { model.entries(in: $0.id) } ?? model.entries
    }

    // Broken out of `body` for the same reason as CardDetailView's toolbar: inline, the whole
    // modifier chain blows the type checker's time budget.
    /// Selection mode replaces the whole toolbar rather than adding to it: Sort and Print don't
    /// apply to a selection, and the actions that DO have to be the obvious things on screen.
    /// Nothing lives in `.bottomBar` — this view is inside a TabView, where the tab bar owns that
    /// space and a bottom-bar item renders behind it, un-tappable.
    @ToolbarContentBuilder private var detailToolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                // A MENU, not three buttons. Move/Edit/Labels plus Done is four trailing items, and
                // iPadOS silently DROPS the third rather than collapsing it (the same behaviour
                // CollectionView documents, and how Settings once became unreachable) — so the
                // action you reached for would simply not be there. Move costs one extra tap; the
                // alternative is an action that vanishes on one device class and nowhere else.
                Menu {
                    // Select All lives IN the menu, and the menu itself is never disabled.
                    //
                    // It was a `.bottomBar` item, which this view cannot use: it sits inside a
                    // TabView, and the tab bar owns that space — the button rendered *underneath*
                    // the floating tab bar, greyed and un-tappable (seen on the simulator,
                    // 2026-08-17; the comment below has said so since the toolbar was written).
                    // It can't move up here as its own item either, because that would be a third
                    // trailing item, which iPadOS silently drops.
                    //
                    // Enabling the menu only when something is ticked would make it unreachable
                    // for the opposite reason: Select All is exactly what you want when nothing
                    // is. So the MENU stays live and the three actions carry their own disabled
                    // state.
                    Button(allSelected ? "Deselect All" : "Select All") {
                        selection = allSelected ? [] : Set(visibleScope.map(\.id))
                    }
                    Divider()
                    Button { choosingDestination = true }
                        label: { Label("Move to…", systemImage: "tray.full") }
                        .disabled(selection.isEmpty)
                    Button { bulkEditing = BulkEditRequest(entries: selectedEntries, ids: selection) }
                        label: { Label("Edit details…", systemImage: "square.and.pencil") }
                        .disabled(selection.isEmpty)
                    // Sorted as on screen: in a binder that's the order the pockets fill.
                    Button { bulkEditing = BulkEditRequest(entries: sortedAll(selectedEntries), ids: selection, setsPlace: true) }
                        label: { Label("Set place…", systemImage: "mappin.and.ellipse") }
                        .disabled(selection.isEmpty)
                    Button { app?.labelRequest = LabelPrintRequest(title: title, entries: selectedEntries) }
                        label: { Label("Print labels…", systemImage: "qrcode") }
                        .disabled(selection.isEmpty)
                } label: {
                    Text("Actions")
                }
                .fontWeight(.semibold)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { finishSelecting() }
            }
        } else {
            ToolbarItem {
                // One menu, two pickers — NOT a fourth toolbar item. iPadOS silently DROPS a
                // third trailing item rather than collapsing it (that is how Settings became
                // unreachable on iPad; see CollectionView's toolbar comment), and this screen
                // already carries three. Menu contents are never subject to that.
                Menu {
                    // ⚠️ An inline Picker in a menu renders its options WITHOUT its own label,
                    // and wrapping it in a `Section("…")` does not add one either — both verified
                    // on the simulator, 2026-08-11. The two groups can therefore only be told
                    // apart by reading the options, which is why the mode's read "Tap opens …"
                    // rather than the shorter "Details" / "Edit" a header would have qualified.
                    Picker("Sort", selection: $sort) {
                        // No ranking by a number the screen won't show.
                        ForEach(TinSort.allCases.filter { !(hidesPrices && $0 == .value) }) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    filterMenu
                    layoutPicker
                    Picker("Tapping a card", selection: $rowTap) {
                        ForEach(RowTap.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    // The GLYPH is what says you're in edit mode, not the nav title. The title
                    // is already truncated to "Test di…" by the Print and Select items beside it,
                    // so the "· Editing" suffix below is invisible on iPhone — it earns its keep
                    // only where the divider name is short or the screen is an iPad.
                    // Filled while a filter is on, the same way edit mode fills the glyph: the list
                    // is narrowed and the button is where you'd go to undo it.
                    Label("View options",
                          systemImage: rowTap == .edit ? "pencil.circle.fill"
                                       : filter.isActive ? "line.3.horizontal.decrease.circle.fill"
                                                         : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel(rowTap == .edit ? "View options, tapping a card opens edit"
                                                    : "View options")
            }
            if let group {
                ToolbarItem {
                    // A MENU, not two buttons: this toolbar already carries Sort and Select, and
                    // a fourth text-bearing item both eats the inline nav title and risks the
                    // iPadOS "third trailing item is silently dropped" behaviour CollectionView
                    // documents. One slot, both printables.
                    Menu {
                        Button { printRequest = PrintSheet.tradeRequest(group: group, model: model, store: store) }
                            label: { Label("Trade sheet", systemImage: "printer") }
                            .disabled(model.entries(in: group.id).isEmpty)
                        Button { app?.labelRequest = LabelPrintRequest(title: group.name,
                                                                       entries: model.entries(in: group.id)) }
                            label: { Label("Card labels", systemImage: "qrcode") }
                            .disabled(model.entries(in: group.id).isEmpty)
                    } label: {
                        // Spelled out as an HStack, not a `Label` + `.labelStyle(.titleAndIcon)`:
                        // the toolbar overrides the label style and renders icon-only, which is
                        // exactly the problem — a lone printer glyph reads as "print the screen"
                        // when what it makes is a shareable PDF.
                        HStack(spacing: 4) {
                            Image(systemName: "printer")
                            Text("Print")
                        }
                    }
                    .accessibilityLabel("Print")
                    .disabled(model.entries(in: group.id).isEmpty)
                }
            }
            if !scope.isEmpty {
                ToolbarItem {
                    Button("Select") {
                        selection.removeAll()
                        editMode = .active
                    }
                }
            }
        }
    }

    @ViewBuilder private var layoutPicker: some View {
        if group?.isDeck == true {
            Picker("Layout", selection: deckLayout) {
                Label("Show in piles", systemImage: "rectangle.stack").tag(Layout?.none)
                ForEach(Layout.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag(Layout?.some($0)) }
            }
        } else {
            Picker("Layout", selection: $layout) {
                ForEach(Layout.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
        }
    }

    /// One submenu per facet, each offering only values present in this list. Built from `scope`,
    /// not the filtered list, so picking Psychic doesn't erase every other type from the menu.
    @ViewBuilder private var filterMenu: some View {
        let options = TinFilter.options(for: scope.compactMap { card($0.cardId) }, entries: scope)
        Menu {
            facet("Type", any: "Any type", options.types, $filter.type)
            facet("Stage", any: "Any stage", options.stages, $filter.stage)
            facet("Weakness", any: "Any weakness", options.weaknesses, $filter.weakness)
            facet("Rarity", any: "Any rarity", options.rarities, $filter.rarity)
            facet("Tag", any: "Any tag", options.tags, $filter.tag)
            if filter.isActive {
                Divider()
                Button("Clear filters", role: .destructive) { filter = TinFilter() }
            }
        } label: {
            Label(filter.isActive ? "Filter: \(filter.summary)" : "Filter",
                  systemImage: "line.3.horizontal.decrease")
        }
    }

    /// `.menu` style, so the facet is a titled submenu ("Type ›") — an inline picker in a menu
    /// renders its options with no label at all (see the note on the Sort picker above).
    @ViewBuilder private func facet(_ title: String, any: String, _ values: [String],
                                    _ selection: Binding<String?>) -> some View {
        if !values.isEmpty {
            Picker(title, selection: selection) {
                Text(any).tag(String?.none)
                ForEach(values, id: \.self) { Text($0).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
        }
    }

    /// "1 card" / "3 cards", of copies: a ×3 row is three cards, as it is in the tin's own count.
    /// Spelled out rather than `^[…](inflect: true)`: that markup only
    /// resolves where SwiftUI takes a LocalizedStringKey, and dialog titles / navigationTitle
    /// take a plain String — they render the raw markup instead. Matches how the rest of the
    /// app (DividerSpeech, the delete dialogs) writes counts.
    private static func cardCount(_ n: Int) -> String { "\(n) \(n == 1 ? "card" : "cards")" }

    private var isSelecting: Bool { editMode == .active }
    private var allSelected: Bool { !visibleScope.isEmpty && selection.count == visibleScope.count }

    /// The ticked rows, in the order they're listed. Drawn from `scope` (which excludes sold
    /// copies) rather than from the selection set, so a stale id left by a row that disappeared
    /// under the sheet can't reach an edit or a label run.
    private var selectedEntries: [CollectionEntry] { scope.filter { selection.contains($0.id) } }

    /// The selection binding, attached ONLY while selecting — `nil` disables List selection entirely.
    ///
    /// ⚠️ **iOS 27 regression, found on device 2026-08-12 and invisible on every iOS 26 simulator.**
    /// A `List` holding a selection binding claims its rows' taps even with `EditMode` **inactive**,
    /// so edit mode's row `Button` never received the touch: tapping a row did nothing, while the
    /// leading swipe and the context menu still opened the same sheet. iOS 26 let the Button win the
    /// tap, which is why the whole feature verified clean here and failed in his hand.
    ///
    /// Attaching it unconditionally was always the wrong shape — a list that is not selecting has
    /// nothing to select, and handing SwiftUI a binding for it asks the framework to own a tap this
    /// screen owns. The version bump only made the cost visible.
    private var listSelection: Binding<Set<String>>? { isSelecting ? $selection : nil }

    @ViewBuilder private var destinationDialogActions: some View {
        Button("No divider") { move(to: "") }
        ForEach(model.fileableGroups.filter { $0.id != group?.id }) { g in
            Button(g.name) { move(to: g.id) }
        }
        Button("New divider…") { showingNewDivider = true }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder private var newDividerAlertActions: some View {
        TextField("Name", text: $newDividerName)
        Button("Create") {
            let name = newDividerName.trimmingCharacters(in: .whitespaces)
            newDividerName = ""
            guard !name.isEmpty else { return }
            let moving = selection
            Task {
                let id = await model.createGroup(name: name)
                guard !id.isEmpty else { return }   // creation failed; it already alerted
                await model.moveEntries(ids: moving, toGroup: id)
                finishSelecting()
            }
        }
        Button("Cancel", role: .cancel) { newDividerName = "" }
    }

    @ViewBuilder private func bulkSheet(_ req: BulkEditRequest) -> some View {
        if req.setsPlace {
            BulkPlaceSheet(model: model, ids: req.entries.map(\.id)) { finishSelecting() }
        } else {
            NavigationStack {
                BulkEditSheet(entries: req.entries, knownTags: model.usedTags) { edit in
                    await model.bulkEdit(ids: req.ids, edit)
                    finishSelecting()
                }
            }
        }
    }

    private func move(to groupId: String) {
        let moving = selection
        Task {
            await model.moveEntries(ids: moving, toGroup: groupId)
            finishSelecting()
        }
    }

    /// Leave selection mode after a move or a bulk edit — the affected rows have moved, folded
    /// into another row, or changed under you, so keeping stale ids selected only invites a
    /// second wrong write against a selection that no longer means what it did.
    private func finishSelecting() {
        selection.removeAll()
        editMode = .inactive
    }

    /// Any owned card carries change data — gates the period picker (empty on the casual tier).
    private var hasDeltas: Bool {
        model.deltasByCard.values.contains { $0.contains(where: { $0.hasData }) }
    }

    private var title: String { group?.name ?? "Everything" }
    private var color: Color { group.map { DividerPalette.color(for: $0.id) } ?? DividerPalette.steel }
    private var tier: CatalogTier { CatalogTier(rawValue: AppConfig.catalogTier) ?? .average }

    /// This stack's portfolio series — the divider's own, or the whole tin's for "Everything".
    private var series: PortfolioSeries? {
        if let group { return model.portfolio.groupSeries[group.id] }
        return model.portfolio.series
    }

    private var emptyState: some View {
        Section {
            VStack(spacing: 8) {
                Text(group.map { "Nothing behind “\($0.name)” yet." } ?? "Your tin is empty.")
                    .font(.footnote).foregroundStyle(.secondary)
                // Text-only: at .small the SF Symbols crowded the capsules and read as noise.
                HStack(spacing: 8) {
                    Button("Scan a card") { onGetStarted?(.scan) }
                        .buttonStyle(.borderedProminent)
                    Button("Browse sets") { onGetStarted?(.browse) }
                        .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    /// The top of an open divider: every divider's tab with this one in front, its own sheet with the
    /// value, and one row for looking at it other ways.
    @ViewBuilder private func dividerTop(_ group: CardGroup) -> some View {
        let color = DividerPalette.color(for: group.id)
        let value = model.groupValue(group.id)
        DividerTabs(dividers: bringForward == nil ? [group] : model.dividers, current: group.id, isOpen: isOpen,
                    bringForward: { bringForward?($0) })
            .flushRow()
        let sheet = DividerSheet(color: color, value: value, asOf: (try? store.priceAsOf()) ?? nil)
        Group {
            if tier != .casual, !hidesPrices, !scope.isEmpty {
                NavigationLink(value: PortfolioRoute(groupId: group.id)) { sheet }
                    .accessibilityHint("Shows value over time")
            } else {
                sheet
            }
        }
        .padding(.trailing, 12)
        .background(color)
        .environment(\.colorScheme, .light)   // the paper stays the paper, so what's on it stays dark
        .flushRow()
        if !scope.isEmpty {
            HStack(spacing: 8) {
                if hasDeltas, !hidesPrices {
                    Text("Change vs").font(.caption2).foregroundStyle(.secondary)
                    DeltaPeriodPicker().fixedSize()
                }
                Spacer(minLength: 4)
                Button { flipping = true } label: { Label("Flip through", systemImage: "rectangle.stack") }
                    .buttonStyle(.borderless)
                    .font(.footnote)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .flushRow()
        }
    }

    /// The deck laid out in piles, with its box.
    private func deckBody(_ group: CardGroup) -> some View {
        let sold = model.soldEntries.filter { $0.groupId == group.id }.cardCount
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if filter.isActive { filterSummary }
                DeckLayoutView(model: model, store: store, deck: group,
                               entries: sortedAll(visible(model.entries(in: group.id))), isFiltered: filter.isActive,
                               isOpen: isOpen, editsOnTap: rowTap == .edit, screen: $deckScreen,
                               edit: { editingEntry = $0 }) { entry in
                    entryMenu(entry)
                    Button(role: .destructive) { Task { await model.deleteEntry(id: entry.id) } } label: {
                        Label("Remove from your tin", systemImage: "trash")
                    }
                }
                if sold > 0 {
                    // What was sold out of the deck is history, and the list keeps it.
                    Button("Gone: \(sold) \(sold == 1 ? "card" : "cards")") { showingGone = true; layout = .list; deckInPiles = false }
                        .font(.footnote)
                }
            }
            .frame(maxWidth: 700)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }

    /// A deck box has a third way to look at its cards, and starts with it.
    private var deckLayout: Binding<Layout?> {
        Binding(get: { deckInPiles ? nil : layout },
                set: { new in
                    deckInPiles = new == nil
                    if let new { layout = new }
                })
    }

    /// The divider tab blown up into a title plaque (kept from the old pager summary). Shared by
    /// the list's stats section and the top of the grid.
    private var plaque: some View {
        let value = group.map { model.groupValue($0.id) } ?? model.tinValue
        return VStack(spacing: 6) {
            Text(title)
                .font(.system(.largeTitle, design: .serif).italic().weight(.semibold))
                .multilineTextAlignment(.center)
            if hidesPrices {
                Text("^[\(value.totalCards) card](inflect: true)")
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .animatedNumber(Double(value.totalCards))
            } else {
                MoneyText(money: value.total)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .animatedNumber(value.total.single?.value ?? 0)
                Text("Priced \(value.pricedCards) of \(value.totalCards) \(value.totalCards == 1 ? "card" : "cards")")
                    .font(.footnote).foregroundStyle(.secondary)
                ConversionNote(money: value.total)
                if let asOf = try? store.priceAsOf() { AsOfLabel(date: asOf) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24).padding(.horizontal)
        .background(color.opacity(0.3), in: UnevenRoundedRectangle(
            topLeadingRadius: 18, bottomLeadingRadius: 6,
            bottomTrailingRadius: 6, topTrailingRadius: 18))
    }

    /// "Showing 12 of 240 · Psychic · Stage 1 — Clear". Always on screen while a filter is, so a
    /// short list can't read as cards gone missing.
    private var filterSummary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Showing \(visibleScope.cardCount) of \(Self.cardCount(scope.cardCount))")
                    .font(.subheadline.weight(.medium))
                Text(filter.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Clear") { filter = TinFilter() }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .accessibilityElement(children: .combine)
    }

    /// Then this stack's performance and the flip-through mode switch.
    private var statsSection: some View {
        Section {
            plaque
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            performanceRow
            // App-wide selector for the per-row change badges below — only when there's data.
            if hasDeltas, !hidesPrices {
                HStack(spacing: 8) {
                    Text("Change vs").font(.caption2).foregroundStyle(.secondary)
                    DeltaPeriodPicker().fixedSize()
                    Spacer()
                }
            }
            NavigationLink(value: TinPagerRoute(groupId: group?.id)) {
                Label("Flip through your cards", systemImage: "rectangle.stack")
            }
        }
    }

    /// This stack's value over time, right on the landing (2026-07-17 UX pass: a divider's
    /// performance lives with the divider). Tap → the full range-picking PortfolioView.
    /// Casual tier has no `price_history` — no row at all (the portfolio screen itself
    /// explains the tier trade-off from the tin header).
    @ViewBuilder private var performanceRow: some View {
        if tier != .casual, !hidesPrices, let series {
            if series.cardsWithHistory > 0 {
                NavigationLink(value: PortfolioRoute(groupId: group?.id)) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Performance").font(.headline)
                        Sparkline(points: series.points.map { PricePoint(date: $0.date, value: $0.value) },
                                  color: .accentColor)
                            .frame(height: 56)
                        if series.cardsWithHistory < series.totalCards {
                            Text("Based on \(series.cardsWithHistory) of \(series.totalCards) cards with price history.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityLabel("Performance chart. Shows value over time.")
            } else {
                Label("No price history yet — check back after the next catalog update.",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// Cards that have left this stack. Collapsed, below everything, and never part of a total —
    /// the point of recording a sale is that it stops counting, while the card stays on the
    /// record. Empty ⇒ no section at all, so nobody who has never sold anything sees it.
    @ViewBuilder private var goneSection: some View {
        let gone = group.map { g in model.soldEntries.filter { $0.groupId == g.id } }
            ?? model.soldEntries
        if !gone.isEmpty {
            Section {
                if showingGone {
                    ForEach(gone) { entry in
                        // No value, and no "no data" either: what it went for is already in the
                        // caption, and this column reports what a card is worth *now*.
                        CollectionEntryRow(card: try? store.card(id: entry.cardId), entry: entry,
                                           dividerName: goneCaption(entry), value: nil,
                                           hidesNoData: true)
                            .foregroundStyle(.secondary)
                            .swipeActions(edge: .leading) {
                                Button {
                                    Task { await model.markUnsold(entry) }
                                } label: { Label("Bring back", systemImage: "arrow.uturn.backward") }
                                    .tint(.blue)
                                // A sold card's record stays up (Tomas: "Leave it up") until its
                                // owner takes it down — and this is the only place a sold row can.
                                if entry.copyLink?.isPublished == true {
                                    Button {
                                        Task { _ = await model.takeDownRecords([entry]) }
                                    } label: { Label("Unpublish", systemImage: "eye.slash") }
                                }
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    Task { await model.deleteEntry(id: entry.id) }
                                }
                            }
                    }
                }
            } header: {
                // An explicit toggle rather than `Section(isExpanded:)`: that API renders
                // differently across list styles, and this screen's style isn't pinned.
                Button {
                    withAnimation(reduceMotion ? nil : .default) { showingGone.toggle() }
                } label: {
                    HStack {
                        Text("Gone · \(gone.cardCount) \(gone.cardCount == 1 ? "card" : "cards")")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(showingGone ? 90 : 0))
                            .font(.caption2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Gone, \(gone.cardCount) \(gone.cardCount == 1 ? "card" : "cards")")
                .accessibilityHint(showingGone ? "Collapses the list" : "Expands the list")
            }
        }
    }

    /// "Sold 4 Mar for $180" / "Gone 4 Mar" when there was no cash figure (a trade or a gift).
    private func goneCaption(_ entry: CollectionEntry) -> String {
        let when = (entry.soldAt ?? Date()).formatted(.dateTime.day().month(.abbreviated))
        guard let got = entry.soldFor, !hidesPrices else { return entry.soldFor == nil ? "Gone \(when)" : "Sold \(when)" }
        // What it sold for, in the display currency (converted if typed in the other one).
        return "Sold \(when) for \(MoneyContext.current.text(MoneyContext.current.money(got, entry.currencyValue)))"
    }

    @ViewBuilder
    private func entriesSection(_ entries: [CollectionEntry], header: String?, showDivider: Bool) -> some View {
        if !entries.isEmpty {
            // An open divider shows the tops of its cards; search results and the whole tin are lists.
            let tops = isDivider && searchText.isEmpty
            let turns = tops ? Dictionary(entries.prefix(12).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) : [:]
            Section {
                ForEach(entries) { entry in
                    row(entry, showDivider: showDivider, tops: tops, turn: turns[entry.id])
                        .listRowInsets(tops ? EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16) : nil)
                }
                if tops, !isSelecting { TinLip().padding(.horizontal, 12).flushRow() }
            } header: {
                if let header { Text(header) }
            }
        }
    }

    @ViewBuilder private var searchResults: some View {
        let matches = scope.filter { searchIndex.matches($0, query: searchText, store: store) }
        if matches.isEmpty {
            ContentUnavailableView {
                Label("No matches for “\(searchText)” here", systemImage: "magnifyingglass")
            } description: {
                Text("Your tin only searches cards you own — the Search tab covers the whole catalog.")
            }
        } else {
            entriesSection(sortedAll(matches), header: nil, showDivider: group == nil)
        }
    }

    // What a tap does is a MODE, set in the toolbar's View menu — details (push the card) or edit
    // (open its sheet). It used to be a per-row Edit chip, which taxed every row's width forever
    // to serve a verb used on a handful of them, and squeezed the card name to do it. Selection
    // mode still outranks both: there, the tap belongs to the tick.
    @ViewBuilder
    private func row(_ entry: CollectionEntry, showDivider: Bool, tops: Bool, turn: Int?) -> some View {
        let content = rowContent(entry, showDivider: showDivider, tops: tops, turn: turn)
        // A NavigationLink row owns its own tap, so in selection mode it eats the tick instead of
        // toggling — the row has to be a plain, selectable row while selecting. `.tag` pins the
        // selection identity either way rather than leaving it to be inferred.
        //
        // Edit mode is a Button, not a link: no chevron, which is the honest signal that this tap
        // does not go anywhere.
        Group {
            if isSelecting {
                content
            } else if rowTap == .edit {
                // ⚠️ `.contentShape` is NOT decoration. A `.plain` Button hit-tests only where its
                // label actually DREW, and this row is mostly gap: the HStack's `Spacer` between the
                // name and the price is the widest thing in it, and the middle of a row is where a
                // thumb naturally lands. Without this, tapping a row read as broken (device, iOS 27,
                // 2026-08-12) — "I first thought it was not working, because by default I tap in the
                // blank area." A NavigationLink never had the problem: it shapes the whole row itself.
                //
                // iOS 26 hit-tested the gap anyway, so the simulator on this Mac says this line does
                // nothing. It is load-bearing on 27. Same lesson as #158, one layer down.
                Button { editingEntry = entry } label: { content.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit this entry")
            } else {
                NavigationLink(value: CardID(raw: entry.cardId, highlight: CardHighlight(entry: entry))) { content }
            }
        }
        .tag(entry.id)
        // Reveal-then-tap IS the confirmation (Notes/Reminders): a dialog after the swipe made the
        // row vanish, come back, and ask again. No full swipe, so it can't fire by accident.
        .swipeActions(allowsFullSwipe: false) {
            Button("Remove", role: .destructive) {
                Task { await model.deleteEntry(id: entry.id) }
            }
            // Beside Remove, because Remove is what people used to press for this — and it
            // erased the card, its cost basis and any record the sale ever happened.
            Button { sellingEntry = entry } label: { Label("Sold", systemImage: "bag") }
                .tint(.indigo)
        }
        .swipeActions(edge: .leading) {
            Button { editingEntry = entry } label: { Label("Edit", systemImage: "pencil") }
            // On the swipe as well as in the context menu, because a long press is invisible —
            // the same reason edit is a mode you can see. Printing one card's label is the common case
            // (you added a card; the other 39 on the sheet are already stuck on sleeves), not the
            // rare one, so it does not get to hide.
            Button { printLabel(for: entry) } label: { Label("Label", systemImage: "qrcode") }
                .tint(.teal)
        }
        .contextMenu { entryMenu(entry) }
    }

    @ViewBuilder private func rowContent(_ entry: CollectionEntry, showDivider: Bool, tops: Bool, turn: Int?) -> some View {
        if tops {
            CardTopRow(card: card(entry.cardId), entry: entry, value: model.entryMoney(entry),
                       delta: deltaRecord(entry), risen: isOpen, turn: turn)
        } else {
            CollectionEntryRow(
                card: try? store.card(id: entry.cardId),
                entry: entry,
                dividerName: showDivider
                    ? model.groups.first(where: { $0.id == entry.groupId })?.name : nil,
                value: model.entryMoney(entry),
                delta: deltaRecord(entry))
        }
    }

    /// The long-press menu, shared by list rows, grid tiles and a deck's piles.
    @ViewBuilder private func entryMenu(_ entry: CollectionEntry) -> some View {
        Button { editingEntry = entry } label: { Label("Edit entry", systemImage: "pencil") }
        // The one edit common enough to deserve skipping the form entirely: pulling a second
        // identical card out of a pack cost a tap, a mode switch, a sheet, a stepper and Save.
        Button { Task { await model.addCopy(entry) } } label: {
            Label("Add another copy", systemImage: "plus")
        }
        Button { printLabel(for: entry) } label: { Label("Print label", systemImage: "qrcode") }
        Button { sellingEntry = entry } label: { Label("Sold or traded…", systemImage: "bag") }
    }

    // MARK: grid (#193)

    private static let gridColumns = [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)]

    /// The cards as art, the way the set and Pokédex grids show them — a ScrollView, not the List:
    /// a List row can't hold a grid of independent links. No swipe actions here, so everything
    /// they offer is on the long press, and Select switches back to the list to tick rows.
    private var gridBody: some View {
        ScrollView {
            if let group, isDivider { VStack(spacing: 0) { dividerTop(group) } }
            LazyVStack(alignment: .leading, spacing: 16) {
                if !isDivider { plaque }
                if let group, group.isDeck {
                    DeckSummaryRows(model: model, store: store, deck: group, screen: $deckScreen)
                }
                if filter.isActive { filterSummary }
                if let group {
                    gridSection(sortedAll(visible(model.entries(in: group.id))), header: nil)
                } else {
                    gridSection(sortedAll(visible(model.ungroupedEntries)), header: "No divider")
                    gridSection(sortedAll(visible(model.entries.filter { !$0.groupId.isEmpty })),
                                header: "Behind dividers")
                }
            }
            .padding()
        }
    }

    @ViewBuilder private func gridSection(_ entries: [CollectionEntry], header: String?) -> some View {
        if !entries.isEmpty {
            if let header {
                Text(header).font(.headline).padding(.top, 4)
            }
            LazyVGrid(columns: Self.gridColumns, spacing: 12) {
                ForEach(entries) { entry in tile(entry) }
            }
        }
    }

    @ViewBuilder private func tile(_ entry: CollectionEntry) -> some View {
        let content = EntryTile(card: card(entry.cardId), entry: entry,
                                value: model.entryMoney(entry), delta: deltaRecord(entry))
        Group {
            if rowTap == .edit {
                Button { editingEntry = entry } label: { content }
                    .accessibilityHint("Edit this entry")
            } else {
                NavigationLink(value: CardID(raw: entry.cardId, highlight: CardHighlight(entry: entry))) { content }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { entryMenu(entry) }
    }

    /// The delta matching what this entry actually is — resolved by the same ladder as its value
    /// (`GroupStats.unitPrice`) so the change tracks the price the row shows, not the raw market.
    private func deltaRecord(_ entry: CollectionEntry) -> DeltaRecord? {
        GroupStats.unitDelta(entry, records: model.deltasByCard[entry.cardId] ?? [],
                             price: model.prices[entry.cardId])
    }

    private func sortedAll(_ entries: [CollectionEntry]) -> [CollectionEntry] {
        // `model.entryValue`, the figure the row prints — an entry the catalog can't price
        // exactly says "no data" and sorts last, rather than sitting mid-list on a hidden estimate.
        // One catalog query for the whole list, and only when this sort needs it.
        let dex = sort == .dex
            ? ((try? store.dexIds(forCards: Array(Set(entries.map(\.cardId))))) ?? [:]).compactMapValues { $0.min() }
            : [:]
        return TinSorting.sorted(entries, by: sort, card: card,
                                 setDate: { searchIndex.releaseDate(setId: $0, store: store) },
                                 value: model.entryValue, dex: { dex[$0] })
    }

    private func card(_ cardId: String) -> CardRecord? { searchIndex.card(id: cardId, store: store) }

    /// The entries the filter lets through. Search deliberately bypasses this: "do I own this?"
    /// must not be answered "no" by a filter you forgot was on.
    private func visible(_ entries: [CollectionEntry]) -> [CollectionEntry] {
        filter.isActive ? entries.filter { filter.admits($0, card: card($0.cardId)) } : entries
    }

    /// What Select All ticks and what the summary counts: the cards on screen, so "filter to
    /// Psychic → Select All → Move to…" files exactly the Psychic ones (#193's whole point).
    private var visibleScope: [CollectionEntry] { visible(scope) }

    private func cardName(_ entry: CollectionEntry) -> String {
        searchIndex.name(for: entry, store: store)
    }

    /// This row's labels — `qty` of them, not one. A label identifies a physical card, so three
    /// copies behind one entry are three stickers. The start-position picker still runs, which is
    /// the whole point: one label lands on the next free slot of a part-used sheet.
    private func printLabel(for entry: CollectionEntry) {
        app?.labelRequest = LabelPrintRequest(title: cardName(entry), entries: [entry])
    }
}

private extension View {
    /// A list row that is part of the drawing: edge to edge, with no line under it.
    func flushRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// An open divider lies on the screen itself, edge to edge; every other list here keeps its groups.
private struct DividerListStyle: ViewModifier {
    let isDivider: Bool

    func body(content: Content) -> some View {
        if isDivider {
            // The system's least row height would leave a gap between the tabs and their sheet.
            content.listStyle(.plain).environment(\.defaultMinListRowHeight, 1)
        } else {
            content
        }
    }
}

/// One owned entry as a grid tile: art, a ×N badge when the row holds copies, name, value and
/// change — the list row's facts, stacked.
private struct EntryTile: View {
    let card: CardRecord?
    let entry: CollectionEntry
    let value: Money?
    let delta: DeltaRecord?

    var body: some View {
        VStack(spacing: 4) {
            CardImageView(card: card, quality: "low")
                .overlay(alignment: .topTrailing) {
                    if entry.qty > 1 {
                        Text("×\(entry.qty)")
                            .font(.caption2.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.thinMaterial, in: Capsule())
                            .padding(4)
                    }
                }
            Text(card?.name ?? entry.cardId).font(.caption).lineLimit(1)
            HStack(spacing: 4) {
                PriceLabel(money: value)
                DeltaBadge(record: delta)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
