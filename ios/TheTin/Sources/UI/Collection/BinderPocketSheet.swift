import SwiftUI

/// One pocket: what's in it or what belongs there, and what you can do about it.
struct BinderPocketSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    let binderId: String
    let index: Int

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss
    @State private var printings: [CardVariant] = []

    var body: some View {
        NavigationStack {
            if let binder = model.place(binderId) {
                let pockets = BinderPages.pockets(binder, entries: model.entries)
                let pocket = pockets.indices.contains(index) ? pockets[index] : BinderPocket(index: index)
                Group {
                    if pocket.isEmpty {
                        BinderCardPicker(model: model, store: store, binderId: binderId, start: index)
                    } else {
                        details(binder, pocket)
                    }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func details(_ binder: Place, _ pocket: BinderPocket) -> some View {
        List {
            Section { summary(binder, pocket) }
            if !binder.isDigitalOnly { filing(binder, pocket) }
            if let planned = pocket.planned {
                Section {
                    Picker("Printing", selection: printing(planned)) {
                        Text("Any").tag(CardVariant?.none)
                        ForEach(options(planned)) { Text($0.label).tag(CardVariant?.some($0)) }
                    }
                } footer: {
                    Text("Choose one and only that printing fills this \(binder.spotWord).")
                }
            }
            Section {
                NavigationLink(pocket.planned == nil ? "Choose the card for this \(binder.spotWord)" : "Choose another card") {
                    BinderCardPicker(model: model, store: store, binderId: binderId, start: index)
                }
                if pocket.planned != nil {
                    Button("Empty this \(binder.spotWord)", role: .destructive) { edit { $0.place(nil, at: index) } }
                    if model.canPushCards(in: binder, at: index) {
                        Button("Take it out and close the gap", role: .destructive) { edit { $0.closeGap(at: index) } }
                    }
                }
            } footer: {
                if pocket.planned != nil { Text("This changes the plan. Cards in your tin aren't touched.") }
            }
        }
        .navigationTitle(binder.title(ofPocket: index))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: pocket.planned?.cardId) { await loadPrintings(pocket.planned?.cardId) }
    }

    @ViewBuilder private func summary(_ binder: Place, _ pocket: BinderPocket) -> some View {
        let card = pocket.cardId.flatMap { try? store.card(id: $0) }
        let setName = card.flatMap { try? store.set(id: $0.setId) }?.name
        HStack(alignment: .top, spacing: 14) {
            CardImageView(card: card, quality: "low").frame(width: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(card?.name ?? pocket.cardId ?? "Card").font(.headline)
                Text([setName, card.map { "#\($0.number)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(status(binder, pocket)).font(.subheadline)
                if pocket.holdsAnotherCard, let planned = pocket.planned {
                    Text("Planned for this \(binder.spotWord): \(name(planned.cardId))").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if let id = pocket.cardId, card != nil {
            // Through the app's own card route: it opens on the Tin, behind this sheet.
            Button("See the card") { dismiss(); app?.openCard(id: id) }
        }
        if pocket.isMissing, let id = pocket.planned?.cardId, let wants {
            Button { wants.toggle(id) } label: {
                Label(wants.isWanted(id) ? "On your wishlist" : "Add to wishlist",
                      systemImage: wants.isWanted(id) ? "heart.fill" : "heart")
            }
        }
    }

    private func status(_ binder: Place, _ pocket: BinderPocket) -> String {
        if pocket.isFiled { return "Your copy is in this \(binder.spotWord)" }
        return pocket.isMissing ? "You don't have this one yet" : "In your tin"
    }

    /// A real binder's pocket, or a spot in a display case: put a copy you own in it, or take one out.
    @ViewBuilder private func filing(_ binder: Place, _ pocket: BinderPocket) -> some View {
        if pocket.isFiled, let copy = pocket.copy {
            Section {
                Button("Take it out of this \(binder.spotWord)") {
                    dismiss()
                    Task { await model.file(copy, at: PlaceRef(placeId: binder.id)) }
                }
            }
        } else if let planned = pocket.planned {
            let copies = BinderCheck.unpocketedCopies(of: planned.cardId, binder: binder.id, entries: model.entries)
                .filter { BinderPages.fits($0, planned) }
            if !copies.isEmpty {
                Section {
                    if BinderCheck.interchangeable(copies) {
                        Button("File your copy here") { file(copies[0], in: binder) }
                    } else {
                        ForEach(copies) { copy in
                            Button(BinderCheckView.describe(copy, model: model)) { file(copy, in: binder) }
                        }
                    }
                } header: {
                    if !BinderCheck.interchangeable(copies) { Text("Which copy goes in this \(binder.spotWord)?") }
                }
            }
        }
    }

    private func file(_ copy: CollectionEntry, in binder: Place) {
        var result = FilingResult()
        let ref = PlaceRef(placeId: binder.id, page: index / binder.perPage, pocket: index % binder.perPage)
        BinderCheck.file(copy, at: ref, into: &result)
        dismiss()
        Task {
            await model.applyFiling(result, message: "Filed \(name(copy.cardId)) in \(binder.name)")
        }
    }

    private func edit(_ change: @escaping (inout PocketPlan) -> Void) {
        dismiss()
        Task { await model.editPlan(of: binderId, change) }
    }

    private func name(_ cardId: String) -> String { (try? store.card(id: cardId))?.name ?? cardId }

    // MARK: Printing

    private func printing(_ planned: PlannedCard) -> Binding<CardVariant?> {
        Binding(get: { planned.variant.flatMap(CardVariant.init(rawValue:)) },
                set: { new in
                    Task {
                        await model.editPlan(of: binderId) {
                            $0.place(PlannedCard(cardId: planned.cardId, variant: new?.rawValue), at: index)
                        }
                    }
                })
    }

    /// What the catalog lists for the card, plus the one already chosen if it lists that no longer.
    private func options(_ planned: PlannedCard) -> [CardVariant] {
        let chosen = planned.variant.flatMap(CardVariant.init(rawValue:))
        return printings + (chosen.map { printings.contains($0) ? [] : [$0] } ?? [])
    }

    private func loadPrintings(_ cardId: String?) async {
        guard let cardId else { printings = []; return }
        let store = self.store
        let rows = await Task.detached { (try? store.variantPrices(cardId: cardId)) ?? [] }.value
        var seen = Set<CardVariant>()
        printings = rows.compactMap { CardVariant(rawValue: $0.printing) }.filter { seen.insert($0).inserted }
    }
}

/// Find a card and put it in a pocket. Stays open and moves on to the next empty pocket, so a page
/// can be laid out in one go.
struct BinderCardPicker: View {
    let model: CollectionModel
    let store: CatalogStore
    let binderId: String
    let start: Int
    @State private var next: Int?
    /// A display case has no next page: every spot has a card now.
    @State private var isFull = false

    private var index: Int { next ?? start }

    var body: some View {
        if let binder = model.place(binderId) {
            let plan = binder.plan ?? PocketPlan()
            let push = model.canPushCards(in: binder, at: index)
                ? BinderPages.moveSummary(plan, at: index, perPage: binder.perPage) : nil
            // Cards already kept in the case can go straight in a spot nothing else is planned for.
            let loose = binder.isCase && plan[index] == nil ? BinderPages.loose(binder, entries: model.entries) : []
            CatalogCardSearch(store: store) {
                if !loose.isEmpty {
                    Section("Already in \(binder.name)") {
                        ForEach(loose) { copy in looseRow(copy, in: binder) }
                    }
                }
                if isFull {
                    Label("Placed. Every spot has a card now.", systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let push {
                    Text("Put here replaces the card planned for this pocket. Push along makes room instead: \(push).")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if next != nil {
                    Label("Placed. This is the next empty \(binder.spotWord).", systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } actions: { card in
                VStack(spacing: 6) {
                    Button("Put here") { place(card, pushing: false) }.buttonStyle(.borderedProminent)
                    if push != nil { Button("Push along") { place(card, pushing: true) }.buttonStyle(.bordered) }
                }
                .controlSize(.small)
            }
            .navigationTitle(binder.title(ofPocket: index))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func place(_ card: CardRecord, pushing: Bool) {
        let at = index
        Task {
            let planned = PlannedCard(cardId: card.id)
            guard await model.editPlan(of: binderId, {
                if pushing { $0.insert(planned, at: at) } else { $0.place(planned, at: at) }
            }) else { return }
            if let place = model.place(binderId), place.isCase { return advance(in: place, from: at) }
            let plan = model.place(binderId)?.plan ?? PocketPlan()
            var free = at + 1
            while plan[free] != nil { free += 1 }
            next = free
        }
    }

    private func advance(in place: Place, from at: Int) {
        if let free = DisplayCase.nextFree(after: at, in: place, entries: model.entries) { next = free } else { isFull = true }
    }

    private func looseRow(_ copy: CollectionEntry, in place: Place) -> some View {
        let card = try? store.card(id: copy.cardId)
        return HStack(spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 44)
            RowWithTrailing {
                Text(card?.name ?? copy.cardId).rowName(lines: 1)
                if copy.qty > 1 { Text("×\(copy.qty)").foregroundStyle(.secondary) }
            } trailing: {
                Button("Put here") {
                    let at = index
                    var result = FilingResult()
                    BinderCheck.file(copy, at: PlaceRef(placeId: place.id, page: 0, pocket: at), into: &result)
                    Task {
                        guard await model.applyFiling(result, message: "Placed \(card?.name ?? "the card") in \(place.name)")
                        else { return }
                        advance(in: place, from: at)
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }
}

/// Search the whole catalog by name, set or number, with a button or two on each result.
struct CatalogCardSearch<Top: View, Actions: View>: View {
    let store: CatalogStore
    @ViewBuilder let top: () -> Top
    @ViewBuilder let actions: (CardRecord) -> Actions
    @State private var text = ""
    @State private var results: [CardRecord] = []
    /// setId → "Set name · 1999", what tells sixty Charizards apart. Read once.
    @State private var captions: [String: String] = [:]

    var body: some View {
        List {
            top()
            ForEach(results) { card in
                HStack(spacing: 12) {
                    CardImageView(card: card, quality: "low").frame(width: 44)
                    RowWithTrailing {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(card.name).rowName(lines: 1)
                            Text([captions[card.setId], "#\(card.number)"].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } trailing: {
                        actions(card)
                    }
                }
            }
        }
        .overlay {
            if results.isEmpty {
                if text.isEmpty {
                    ContentUnavailableView("Find a card", systemImage: "magnifyingglass",
                                           description: Text("Search by name, set or number."))
                } else {
                    ContentUnavailableView.search(text: text)
                }
            }
        }
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Card name")
        .task { captions = await Self.captions(store) }
        .task(id: text) { results = await Self.search(text, store) }
    }

    private static func search(_ text: String, _ store: CatalogStore) async -> [CardRecord] {
        let query = SearchQuery.parse(text)
        guard !query.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) { (try? store.search(query)) ?? [] }.value
    }

    private static func captions(_ store: CatalogStore) async -> [String: String] {
        await Task.detached(priority: .userInitiated) {
            var out: [String: String] = [:]
            for set in (try? store.sets()) ?? [] {
                let year = String((set.releaseDate ?? "").prefix(4))
                out[set.id] = year.isEmpty ? set.name : "\(set.name) · \(year)"
            }
            return out
        }.value
    }
}
