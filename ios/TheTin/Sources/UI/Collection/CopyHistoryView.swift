import SwiftUI

/// One physical card's life, oldest first: pulled, kept, sent for grading, graded, moved, sold.
/// Tomas (2026-12-23): "see that a card was pulled on X date in Y condition, kept until A date,
/// then sent for grading and got a X grade by ABC company."
///
/// Reads the copy live from the model (by id), so a change made here shows at once and the edit
/// form that pushed this screen saves on top of it rather than over it.
struct CopyHistoryView: View {
    let entryId: String
    let cardName: String

    @Environment(AppModel.self) private var app: AppModel?
    @State private var adding = false
    @State private var editing: CopyEvent?
    @State private var sending = false
    @State private var returning = false

    private var collection: CollectionModel? { app?.collection }
    private var entry: CollectionEntry? { collection?.allEntries.first { $0.id == entryId } }

    var body: some View {
        List {
            if let entry {
                let items = CopyTimeline.items(for: entry, names: names)
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        if i > 0, let gap = CopyTimeline.gap(from: items[i - 1].date, to: item.date) {
                            Text(gap).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .listRowSeparator(.hidden)
                        }
                        row(item, entry: entry)
                    }
                } footer: {
                    Text("Moves and condition changes are written down when you save them. Tap an event to correct it; dates you never recorded stay blank.")
                }
                Section("Grading") {
                    if entry.isAwayForGrading {
                        Button { returning = true } label: { Label("Back from grading…", systemImage: "shippingbox.and.arrow.backward") }
                    } else {
                        Button { sending = true } label: { Label("Send for grading…", systemImage: "shippingbox") }
                    }
                }
                Section {
                    Button { adding = true } label: { Label("Add a past event", systemImage: "plus") }
                }
            } else {
                Text("This card is no longer in the tin.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("History")
        .sheet(isPresented: $adding) {
            NavigationStack { CopyEventEditor(event: nil, entry: entry, places: (collection?.places ?? []).physical) { save($0) } }
        }
        .sheet(item: Binding(get: { editing.map(IdentifiedEvent.init) }, set: { editing = $0?.event })) { wrapped in
            NavigationStack {
                CopyEventEditor(event: wrapped.event, entry: entry, places: (collection?.places ?? []).physical,
                                onDelete: { delete(wrapped.event) }) { save($0) }
            }
        }
        .sheet(isPresented: $sending) {
            if let entry { NavigationStack { SendForGradingSheet(entry: entry) } }
        }
        .sheet(isPresented: $returning) {
            if let entry { NavigationStack { BackFromGradingSheet(entry: entry) } }
        }
    }

    private var names: CopyTimeline.Names {
        CopyTimeline.Names(place: { id in collection?.place(id)?.name },
                           sealed: { id in collection.flatMap { c in c.allSealed.first { $0.id == id }.flatMap { c.sealedProduct($0)?.name } } })
    }

    @ViewBuilder private func row(_ item: TimelineItem, entry: CollectionEntry) -> some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.body)
            HStack(spacing: 6) {
                Text(item.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Date unknown")
                if let d = item.detail { Text("·"); Text(d) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        if let id = item.eventId, let ev = entry.events?.first(where: { $0.id == id }) {
            Button { editing = ev } label: { content }.tint(.primary)
        } else {
            content
        }
    }

    private func save(_ ev: CopyEvent) {
        guard var e = entry, let collection else { return }
        var events = e.events ?? []
        if let i = events.firstIndex(where: { $0.id == ev.id }) { events[i] = ev } else { events.append(ev) }
        e.events = events
        Task { await Self.saveAndRefresh(e, in: collection) }
    }

    /// A published card's record follows its history: a past event written in here reaches the
    /// label without a trip through the edit form.
    private static func saveAndRefresh(_ e: CollectionEntry, in collection: CollectionModel) async {
        await collection.saveEntry(e)
        if e.copyLink?.isPublished == true { await collection.refreshPublishedCopy(id: e.id) }
    }

    private func delete(_ ev: CopyEvent) {
        guard var e = entry, let collection else { return }
        e.events = (e.events ?? []).filter { $0.id != ev.id }
        if e.events?.isEmpty == true { e.events = nil }
        Task { await Self.saveAndRefresh(e, in: collection) }
    }
}

private struct IdentifiedEvent: Identifiable {
    let event: CopyEvent
    var id: String { event.id ?? "\(event.at.timeIntervalSince1970)" }
}

/// Add or correct one event by hand.
struct CopyEventEditor: View {
    let event: CopyEvent?
    let entry: CollectionEntry?
    let places: [Place]
    var onDelete: (() -> Void)? = nil
    let onSave: (CopyEvent) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: CopyEvent.Kind = .note
    @State private var at = Date()
    @State private var text = ""
    @State private var condition: CardCondition? = nil
    @State private var grader: GradingCompany = .psa
    @State private var result: Grade? = nil
    @State private var placeId = ""
    @State private var via: AcquiredVia? = nil
    @State private var populated = false

    private static let kinds: [(CopyEvent.Kind, String)] = [
        (.acquired, "Acquired"), (.conditionChanged, "Condition changed"), (.sentForGrading, "Sent for grading"),
        (.returnedFromGrading, "Back from grading"), (.moved, "Moved"), (.note, "Note"),
    ]

    var body: some View {
        Form {
            Picker("What happened", selection: $kind) {
                ForEach(Self.kinds, id: \.0) { Text($0.1).tag($0.0) }
            }
            DatePicker("When", selection: $at, displayedComponents: .date)
            switch kind {
            case .acquired:
                Picker("How", selection: $via) {
                    Text("Not recorded").tag(AcquiredVia?.none)
                    ForEach(AcquiredVia.allCases) { Text($0.label).tag(AcquiredVia?.some($0)) }
                }
                conditionPicker
                Section {
                    TextField("Details (e.g. from a Base Set booster)", text: $text)
                } footer: {
                    // The one thing a published record must not carry from here.
                    Text("Details stay on your phone. If you publish this card, its record shows only the date, how and the condition.")
                }
            case .conditionChanged, .sentForGrading:
                conditionPicker
                if kind == .sentForGrading { graderPicker }
            case .returnedFromGrading:
                graderPicker
                Picker("Grade", selection: $result) {
                    Text("Not recorded").tag(Grade?.none)
                    ForEach(Grade.allCases) { Text($0.label).tag(Grade?.some($0)) }
                }
                TextField("Grader's label (optional)", text: $text)
            case .moved:
                Picker("To", selection: $placeId) {
                    Text("Out of any place").tag("")
                    ForEach(places) { Text($0.name).tag($0.id) }
                }
            case .note:
                TextField("What happened", text: $text, axis: .vertical)
            }
            if let onDelete {
                Button("Delete this event", role: .destructive) { onDelete(); dismiss() }
            }
        }
        .navigationTitle(event == nil ? "Add event" : "Edit event")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(built); dismiss() } }
        }
        .onAppear {
            guard !populated else { return }
            populated = true
            if let event {
                kind = event.kind; at = event.at; text = event.text ?? ""
                condition = event.condition.flatMap(CardCondition.init(rawValue:))
                grader = event.grader.flatMap(GradingCompany.init(rawValue:)) ?? .psa
                result = event.result.flatMap(Grade.init(rawValue:))
                placeId = event.placeId ?? ""
                via = event.via.flatMap(AcquiredVia.init(rawValue:))
            } else {
                condition = entry?.conditionValue
            }
        }
    }

    private var conditionPicker: some View {
        Picker("Condition then", selection: $condition) {
            Text("Not recorded").tag(CardCondition?.none)
            ForEach(CardCondition.allCases) { Text($0.rawValue).tag(CardCondition?.some($0)) }
        }
    }

    private var graderPicker: some View {
        Picker("Grader", selection: $grader) { ForEach(GradingCompany.allCases) { Text($0.label).tag($0) } }
    }

    private var built: CopyEvent {
        var ev = event ?? CopyHistory.newEvent(kind, at: at)
        ev.kind = kind
        ev.at = at
        ev.automatic = nil
        ev.text = text.isEmpty ? nil : text
        ev.condition = [.acquired, .conditionChanged, .sentForGrading].contains(kind) ? condition?.rawValue : nil
        ev.grader = [.sentForGrading, .returnedFromGrading].contains(kind) ? grader.rawValue : nil
        ev.result = kind == .returnedFromGrading ? result?.rawValue : nil
        ev.placeId = kind == .moved && !placeId.isEmpty ? placeId : nil
        ev.via = kind == .acquired ? via?.rawValue : nil
        return ev
    }
}

struct SendForGradingSheet: View {
    let entry: CollectionEntry
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss
    @State private var grader: GradingCompany = .psa
    @State private var feeText = ""
    @State private var predicted: Grade? = nil
    @State private var at = Date()
    /// The copy's own currency once it has an amount; else the display currency.
    private var currency: Currency { entry.typingCurrency(display: MoneyContext.current.display) }

    var body: some View {
        Form {
            Picker("Grader", selection: $grader) { ForEach(GradingCompany.allCases) { Text($0.label).tag($0) } }
            DatePicker("Sent", selection: $at, displayedComponents: .date)
            TextField("Fee (\(currency.code))", text: $feeText).keyboardType(.decimalPad)
            Section {
                Picker("Your guess", selection: $predicted) {
                    Text("No guess").tag(Grade?.none)
                    ForEach(Grade.allCases.reversed()) { Text($0.label).tag(Grade?.some($0)) }
                }
            } footer: {
                Text("When it comes back, the grading tracker shows how close the guess was.")
            }
        }
        .navigationTitle("Send for grading")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sent") {
                    let sent = GradingTracker.send(entry, to: grader, fee: EntryFormView.parseAmount(feeText),
                                                   predicted: predicted, currency: currency, at: at)
                    Task { await app?.collection?.saveEntry(sent); dismiss() }
                }
            }
        }
    }
}

struct BackFromGradingSheet: View {
    let entry: CollectionEntry
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss
    @State private var grade: Grade? = .psa9
    @State private var label = ""
    @State private var cert = ""
    @State private var placeId = ""
    @State private var at = Date()

    var body: some View {
        Form {
            DatePicker("Came back", selection: $at, displayedComponents: .date)
            Picker("Grade", selection: $grade) {
                Text("Not graded (returned raw)").tag(Grade?.none)
                ForEach(Grade.allCases.reversed()) { Text($0.label).tag(Grade?.some($0)) }
            }
            TextField("Grader's label (e.g. 9.5, Pristine 10 · 994)", text: $label)
            TextField("Cert number", text: $cert)
            if let places = app?.collection?.places.physical, !places.isEmpty {
                Picker("Now kept in", selection: $placeId) {
                    Text("Unchanged").tag("")
                    ForEach(places) { Text($0.name).tag($0.id) }
                }
            }
        }
        .navigationTitle("Back from grading")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let back = GradingTracker.returned(entry, grade: grade, label: label, cert: cert,
                                                       place: placeId.isEmpty ? nil : PlaceRef(placeId: placeId), at: at)
                    Task { await app?.collection?.saveEntry(back); dismiss() }
                }
            }
        }
    }
}

/// Every copy away at a grader, and how good the guesses have been.
struct GradingTrackerView: View {
    let model: CollectionModel
    let store: CatalogStore

    var body: some View {
        let away = model.entries.filter(\.isAwayForGrading)
        let back = model.allEntries.filter { ($0.events ?? []).contains { $0.kind == .returnedFromGrading } }
        let acc = GradingTracker.accuracy(model.allEntries)
        List {
            Section("Away now") {
                if away.isEmpty { Text("Nothing is out for grading.").foregroundStyle(.secondary) }
                ForEach(away) { e in
                    let send = e.events?.last { $0.kind == .sentForGrading }
                    NavigationLink {
                        CopyHistoryView(entryId: e.id, cardName: name(e))
                    } label: {
                        VStack(alignment: .leading) {
                            Text(name(e))
                            Text([send?.grader.flatMap(GradingCompany.init(rawValue:))?.label,
                                  GradingTracker.daysAway(e).map { "\($0) days away" },
                                  send?.predicted.flatMap(Grade.init(rawValue:)).map { "guessed \($0.rawValue.dropFirst(3))" }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if acc.total > 0 {
                Section {
                    LabeledContent("Exactly right", value: "\(acc.exact) of \(acc.total)")
                    LabeledContent("Within one grade", value: "\(acc.withinOne) of \(acc.total)")
                } header: { Text("Guesses") } footer: {
                    Text("Compares the guess made when each card was sent with the grade it came back with.")
                }
            }
            if !back.isEmpty {
                Section("Came back") {
                    ForEach(back) { e in
                        NavigationLink { CopyHistoryView(entryId: e.id, cardName: name(e)) } label: {
                            HStack {
                                Text(name(e))
                                Spacer()
                                Text([e.graderValue?.label, e.gradeLabel ?? e.gradeValue.map { String($0.rawValue.dropFirst(3)) }]
                                    .compactMap { $0 }.joined(separator: " "))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Grading")
    }

    private func name(_ e: CollectionEntry) -> String { (try? store.card(id: e.cardId))?.name ?? e.cardId }
}
