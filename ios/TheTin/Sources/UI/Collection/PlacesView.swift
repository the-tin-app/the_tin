import SwiftUI

/// Where the cardboard is: binders, the display case, storage boxes (COPIES.md §2). Places are not
/// dividers — a divider is how you think about cards, a place is where they physically sit.
struct PlacesView: View {
    let model: CollectionModel
    let store: CatalogStore
    @State private var adding = false

    var body: some View {
        List {
            if model.places.isEmpty {
                Text("Add your binders, display case and storage boxes, then set where each card is from its edit screen.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.places) { place in
                NavigationLink {
                    PlaceDetailView(model: model, store: store, placeId: place.id)
                } label: {
                    LabeledContent {
                        Text("\(model.entries(atPlace: place.id).reduce(0) { $0 + $1.qty })")
                    } label: {
                        Label(place.name, systemImage: icon(place.kind))
                    }
                }
            }
            .onDelete { idx in
                let ids = idx.map { model.places[$0].id }
                Task { for id in ids { await model.deletePlace(id: id) } }
            }
            let away = model.entries.filter(\.isAwayForGrading)
            if !away.isEmpty {
                Section {
                    NavigationLink { GradingTrackerView(model: model, store: store) } label: {
                        LabeledContent { Text("\(away.count)") } label: {
                            Label("Away for grading", systemImage: "shippingbox")
                        }
                    }
                }
            }
        }
        .navigationTitle("Places")
        .toolbar {
            Button { adding = true } label: { Label("Add place", systemImage: "plus") }
        }
        .sheet(isPresented: $adding) { NavigationStack { PlaceEditor(model: model, place: nil) } }
    }
}

func icon(_ kind: PlaceKind) -> String {
    switch kind {
    case .binder: return "book.closed"
    case .display: return "square.grid.3x3.square"
    case .storage: return "archivebox"
    case .grading: return "shippingbox"
    case .other: return "mappin"
    }
}

struct PlaceEditor: View {
    let model: CollectionModel
    let place: Place?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: PlaceKind = .binder
    @State private var rows = 3
    @State private var cols = 3
    @State private var populated = false

    var body: some View {
        Form {
            TextField("Name (e.g. Binder 1, Display case)", text: $name)
            Picker("Kind", selection: $kind) {
                ForEach(PlaceKind.allCases.filter { $0 != .grading }) { Text($0.label).tag($0) }
            }
            if kind == .binder {
                Section {
                    Stepper("Rows: \(rows)", value: $rows, in: BinderShape.range)
                    Stepper("Columns: \(cols)", value: $cols, in: BinderShape.range)
                } header: { Text("Pockets per page") } footer: {
                    Text("A 9-pocket page is 3 × 3.")
                }
            }
        }
        .navigationTitle(place == nil ? "New place" : "Edit place")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    let shape = BinderShape(rows: rows, cols: cols)
                    Task {
                        if var p = place {
                            p.name = trimmed; p.kind = kind; p.shape = kind == .binder ? shape : nil
                            await model.savePlace(p)
                        } else {
                            _ = await model.createPlace(name: trimmed, kind: kind, shape: shape)
                        }
                        dismiss()
                    }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear {
            guard !populated, let place else { return }
            populated = true
            name = place.name; kind = place.kind
            rows = place.shape?.rows ?? 3; cols = place.shape?.cols ?? 3
        }
    }
}

/// A binder renders as pages of pockets; anything else as a list.
struct PlaceDetailView: View {
    let model: CollectionModel
    let store: CatalogStore
    let placeId: String
    @State private var editing = false
    @State private var checking: BinderScan?
    @State private var noScan = false

    private var place: Place? { model.place(placeId) }

    var body: some View {
        Group {
            if let place {
                let here = model.entries(atPlace: place.id)
                if place.kind == .binder {
                    binder(place, here)
                } else {
                    List(here) { e in cardRow(e) }
                        .overlay { if here.isEmpty { ContentUnavailableView("Nothing here yet", systemImage: icon(place.kind)) } }
                }
            } else {
                ContentUnavailableView("Place deleted", systemImage: "mappin.slash")
            }
        }
        .navigationTitle(place?.name ?? "")
        .toolbar {
            Menu {
                Button("Edit place") { editing = true }
                if place?.kind == .binder {
                    Button("Check against my latest binder scan") { runCheck() }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .sheet(isPresented: $editing) { NavigationStack { PlaceEditor(model: model, place: place) } }
        .sheet(isPresented: Binding(get: { checking != nil }, set: { if !$0 { checking = nil } })) {
            if let scan = checking, let place {
                NavigationStack { BinderCheckView(model: model, store: store, place: place, scan: scan) }
                    .wishlistUndoToast()
            }
        }
        .alert("No recent binder scan", isPresented: $noScan) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Photograph the binder's pages with the binder lens first (Scan → Binder), then check it here. Scans are kept for a day.")
        }
    }

    private func runCheck() {
        guard place != nil, let scan = BinderCache.shared.load() else { noScan = true; return }
        checking = scan
    }

    @ViewBuilder private func binder(_ place: Place, _ here: [CollectionEntry]) -> some View {
        let shape = place.shape ?? .default
        let pocketed = here.filter { $0.place?.pocket != nil }
        let loose = here.filter { $0.place?.pocket == nil }
        let pages = max(1, (pocketed.compactMap { $0.place?.page }.max() ?? 0) + 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(0..<pages, id: \.self) { page in
                    Text("Page \(page + 1)").font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: shape.cols), spacing: 6) {
                        ForEach(0..<(shape.rows * shape.cols), id: \.self) { pocket in
                            let e = pocketed.first { $0.place?.page == page && $0.place?.pocket == pocket }
                            pocketCell(e)
                        }
                    }
                }
                if !loose.isEmpty {
                    Text("In this binder, pocket not recorded").font(.headline)
                    ForEach(loose) { e in cardRow(e) }
                }
            }
            .padding()
        }
    }

    @ViewBuilder private func pocketCell(_ e: CollectionEntry?) -> some View {
        if let e, let card = try? store.card(id: e.cardId) {
            CardImageView(card: card, quality: "low")
                .aspectRatio(0.716, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityLabel(card.name)
        } else {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
                .aspectRatio(0.716, contentMode: .fit)
                .accessibilityLabel("Empty pocket")
        }
    }

    private func cardRow(_ e: CollectionEntry) -> some View {
        let name = (try? store.card(id: e.cardId))?.name ?? e.cardId
        return HStack {
            Text(name)
            Spacer()
            if e.qty > 1 { Text("×\(e.qty)").foregroundStyle(.secondary) }
        }
    }
}

/// The binder against the record, pocket by pocket. Nothing changes without a tap.
struct BinderCheckView: View {
    let model: CollectionModel
    let store: CatalogStore
    let place: Place
    let scan: BinderScan
    @Environment(\.dismiss) private var dismiss
    /// Which binder page (0-based) the scan's first photo is. Guessed from the best match, and
    /// changeable: filing puts cards in pockets by this number.
    @State private var firstPage: Int?
    private var placeId: String { place.id }
    private var start: Int { firstPage ?? BinderCheck.likelyFirstPage(scan: scan, place: place, entries: model.entries) }
    /// Recomputed from the live tin, so a pocket that was just filed reads as a match.
    private var rows: [BinderCheckRow] {
        BinderCheck.compare(scan: scan, place: place, entries: model.entries, firstPage: start)
    }
    @State private var done: Set<String> = []
    /// Rows the last filing handled, so its Undo can bring them back. The app's undo toast sits
    /// under this sheet, so the sheet offers the same undo itself.
    @State private var lastFiled: Set<String> = []

    var body: some View {
        let problems = rows.filter { $0.result != .match && !done.contains($0.id) }
        let matches = rows.filter { $0.result == .match }.count
        let auto = BinderCheck.fileOwned(problems, binder: placeId, entries: model.entries)
        List {
            Section {
                Stepper(value: Binding(get: { start + 1 }, set: { firstPage = max(0, $0 - 1); done = [] }), in: 1...999) {
                    Text(scan.pagesCaptured > 1
                         ? "Your photos are pages \(start + 1)–\(start + scan.pagesCaptured)"
                         : "Your photo is page \(start + 1)")
                }
                LabeledContent("Pockets that match", value: "\(matches)")
                LabeledContent("To look at", value: "\(problems.count)")
            } footer: {
                Text("Pages are counted from the front of the binder. Change this if you started photographing partway through.")
            }
            if !lastFiled.isEmpty, let offer = model.undoable {
                Section {
                    Button {
                        let rows = lastFiled
                        lastFiled = []
                        done.subtract(rows)
                        Task { await model.undoLastDelete() }
                    } label: { Label("Undo: \(offer.message)", systemImage: "arrow.uturn.backward") }
                }
            }
            if !auto.filed.isEmpty {
                Section {
                    Button {
                        fileAll(auto.result, rows: auto.filed)
                    } label: {
                        Label("File all \(auto.filed.count) — your copies go in the pockets they're in",
                              systemImage: "tray.and.arrow.down")
                    }
                } footer: {
                    Text(auto.needsChoice.isEmpty
                         ? "Cards you already have are filed, not added again. You can undo it."
                         : "Cards you already have are filed, not added again. \(auto.needsChoice.count == 1 ? "1 needs" : "\(auto.needsChoice.count) need") you to choose which copy — \(auto.needsChoice.count == 1 ? "it's" : "they're") below.")
                }
            }
            ForEach(problems) { row in
                Section(position(row)) {
                    switch row.result {
                    case .notLogged:
                        let copies = row.seen.map { BinderCheck.unpocketedCopies(of: $0, binder: placeId, entries: model.entries) } ?? []
                        if copies.isEmpty {
                            Text("\(name(row.seen)) is in the binder but not in your tin.")
                            Button("Add it, filed in this pocket") { addSeen(row) }
                        } else if BinderCheck.interchangeable(copies) {
                            Text("You have \(name(row.seen)), but it isn't recorded in a pocket.")
                            Button("File your copy here") { fileCopy(copies[0], row) }
                            Button("It's another copy — add it") { addSeen(row) }.font(.footnote)
                        } else {
                            Text("You have \(copies.reduce(0) { $0 + $1.qty }) copies of \(name(row.seen)) not in a pocket. Which one is this?")
                            ForEach(copies) { c in
                                Button(describe(c)) { fileCopy(c, row) }
                            }
                            Button("None of these — add it") { addSeen(row) }.font(.footnote)
                        }
                    case .mismatch:
                        Text("The photo shows \(name(row.seen)); your tin says \(name(row.expected?.cardId)).")
                        Button("Take \(name(row.expected?.cardId)) out of this pocket") { unfile(row) }
                    case .missing:
                        Text("Your tin says \(name(row.expected?.cardId)) is here, but the pocket looks empty.")
                        Button("Take it out of this pocket") { unfile(row) }
                    case .unread:
                        Text("The scan couldn't read this pocket. Resolve it in the binder lens, then check again.")
                            .foregroundStyle(.secondary)
                    case .match:
                        EmptyView()
                    }
                }
            }
        }
        .navigationTitle("Binder check")
        // Pin the guess once, so filing (which changes what matches) never moves the pages.
        .onAppear { if firstPage == nil { firstPage = BinderCheck.likelyFirstPage(scan: scan, place: place, entries: model.entries) } }
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private func position(_ row: BinderCheckRow) -> String {
        let cols = (model.place(placeId)?.shape ?? .default).cols
        return "Page \(row.page + 1) · row \(row.pocket / cols + 1), col \(row.pocket % cols + 1)"
    }

    private func name(_ id: String?) -> String {
        guard let id else { return "nothing" }
        return (try? store.card(id: id))?.name ?? id
    }

    /// "Holo · NM · PSA 10 · ×2 · in Storage box" — enough to tell copies apart.
    private func describe(_ e: CollectionEntry) -> String {
        let grade = e.gradeValue.map { "\(e.graderValue?.label ?? "PSA") \($0.rawValue.dropFirst(3))" }
        let whereKept = e.place.flatMap { model.place($0.placeId)?.name }.map { "in \($0)" } ?? "no place recorded"
        return [e.variantValue?.label, e.condition, grade, e.qty > 1 ? "×\(e.qty)" : nil, whereKept]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func fileCopy(_ copy: CollectionEntry, _ row: BinderCheckRow) {
        var r = FilingResult()
        BinderCheck.file(copy, at: PlaceRef(placeId: placeId, page: row.page, pocket: row.pocket), into: &r)
        done.insert(row.id)
        lastFiled = [row.id]
        Task { await model.applyFiling(r, message: "Filed \(name(copy.cardId)) in \(position(row))") }
    }

    private func fileAll(_ r: FilingResult, rows: [String]) {
        done.formUnion(rows)
        lastFiled = Set(rows)
        let n = rows.count
        Task { await model.applyFiling(r, message: "Filed \(n) \(n == 1 ? "card" : "cards") in their pockets") }
    }

    private func addSeen(_ row: BinderCheckRow) {
        guard let cardId = row.seen else { return }
        var e = CollectionEntry(id: UUID().uuidString, cardId: cardId, groupId: "", qty: 1, condition: CardCondition.nm.rawValue,
                                grade: nil, pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date())
        e.place = PlaceRef(placeId: placeId, page: row.page, pocket: row.pocket)
        done.insert(row.id)
        Task { await model.saveEntry(e) }
    }

    private func unfile(_ row: BinderCheckRow) {
        guard let e = row.expected else { return }
        done.insert(row.id)
        Task { await model.file(e, at: PlaceRef(placeId: placeId)) }
    }
}
