import PhotosUI
import SwiftUI

/// Make a binder, or change one: its name, page size and cover, and what a new one starts with.
struct BinderEditSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    /// nil = a new binder.
    let binder: Place?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Place
    @State private var start = BinderStart()
    @State private var pickerItem: PhotosPickerItem?
    @State private var photoFailed = false
    @State private var working = false

    init(model: CollectionModel, store: CatalogStore, binder: Place?) {
        self.model = model; self.store = store; self.binder = binder
        _draft = State(initialValue: binder ?? Place(
            id: UUID().uuidString, name: "", kind: .binder, shape: .default,
            sortOrder: (model.places.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date(), digital: true))
    }

    private var rows: Binding<Int> { side(\.rows) }
    private var cols: Binding<Int> { side(\.cols) }
    private func side(_ key: WritableKeyPath<BinderShape, Int>) -> Binding<Int> {
        Binding(get: { (draft.shape ?? .default)[keyPath: key] },
                set: { var s = draft.shape ?? .default; s[keyPath: key] = $0; draft.shape = s })
    }

    private var hasFiledCards: Bool { !model.entries(atPlace: draft.id).isEmpty }
    /// A new binder left unnamed takes the name of what it was filled from.
    private var name: String {
        let typed = draft.name.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? (binder == nil ? start.suggestedName : "") : typed
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(binder == nil && !start.suggestedName.isEmpty ? start.suggestedName : "Name", text: $draft.name)
                }
                if binder == nil {
                    BinderStartFields(start: $start, model: model, store: store)
                }
                Section {
                    Stepper("Rows: \(rows.wrappedValue)", value: rows, in: BinderShape.range)
                    Stepper("Columns: \(cols.wrappedValue)", value: cols, in: BinderShape.range)
                } header: { Text("Pockets per page") } footer: {
                    if binder?.plan != nil {
                        Text("Planned cards keep their order and move onto the new pages."
                             + (hasFiledCards ? " Cards filed in a pocket stay recorded in that page and pocket." : ""))
                    }
                }
                cover
                Section {
                    Toggle("I keep cards in this binder", isOn: Binding(
                        get: { !draft.isDigitalOnly }, set: { draft.digital = $0 ? nil : true }))
                        .disabled(hasFiledCards && !draft.isDigitalOnly)
                } footer: {
                    Text(draft.isDigitalOnly
                         ? "Only in the app. One card can be in as many binders as you like."
                         : "A real binder: you can file your copies in its pockets, and it's listed under Places.")
                }
            }
            .navigationTitle(binder == nil ? "New binder" : "Edit binder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button(binder == nil ? "Create" : "Save") { save() }.disabled(name.isEmpty || !start.isReady)
                    }
                }
            }
            .interactiveDismissDisabled(working)
            .onChange(of: pickerItem) { _, item in if let item { loadPhoto(item) } }
            .alert("Couldn't use that photo", isPresented: $photoFailed) { Button("OK", role: .cancel) {} }
        }
    }

    // MARK: Cover

    private var cover: some View {
        Section("Cover") {
            HStack(alignment: .top, spacing: 16) {
                SavedBinderCover(binder: named(draft), store: store).frame(width: 110)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                    ForEach(DividerPalette.colors.indices, id: \.self) { swatch($0) }
                }
            }
            NavigationLink("Use a card's art") {
                BinderCoverCardPicker(store: store, planned: planned) { id in change { $0.cardId = id; $0.photo = nil } }
            }
            PhotosPicker("Use your own photo", selection: $pickerItem, matching: .images)
            if draft.cover?.cardId != nil || draft.cover?.photo != nil {
                Button("Plain cover") { change { $0.cardId = nil; $0.photo = nil } }
            }
        }
    }

    private static let colorNames = ["Manila", "Sky", "Sage", "Clay", "Plum", "Sand", "Teal", "Rose"]

    private func swatch(_ i: Int) -> some View {
        let chosen = SavedBinderCover.color(draft) == DividerPalette.colors[i]
        return Button { change { $0.color = i } } label: {
            Circle().fill(DividerPalette.colors[i]).frame(width: 32, height: 32)
                .overlay { if chosen { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black.opacity(0.7)) } }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)   // without it, one tap in a Form row fires every button in the row
        .accessibilityLabel(Self.colorNames.indices.contains(i) ? Self.colorNames[i] : "Color \(i + 1)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var planned: [String] {
        var seen = Set<String>()
        return (draft.plan?.slots ?? []).compactMap { $0?.cardId }.filter { seen.insert($0).inserted }
    }

    private func change(_ edit: (inout BinderCover) -> Void) {
        var c = draft.cover ?? BinderCover()
        edit(&c)
        draft.cover = c.isEmpty ? nil : c
    }

    private func loadPhoto(_ item: PhotosPickerItem) {
        let id = draft.id
        Task {
            defer { pickerItem = nil }
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data),
                  let file = try? PhotoStore.live().save(image, entryId: id) else { photoFailed = true; return }
            change { $0.photo = file; $0.cardId = nil }
        }
    }

    private func named(_ place: Place) -> Place {
        var p = place
        p.name = name
        return p
    }

    // MARK: Saving

    private func save() {
        working = true
        Task {
            var saved = named(draft)
            if let binder {
                // The plan may have changed underneath (sync, another device): this sheet doesn't
                // edit it, so it must not write its old copy back.
                saved.plan = model.place(binder.id)?.plan
                saved.pages = model.place(binder.id)?.pages
            } else {
                let blocks = await start.cards(model: model, store: store)
                var plan = PocketPlan()
                for block in blocks { plan.append(block, onNewPageOf: start.newPagePerSet ? saved.perPage : nil) }
                saved.plan = plan.isEmpty ? nil : plan
            }
            let ok = await model.savePlace(saved)
            working = false
            if ok { dismiss() }
        }
    }
}

/// Any card's art for a cover: the binder's own cards first, the whole catalog by search.
private struct BinderCoverCardPicker: View {
    let store: CatalogStore
    let planned: [String]
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searching = false

    var body: some View {
        Group {
            if planned.isEmpty || searching {
                CatalogCardSearch(store: store) { EmptyView() } actions: { card in
                    Button("Use") { pick(card.id) }.buttonStyle(.borderedProminent).controlSize(.small)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                        ForEach(planned, id: \.self) { id in
                            let card = try? store.card(id: id)
                            Button { pick(id) } label: { CardImageView(card: card, quality: "low") }
                                .buttonStyle(.plain)
                                .accessibilityLabel(card?.name ?? "Card")
                        }
                    }
                    .padding()
                }
                .toolbar { Button("Search all cards") { searching = true } }
            }
        }
        .navigationTitle("Cover card")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ id: String) { onPick(id); dismiss() }
}

// MARK: - What a binder is filled from

/// Where a run of cards comes from: whole sets, every card of a Pokémon, or a divider.
struct BinderStart: Equatable {
    enum Source: String, CaseIterable, Identifiable {
        case nothing = "Empty", sets = "Sets", pokemon = "A Pokémon", divider = "A divider"
        var id: String { rawValue }
    }
    var source: Source = .nothing
    var sets: [SetRecord] = []
    var reverseHolos = false
    var newPagePerSet = true
    var pokemon: PokemonRecord?
    var dividerId: String?
    var dividerName = ""

    var isReady: Bool {
        switch source {
        case .nothing: true
        case .sets: !sets.isEmpty
        case .pokemon: pokemon != nil
        case .divider: dividerId != nil
        }
    }

    var suggestedName: String {
        switch source {
        case .nothing: ""
        case .sets: sets.count == 1 ? sets[0].name : ""
        case .pokemon: pokemon?.name ?? ""
        case .divider: dividerName
        }
    }

    /// One run per set, or a single run. Read off the main actor: a master set is hundreds of rows.
    @MainActor func cards(model: CollectionModel, store: CatalogStore) async -> [[PlannedCard?]] {
        switch source {
        case .nothing: return []
        case .sets:
            let ids = sets.map(\.id), reverse = reverseHolos
            return await Task.detached(priority: .userInitiated) {
                ids.map { id in
                    let cards = (try? store.cards(inSet: id)) ?? []
                    let priced = reverse ? (try? store.variantPrices(cardIds: cards.map(\.id))) ?? [:] : [:]
                    return BinderStarter.cards(cards, reverseHolo: BinderStarter.reverseHoloEligible(priced))
                }
            }.value
        case .pokemon:
            guard let dex = pokemon?.dexId else { return [] }
            return await Task.detached(priority: .userInitiated) {
                [BinderStarter.cards((try? store.cards(forDex: dex)) ?? [])]
            }.value
        case .divider:
            guard let dividerId else { return [] }
            let entries = model.entries(in: dividerId)
            let ids = Array(Set(entries.map(\.cardId)))
            return await Task.detached(priority: .userInitiated) {
                let records = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let dates = Dictionary(((try? store.sets()) ?? []).map { ($0.id, $0.releaseDate) }, uniquingKeysWith: { a, _ in a })
                let sorted = TinSorting.sorted(entries, by: .setOldest, card: { records[$0] },
                                               setDate: { dates[$0] ?? nil }, value: { _ in nil })
                return [BinderStarter.copies(sorted)]
            }.value
        }
    }
}

struct BinderStartFields: View {
    @Binding var start: BinderStart
    let model: CollectionModel
    let store: CatalogStore
    /// Adding to a binder that exists: "Empty" would add nothing.
    var offersNothing = true

    var body: some View {
        Section {
            Picker("Fill it with", selection: $start.source) {
                ForEach(BinderStart.Source.allCases.filter { offersNothing || $0 != .nothing }) { Text($0.rawValue).tag($0) }
            }
            switch start.source {
            case .nothing:
                EmptyView()
            case .sets:
                NavigationLink {
                    BinderSetPicker(store: store, chosen: $start.sets)
                } label: {
                    LabeledContent("Sets", value: start.sets.isEmpty ? "Choose"
                                   : start.sets.count == 1 ? start.sets[0].name : "\(start.sets.count) sets")
                }
                Toggle("Include reverse holos", isOn: $start.reverseHolos)
                if start.sets.count > 1 { Toggle("Start each set on a new page", isOn: $start.newPagePerSet) }
            case .pokemon:
                NavigationLink {
                    BinderPokemonPicker(store: store, chosen: $start.pokemon)
                } label: {
                    LabeledContent("Pokémon", value: start.pokemon?.name ?? "Choose")
                }
            case .divider:
                Picker("Divider", selection: Binding(
                    get: { start.dividerId },
                    set: { id in
                        start.dividerId = id
                        start.dividerName = model.groups.first { $0.id == id }?.name ?? ""
                    })) {
                    Text("Choose").tag(String?.none)
                    ForEach(model.groups) { Text($0.name).tag(String?.some($0.id)) }
                }
            }
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        switch start.source {
        case .nothing: "Start with an empty page and choose each card yourself."
        case .sets: "Every card in the set, in order, one pocket each. Pick several sets for a whole series."
        case .pokemon: "Every card of one Pokémon, from every set."
        case .divider: "The cards behind it, by set. Nothing in your tin moves."
        }
    }
}

/// Add more cards to the end of a binder.
struct BinderAddCardsSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    let binderId: String
    @Environment(\.dismiss) private var dismiss
    @State private var start = BinderStart(source: .sets)
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form { BinderStartFields(start: $start, model: model, store: store, offersNothing: false) }
                .navigationTitle("Add cards")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                    ToolbarItem(placement: .confirmationAction) {
                        if working { ProgressView() } else { Button("Add") { add() }.disabled(!start.isReady) }
                    }
                }
                .interactiveDismissDisabled(working)
        }
    }

    private func add() {
        guard let binder = model.place(binderId) else { return }
        working = true
        Task {
            let blocks = await start.cards(model: model, store: store)
            // Behind everything already in the binder, filed copies with no plan included.
            let used = (BinderPages.pockets(binder, entries: model.entries).last { !$0.isEmpty }?.index ?? -1) + 1
            let ok = await model.editPlan(of: binderId) { plan in
                let gap = used - plan.slots.count
                var next = blocks
                if gap > 0, !next.isEmpty { next[0] = pad(next[0], used: used, planned: plan.slots.count, perPage: binder.perPage) }
                for (i, block) in next.enumerated() {
                    plan.append(block, onNewPageOf: start.newPagePerSet && !(gap > 0 && i == 0) ? binder.perPage : nil)
                }
            }
            working = false
            if ok { dismiss() }
        }
    }

    private func pad(_ cards: [PlannedCard?], used: Int, planned: Int, perPage: Int) -> [PlannedCard?] {
        let at = start.newPagePerSet ? (used + perPage - 1) / perPage * perPage : used
        return Array(repeating: nil, count: at - planned) + cards
    }
}

/// Sets under their series, several at a time. Newest first, as Browse lists them.
private struct BinderSetPicker: View {
    let store: CatalogStore
    @Binding var chosen: [SetRecord]
    @State private var sets: [SetRecord] = []
    @State private var search = ""

    var body: some View {
        let shown = search.isEmpty ? sets : sets.filter { $0.name.localizedCaseInsensitiveContains(search) }
        let eras = shown.reduce(into: [String]()) { out, s in
            let era = s.era ?? "Other"
            if !out.contains(era) { out.append(era) }
        }
        List {
            ForEach(eras, id: \.self) { era in
                let inEra = shown.filter { ($0.era ?? "Other") == era }
                Section {
                    ForEach(inEra) { row($0) }
                } header: {
                    HStack {
                        Text(era)
                        Spacer()
                        let all = inEra.allSatisfy(chosen.contains)
                        Button(all ? "Clear" : "Choose all") {
                            let rest = chosen.filter { !inEra.contains($0) }
                            choose(all ? rest : rest + inEra)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Set name")
        .overlay { if shown.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) } }
        .navigationTitle("Sets")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let store = self.store
            sets = await Task.detached { (try? store.sets()) ?? [] }.value
        }
    }

    private func row(_ set: SetRecord) -> some View {
        let on = chosen.contains(set)
        return Button {
            choose(on ? chosen.filter { $0 != set } : chosen + [set])
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(set.name)
                    Text([String((set.releaseDate ?? "").prefix(4)), "\(set.total) cards"].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Kept oldest first, the order they go in the binder.
    private func choose(_ new: [SetRecord]) {
        chosen = new.sorted { ($0.releaseDate ?? "9999", $0.name) < ($1.releaseDate ?? "9999", $1.name) }
    }
}

private struct BinderPokemonPicker: View {
    let store: CatalogStore
    @Binding var chosen: PokemonRecord?
    @Environment(\.dismiss) private var dismiss
    @State private var all: [PokemonRecord] = []
    @State private var search = ""

    var body: some View {
        List(search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }) { p in
            Button { chosen = p; dismiss() } label: {
                LabeledContent(p.name, value: "#\(p.dexId)").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .searchable(text: $search, prompt: "Pokémon")
        .navigationTitle("Pokémon")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let store = self.store
            all = await Task.detached { (try? store.pokemon()) ?? [] }.value
        }
    }
}

// MARK: - Import

/// Someone else's binder list, or any list of cards, turned into a binder.
struct BinderImportSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var choosingFile = false
    @State private var working = false
    @State private var failure: String?
    @State private var result: BinderListText.Result?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                if let result { found(result) } else { source }
            }
            .navigationTitle("Import a list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() }
                    else if result == nil {
                        Button("Read") { read(text) }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button("Add binder") { add() }
                            .disabled(result?.list.plan.isEmpty != false || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { picked in
                do {
                    let url = try picked.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    read(try String(contentsOf: url, encoding: .utf8))
                } catch { failure = "That file couldn't be read. It needs to be a CSV or plain text file." }
            }
            .alert("Couldn't read that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    @ViewBuilder private var source: some View {
        Section {
            Button { choosingFile = true } label: { Label("Choose a file", systemImage: "folder") }
        } footer: {
            Text("A binder sent from The Tin keeps every card in its pocket. A spreadsheet from another app goes in line by line.")
        }
        Section {
            TextEditor(text: $text).frame(minHeight: 160)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
        } header: { Text("Or paste a list") } footer: {
            Text("One card per line: name, set, number. For example: Charizard, Base Set, 4/102")
        }
    }

    @ViewBuilder private func found(_ result: BinderListText.Result) -> some View {
        Section {
            TextField("Binder name", text: $name)
            LabeledContent("Cards found", value: "\(result.list.plan.cardCount)")
        } footer: {
            Text("This only makes a binder. Nothing is added to your tin.")
        }
        if !result.unmatched.isEmpty {
            Section("Not found, left out: \(result.unmatched.count)") {
                ForEach(Array(result.unmatched.prefix(100).enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
            }
        }
    }

    private func read(_ text: String) {
        working = true
        let store = self.store
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                BinderListText.read(text, matcher: CardMatcher(store: store))
            }.value
            working = false
            if read.list.plan.isEmpty && read.unmatched.isEmpty { failure = "There are no cards in it."; return }
            name = read.list.name
            result = read
        }
    }

    private func add() {
        guard var list = result?.list else { return }
        list.name = BinderList.cleanName(name)
        working = true
        Task {
            let ok = await model.savePlace(list.place(sortOrder: (model.places.map(\.sortOrder).max() ?? -1) + 1))
            working = false
            if ok { dismiss() }
        }
    }
}
