import SwiftUI

/// Where the cardboard is: binders, the display case, storage boxes (COPIES.md §2). Places are not
/// dividers — a divider is how you think about cards, a place is where they physically sit.
struct PlacesView: View {
    let model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    @State private var adding = false
    @State private var deleting: Place?

    var body: some View {
        // Binders that are only in the app are on the Binders shelf: nothing is kept in them.
        let places = model.places.physical
        List {
            if places.isEmpty {
                Text("Add your binders, display case and storage boxes, then set where each card is from its edit screen.")
                    .foregroundStyle(.secondary)
            }
            ForEach(places) { place in
                NavigationLink {
                    if place.kind.hasPockets {
                        PlaceScreen(model: model, store: store, wants: wants, placeId: place.id)
                            .buildsCardPages(store: store, collection: model, wants: wants)
                    } else {
                        PlaceDetailView(model: model, store: store, placeId: place.id)
                    }
                } label: {
                    LabeledContent {
                        Text("\(model.entries(atPlace: place.id).reduce(0) { $0 + $1.qty })")
                    } label: {
                        Label(place.name, systemImage: icon(place.kind))
                    }
                }
            }
            .onDelete { idx in
                // A binder or display case asks first: its plan, cover and shared link go with it.
                let gone = idx.map { places[$0] }
                if let laidOut = gone.first(where: { $0.kind.hasPockets }) { deleting = laidOut }
                Task { for place in gone where !place.kind.hasPockets { await model.deletePlace(id: place.id) } }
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
        .binderDeleteAlert($deleting, model: model)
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
    /// Set to make one kind of place, without asking which.
    var newKind: PlaceKind? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: PlaceKind = .binder
    @State private var rows = 3
    @State private var cols = 3
    @State private var populated = false

    private var isCase: Bool { kind == .display }
    /// A case never gets smaller than the cards in it.
    private var smallest: BinderShape {
        guard isCase, let place, let now = model.place(place.id), now.isCase else {
            return DisplayCase.grid(rows: 1, cols: 1)
        }
        return DisplayCase.smallest(now, entries: model.entries)
    }
    private var rowRange: ClosedRange<Int> { isCase ? smallest.rows...DisplayCase.range.upperBound : BinderShape.range }
    private var colRange: ClosedRange<Int> { isCase ? smallest.cols...DisplayCase.range.upperBound : BinderShape.range }

    var body: some View {
        Form {
            TextField(newKind == nil ? "Name (e.g. Binder 1, Display case)" : "Name", text: $name)
            if newKind == nil {
                Picker("Kind", selection: $kind) {
                    ForEach(PlaceKind.allCases.filter { $0 != .grading }) { Text($0.label).tag($0) }
                }
            }
            if kind.hasPockets {
                Section {
                    Stepper("Rows: \(rows)", value: $rows, in: rowRange)
                    Stepper("Columns: \(cols)", value: $cols, in: colRange)
                } header: { Text(isCase ? "Size of the case" : "Pockets per page") } footer: {
                    if !isCase {
                        Text("A 9-pocket page is 3 × 3.")
                    } else if smallest.rows > 1 || smallest.cols > 1 {
                        Text("Cards keep their row and column. To make the case smaller, take the cards out of its last row or column first.")
                    } else {
                        Text("One card in each spot, the way the case looks from the front.")
                    }
                }
            }
        }
        .navigationTitle(newKind.map { "New \($0.label.lowercased())" } ?? (place == nil ? "New place" : "Edit place"))
        // A binder's pages stop at 5 × 5; a case's grid doesn't.
        .onChange(of: kind) {
            rows = min(max(rows, rowRange.lowerBound), rowRange.upperBound)
            cols = min(max(cols, colRange.lowerBound), colRange.upperBound)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    let shape = isCase ? DisplayCase.grid(rows: rows, cols: cols) : BinderShape(rows: rows, cols: cols)
                    Task {
                        // Read again: the plan may have changed since this opened.
                        if var p = place.map({ model.place($0.id) ?? $0 }) {
                            if p.isCase && isCase {
                                await model.saveCase(id: p.id, name: trimmed, shape: shape)
                            } else {
                                p.name = trimmed; p.kind = kind
                                if kind.hasPockets { p.shape = shape }
                                await model.savePlace(p)
                            }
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
            guard !populated else { return }
            populated = true
            if let newKind { kind = newKind }
            guard let place else { return }
            name = place.name; kind = place.kind
            rows = place.shape?.rows ?? 3; cols = place.shape?.cols ?? 3
        }
    }
}

/// What's kept in a place, as a list. A binder or display case opens as a grid (`BinderPagesView`).
struct PlaceDetailView: View {
    let model: CollectionModel
    let store: CatalogStore
    let placeId: String
    @State private var editing = false

    private var place: Place? { model.place(placeId) }

    var body: some View {
        Group {
            if let place {
                let here = model.entries(atPlace: place.id)
                List(here) { e in cardRow(e) }
                    .overlay { if here.isEmpty { ContentUnavailableView("Nothing here yet", systemImage: icon(place.kind)) } }
            } else {
                ContentUnavailableView("Place deleted", systemImage: "mappin.slash")
            }
        }
        .navigationTitle(place?.name ?? "")
        .toolbar {
            Menu {
                Button("Edit place") { editing = true }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .sheet(isPresented: $editing) { NavigationStack { PlaceEditor(model: model, place: place) } }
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
                                Button(Self.describe(c, model: model)) { fileCopy(c, row) }
                            }
                            Button("None of these — add it") { addSeen(row) }.font(.footnote)
                        }
                    case .mismatch:
                        mismatch(row)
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

    /// Another card than the record has. Two answers: that card is here now, or this one just left.
    @ViewBuilder private func mismatch(_ row: BinderCheckRow) -> some View {
        let seen = name(row.seen), expected = name(row.expected?.cardId)
        let copies = row.seen.map { BinderCheck.unpocketedCopies(of: $0, binder: placeId, entries: model.entries) } ?? []
        Text("The photo shows \(seen); your tin says \(expected).")
        if copies.isEmpty {
            let others = row.seen.map {
                BinderCheck.copiesInOtherPockets(of: $0, binder: placeId, rows: rows, entries: model.entries)
            } ?? []
            Text(noLooseCopy(of: row.seen, others: others.count)).font(.footnote).foregroundStyle(.secondary)
            ForEach(others) { copy in
                Button("\(seen) is here now, moved from \(spot(copy))") { replace(row, with: copy) }
            }
            Button("Add \(seen), filed in this pocket") { replaceWithNew(row) }
        } else if BinderCheck.interchangeable(copies) {
            Button("\(seen) is here now") { replace(row, with: copies[0]) }
        } else {
            Text("Which copy of \(seen) is here now?").font(.footnote).foregroundStyle(.secondary)
            ForEach(copies) { copy in
                Button(Self.describe(copy, model: model)) { replace(row, with: copy) }
            }
        }
        Button("Just take \(expected) out of this pocket") { unfile(row) }
        Text("Either way, \(expected) stays in this binder without a pocket.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    /// Why "is here now" needs more than a tap: there is no copy waiting for a pocket.
    private func noLooseCopy(of cardId: String?, others: Int) -> String {
        if others > 0 { return "Your \(others == 1 ? "copy" : "copies") of \(name(cardId)) \(others == 1 ? "is" : "are") recorded in another pocket." }
        return model.entries.contains { $0.cardId == cardId }
            ? "Every copy of \(name(cardId)) you have is in a pocket already."
            : "\(name(cardId)) isn't in your tin yet."
    }

    /// "Binder 1, page 3, column 1, row 2".
    private func spot(_ copy: CollectionEntry) -> String {
        guard let ref = copy.place, let place = model.place(ref.placeId), let pocket = ref.pocket else { return "another pocket" }
        let words = place.spot((ref.page ?? 0) * place.perPage + pocket)
        return place.id == placeId ? words : "\(place.name), \(words)"
    }

    private func replace(_ row: BinderCheckRow, with copy: CollectionEntry) {
        guard let out = row.expected else { return }
        write(BinderCheck.replace(out, with: copy, at: ref(row)), row: row, cardId: copy.cardId)
    }

    private func replaceWithNew(_ row: BinderCheckRow) {
        guard let out = row.expected, let cardId = row.seen else { return }
        let new = newCopy(cardId)
        write(BinderCheck.replace(out, withNew: new, at: ref(row)), row: row, cardId: cardId) {
            model.onAcquired?(AcquiredCopy(entryId: new.id, cardId: cardId, count: 1))
        }
    }

    private func write(_ r: FilingResult, row: BinderCheckRow, cardId: String,
                       onSaved: @escaping () -> Void = {}) {
        done.insert(row.id)
        lastFiled = [row.id]
        Task {
            if await model.applyFiling(r, message: "Filed \(name(cardId)) in \(position(row))") { onSaved() }
        }
    }

    private func ref(_ row: BinderCheckRow) -> PlaceRef { PlaceRef(placeId: placeId, page: row.page, pocket: row.pocket) }

    private func newCopy(_ cardId: String) -> CollectionEntry {
        CollectionEntry(id: UUID().uuidString, cardId: cardId, groupId: "", qty: 1, condition: CardCondition.nm.rawValue,
                        grade: nil, pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date())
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
    static func describe(_ e: CollectionEntry, model: CollectionModel) -> String {
        let grade = e.gradeValue.map { "\(e.graderValue?.label ?? "PSA") \($0.rawValue.dropFirst(3))" }
        let whereKept = e.place.flatMap { model.place($0.placeId)?.name }.map { "in \($0)" } ?? "no place recorded"
        return [e.variantValue?.label, e.condition, grade, e.qty > 1 ? "×\(e.qty)" : nil, whereKept]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func fileCopy(_ copy: CollectionEntry, _ row: BinderCheckRow) {
        var r = FilingResult()
        BinderCheck.file(copy, at: ref(row), into: &r)
        write(r, row: row, cardId: copy.cardId)
    }

    private func fileAll(_ r: FilingResult, rows: [String]) {
        done.formUnion(rows)
        lastFiled = Set(rows)
        let n = rows.count
        Task { await model.applyFiling(r, message: "Filed \(n) \(n == 1 ? "card" : "cards") in their pockets") }
    }

    private func addSeen(_ row: BinderCheckRow) {
        guard let cardId = row.seen else { return }
        var e = newCopy(cardId)
        e.place = ref(row)
        done.insert(row.id)
        Task { await model.saveEntry(e) }
    }

    private func unfile(_ row: BinderCheckRow) {
        guard let e = row.expected else { return }
        done.insert(row.id)
        Task { await model.file(e, at: PlaceRef(placeId: placeId)) }
    }
}
