import SwiftUI

/// Fill a deck box from the cards you own (#195: "could only contain cards that you already have").
struct DeckAddSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    let deck: CardGroup
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [String: Int] = [:]
    @State private var search = ""
    @State private var kind: Deck.Kind?
    @State private var index = CardSearchIndex()
    @State private var saving = false

    private var total: Int { picked.values.reduce(0, +) }
    private var room: Int { Deck.room(in: deck.id, entries: model.entries) - total }

    var body: some View {
        let boxes = Dictionary(model.decks.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let candidates = candidates
        let loose = candidates.filter { boxes[$0.groupId] == nil }
        let boxed = candidates.filter { boxes[$0.groupId] != nil }
        NavigationStack {
            List {
                Section {
                    Picker("Show", selection: $kind) {
                        Text("All").tag(Deck.Kind?.none)
                        ForEach(Deck.Kind.allCases) { Text($0.rawValue).tag(Deck.Kind?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                    Text(room == 0 ? "That fills the deck." : "Room for \(room) more.")
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                if !loose.isEmpty { Section { ForEach(loose) { row($0, from: nil) } } }
                if !boxed.isEmpty {
                    Section {
                        ForEach(boxed) { row($0, from: boxes[$0.groupId]) }
                    } header: { Text("In other deck boxes") } footer: {
                        Text("Adding one of these takes it out of the box it's in.")
                    }
                }
            }
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView("No cards to add", systemImage: "rectangle.stack",
                                           description: Text(search.isEmpty ? "Every card you own is in this deck, graded, or away." : "Try another name, set or number."))
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Your cards")
            .navigationTitle("Add to \(deck.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(total == 0 ? "Add" : "Add \(total)") { save() }.disabled(total == 0 || saving)
                }
            }
        }
    }

    /// Playable copies outside this box, by name. A picked row stays listed through a search, so a
    /// count in the title is never for something you can't see.
    private var candidates: [CollectionEntry] {
        let all = model.entries.filter { $0.groupId != deck.id && Deck.isPlayable($0) }
        let shown = all.filter { e in
            if picked[e.id] != nil { return true }
            if let kind, Deck.kind(index.card(id: e.cardId, store: store)) != kind { return false }
            return search.isEmpty || index.matches(e, query: search, store: store)
        }
        return TinSorting.sorted(shown, by: .name, card: { index.card(id: $0, store: store) },
                                 setDate: { _ in nil }, value: { _ in nil })
    }

    private func row(_ entry: CollectionEntry, from box: String?) -> some View {
        let n = picked[entry.id] ?? 0
        return HStack(spacing: 8) {
            CollectionEntryRow(card: index.card(id: entry.cardId, store: store), entry: entry,
                               dividerName: box ?? model.groups.first { $0.id == entry.groupId }?.name,
                               value: nil, hidesNoData: true)
            Text("\(n)").font(.body.monospacedDigit().weight(n > 0 ? .semibold : .regular))
                .foregroundStyle(n > 0 ? .primary : .secondary)
                .frame(minWidth: 20, alignment: .trailing)
                .accessibilityHidden(true)
            Stepper("Copies of \(index.name(for: entry, store: store))", value: Binding(
                get: { n },
                set: { picked[entry.id] = $0 > 0 ? $0 : nil }
            ), in: 0...max(n, min(entry.qty, n + room)))
            .labelsHidden()
        }
    }

    private func save() {
        saving = true
        // In the order listed, so what gets left out if the box filled meanwhile is the end.
        let picks = candidates.compactMap { e in picked[e.id].map { DeckStatus.Pick(entryId: e.id, qty: $0) } }
        Task {
            if await model.putInDeck(picks, deck: deck) { dismiss() } else { saving = false }
        }
    }
}

/// "Add to a deck box…" from a card's screen (#197).
///
/// Each box says what tapping it does: a copy you own and haven't boxed goes in; otherwise the card
/// goes on that deck's list, as one to get or to move over.
struct DeckPickerSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    let card: CardRecord
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app: AppModel?
    @State private var making = false

    var body: some View {
        let free = model.freeCopies(of: card.id)
        NavigationStack {
            List {
                Section {
                    ForEach(model.decks) { deck in
                        let room = Deck.room(in: deck.id, entries: model.entries)
                        let putsCopy = !free.isEmpty && room > 0
                        Button { add(to: deck, copy: putsCopy ? free.first : nil) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(deck.name).foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(Deck.size - room) of \(Deck.size)").monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(putsCopy ? "Puts your copy in" : "Adds it to the deck list")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button { making = true } label: { Label("New deck box", systemImage: "plus") }
                } footer: {
                    if free.isEmpty, model.entries.contains(where: { $0.cardId == card.id }) {
                        Text("Your copies are already in a deck box, graded, or away, so this goes on the list instead.")
                    }
                }
            }
            .navigationTitle("Add to a deck box")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $making) {
                DeckEditSheet(model: model, store: store, deck: nil) { id in
                    guard let deck = model.groups.first(where: { $0.id == id }) else { return }
                    add(to: deck, copy: model.freeCopies(of: card.id).first)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(to deck: CardGroup, copy: CollectionEntry?) {
        Task {
            if let copy {
                guard await model.putInDeck([DeckStatus.Pick(entryId: copy.id, qty: 1)], deck: deck) else { return }
            } else {
                await model.updateDeck(deck.id) { $0.list = Deck.adjusting($0.list, card: card.id, by: 1) }
                app?.confirmAfterDismiss("On the deck list", route: .divider(deck.id))
            }
            Haptics.success()
            dismiss()
        }
    }
}
