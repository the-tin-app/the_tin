import SwiftUI

/// Make a deck box, or change one's name and front. A new one can start from a pasted deck list or
/// from a deck someone shared.
struct DeckEditSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    /// nil = a new box.
    let deck: CardGroup?
    /// The deck a link carried, for a new box.
    var shared: SharedDeck? = nil
    /// Called with the new box's id once it's saved.
    var onCreate: ((String) async -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app: AppModel?
    @State private var name = ""
    @State private var box = DeckBox()
    @State private var pasted = ""
    @State private var found: DeckListText.Result?
    @State private var saving = false
    @State private var populated = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeckBoxFront(name: name.isEmpty ? "Deck name" : name, deckId: deck?.id ?? "",
                                 box: box, cover: box.cover.flatMap { try? store.card(id: $0) })
                        .frame(width: 130)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    TextField("Name", text: $name)
                }
                if let shared { sharedSection(shared) }
                frontSection
                if deck == nil, shared == nil {
                    Section {
                        DeckPasteField(store: store, text: $pasted, found: $found)
                    } header: { Text("Deck list (optional)") } footer: {
                        Text("Paste a text list from another app or site, and the box shows which cards you have and which to get. You can also leave this empty and fill the box from your tin.")
                    }
                }
            }
            .navigationTitle(deck == nil ? "New deck box" : "Deck box")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty
                                  // Wait for the catalog to answer rather than save half a paste.
                                  || (!pasted.isEmpty && found == nil))
                }
            }
            .onAppear {
                guard !populated else { return }
                populated = true
                name = deck?.name ?? shared?.name ?? ""
                box = deck?.deck ?? DeckBox()
                if deck == nil { box.color = model.decks.count % DividerPalette.colors.count }
            }
        }
    }

    private func sharedSection(_ shared: SharedDeck) -> some View {
        let known = Set(((try? store.cards(ids: shared.lines.map(\.cardId))) ?? []).map(\.id))
        let status = DeckStatus.of(shared.lines, deck: "", entries: model.entries,
                                   deckIds: Set(model.decks.map(\.id)), card: { try? store.card(id: $0) })
        let total = shared.lines.reduce(0) { $0 + $1.qty }
        return Section {
            Text("\(DeckText.cards(total)), as shared")
            Text("You have \(total - status.missing) of them.").foregroundStyle(.secondary)
            if known.count < shared.lines.count {
                Text("Your card catalog doesn't have \(DeckText.cards(shared.lines.count - known.count)) on it yet. They stay on the list and show up after an update.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text("Saving makes a deck box with this list. No card is added to your tin.")
        }
    }

    // MARK: The front

    @ViewBuilder private var frontSection: some View {
        Section("Front") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(DividerPalette.colors.indices, id: \.self) { i in
                        Button { box.color = i } label: {
                            Circle().fill(DividerPalette.colors[i])
                                .frame(width: 32, height: 32)
                                .overlay { if box.color == i { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black.opacity(0.7)) } }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.colorNames[i])
                        .accessibilityAddTraits(box.color == i ? .isSelected : [])
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(DeckBox.symbols, id: \.self) { symbol in
                        Button { box.symbol = box.symbol == symbol ? nil : symbol; box.cover = nil } label: {
                            Image(systemName: symbol).font(.title3)
                                .frame(width: 44, height: 44)
                                .background(box.symbol == symbol ? Color.accentColor.opacity(0.15) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(box.symbol == symbol ? .isSelected : [])
                    }
                }
            }
            let cards = coverChoices
            if !cards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(cards) { card in
                            Button { box.cover = box.cover == card.id ? nil : card.id; box.symbol = nil } label: {
                                CardImageView(card: card, quality: "low")
                                    .overlay {
                                        if box.cover == card.id {
                                            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(card.name)
                            .accessibilityAddTraits(box.cover == card.id ? .isSelected : [])
                        }
                    }
                    .frame(height: 92)
                }
            }
        }
    }

    /// The deck's own cards, Pokémon first: the front is one of them.
    private var coverChoices: [CardRecord] {
        var ids = (deck.map { model.entries(in: $0.id).map(\.cardId) } ?? [])
        ids += (box.list ?? found?.lines ?? shared?.lines ?? []).map(\.cardId)
        var seen = Set<String>()
        let distinct = ids.filter { seen.insert($0).inserted }
        let cards = Dictionary(((try? store.cards(ids: distinct)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let known = distinct.compactMap { cards[$0] }
        return known.filter { Deck.kind($0) == .pokemon } + known.filter { Deck.kind($0) != .pokemon }
    }

    private static let colorNames = ["Manila", "Sky", "Sage", "Clay", "Plum", "Sand", "Teal", "Rose"]

    // MARK: Saving

    private func save() {
        saving = true
        let name = name.trimmingCharacters(in: .whitespaces)
        Task {
            if let deck {
                // The list may have changed behind this sheet; only the name and front are ours.
                var g = model.groups.first { $0.id == deck.id } ?? deck
                g.name = name
                g.deck?.cover = box.cover
                g.deck?.symbol = box.symbol
                g.deck?.color = box.color
                await model.saveGroup(g)
            } else {
                var new = box
                let lines = shared?.lines ?? found?.lines ?? []
                new.list = lines.isEmpty ? nil : lines
                let id = await model.createDeck(name: name, box: new)
                guard !id.isEmpty else { saving = false; return }
                if let onCreate { await onCreate(id) } else {
                    app?.confirmAfterDismiss("Made \(name)", route: .divider(id))
                }
            }
            dismiss()
        }
    }
}

/// A box to paste a deck list into, and what came of it.
struct DeckPasteField: View {
    let store: CatalogStore
    @Binding var text: String
    /// nil while the catalog is being asked.
    @Binding var found: DeckListText.Result?

    var body: some View {
        Group {
            TextField("4 Abra MEW 63", text: $text, axis: .vertical)
                .lineLimit(4...10)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            PasteButton(payloadType: String.self) { strings in
                guard let s = strings.first else { return }
                Task { @MainActor in text = s }
            }
            if let found, !text.isEmpty { summary(found) }
        }
        .task(id: text) {
            found = nil
            let raw = DeckListText.parse(text)
            // Typing: wait for a pause before reading every name in the catalog.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            let store = store
            let result = await Task.detached(priority: .userInitiated) { (try? store.resolveDeckList(raw)) ?? DeckListText.Result() }.value
            guard !Task.isCancelled else { return }
            found = result
        }
    }

    @ViewBuilder private func summary(_ r: DeckListText.Result) -> some View {
        Text(r.count == 0 ? "No cards found. Each line needs a count and a name, like “4 Abra MEW 63”."
             : "Found \(DeckText.cards(r.count))." + (r.count > Deck.size ? " A deck is \(Deck.size)." : ""))
            .font(.subheadline)
        if !r.otherPrint.isEmpty {
            Text("Using a different print, because the one listed isn't in your catalog:\n" + r.otherPrint.joined(separator: "\n"))
                .font(.footnote).foregroundStyle(.secondary)
        }
        if !r.unknown.isEmpty {
            Text("Not found, and left out:\n" + r.unknown.joined(separator: "\n"))
                .font(.footnote).foregroundStyle(Color.statusCaution)
        }
    }
}
