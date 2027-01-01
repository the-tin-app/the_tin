import SwiftUI

/// A deck's list: every card it should hold, with how many are in the box, how many you own
/// elsewhere and how many to get. With no cards in the box yet, this is #195's "imaginary deck".
struct DeckListView: View {
    let model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    let deckId: String

    private enum Sheet: Identifiable {
        case addCard, paste, share([Any])
        var id: String {
            switch self {
            case .addCard: return "add"
            case .paste: return "paste"
            case .share: return "share"
            }
        }
    }
    @State private var sheet: Sheet?
    @State private var linkTooLong = false
    @State private var confirmingClear = false
    @State private var confirmingWishlist = false

    private var deck: CardGroup? { model.groups.first { $0.id == deckId } }
    private var list: [DeckLine] { deck?.deck?.list ?? [] }

    var body: some View {
        let status = deck.map { model.deckStatus($0, store: store) } ?? DeckStatus()
        let ids = Set(list.map(\.cardId))
        let cards = Dictionary(((try? store.cards(ids: Array(ids))) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        List {
            if status.lines.isEmpty { emptySection } else {
                summarySection(status)
                ForEach(Deck.Kind.allCases) { kind in
                    let lines = status.lines.filter { Deck.kind(cards[$0.id]) == kind }
                        .sorted { (cards[$0.id]?.name ?? "", $0.id) < (cards[$1.id]?.name ?? "", $1.id) }
                    if !lines.isEmpty {
                        Section("\(kind.rawValue) · \(lines.reduce(0) { $0 + $1.line.qty })") {
                            ForEach(lines) { row($0, card: cards[$0.id]) }
                        }
                    }
                }
            }
        }
        .cardZoomSpace()
        .navigationTitle(deck.map { "\($0.name) list" } ?? "Deck list")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menu } }
        .sheet(item: $sheet) { sheetView($0) }
        .alert("This list is too long for a link", isPresented: $linkTooLong) {
            Button("Share as text") { shareText() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A link carries the whole list inside it, and this one doesn't fit. The text version always works.")
        }
        .confirmationDialog("Clear this deck list?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear list", role: .destructive) { save { $0.list = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The cards in the box stay where they are.") }
        .confirmationDialog("Add \(DeckText.cards(missingCards(status).count)) to your wishlist?",
                            isPresented: $confirmingWishlist, titleVisibility: .visible) {
            Button("Add to wishlist") { wants?.addMany(missingCards(status)) }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Different cards you own no copy for and haven't wished for yet.
    private func missingCards(_ s: DeckStatus) -> [String] {
        s.toWish { wants?.isWanted($0) == true }
    }

    private var emptySection: some View {
        Section {
            Button { sheet = .addCard } label: { Label("Add a card", systemImage: "plus") }
            Button { sheet = .paste } label: { Label("Paste a deck list", systemImage: "doc.on.clipboard") }
            if let deck, !model.entries(in: deckId).isEmpty {
                Button { save { $0.list = Deck.lines(from: model.entries(in: deck.id)) } } label: {
                    Label("Start from the cards in the box", systemImage: "square.and.arrow.down.on.square")
                }
            }
        } footer: {
            Text("List the cards this deck should have, whether you own them or not. It then shows what you have and what to get.")
        }
    }

    private func summarySection(_ s: DeckStatus) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(DeckText.standing(s)).font(.subheadline.weight(.medium)).monospacedDigit()
                if let note = DeckText.energyNote(s) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if s.wanted != Deck.size {
                    Text("The list has \(DeckText.cards(s.wanted)). A deck is \(Deck.size).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if s.extra > 0 {
                    Text("\(DeckText.cards(s.extra)) in the box \(s.extra == 1 ? "isn't" : "aren't") on the list.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.free > 0, let deck {
                Button { Task { await model.putInDeck(s.freePicks, deck: deck) } } label: {
                    Label("Put in the \(s.free) you have", systemImage: "tray.and.arrow.down")
                }
            }
            if wants != nil, !missingCards(s).isEmpty {
                Button { confirmingWishlist = true } label: {
                    Label("Add what's missing to your wishlist", systemImage: "heart")
                }
            }
        }
    }

    private func row(_ line: DeckStatus.Line, card: CardRecord?) -> some View {
        HStack(spacing: 12) {
            CardLink(line.id) {
                HStack(spacing: 12) {
                    CardImageView(card: card, quality: "low").frame(width: 44)
                        .growsIntoCardPage()
                        // Not in the box yet: faded, the way an empty slot reads.
                        .opacity(line.here > 0 ? 1 : 0.45)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(line.line.qty) × \(card?.name ?? line.id)").rowName(lines: 2)
                        Text(caption(line)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            rowMenu(line, card: card)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Remove", role: .destructive) { adjust(line, by: -line.line.qty) }
        }
    }

    /// "2 here · 1 in your tin · 1 in Gardevoir · 1 to get", or "2 here · 8 not logged" for basic energy
    private func caption(_ l: DeckStatus.Line) -> String {
        if l.here >= l.line.qty { return "All here" }
        var parts: [String] = []
        if l.here > 0 { parts.append("\(l.here) here") }
        if l.freeCount > 0 { parts.append("\(l.freeCount) in your tin") }
        for (id, picks) in l.elsewhere.sorted(by: { $0.key < $1.key }) {
            parts.append("\(picks.reduce(0) { $0 + $1.qty }) in \(name(id))")
        }
        if l.missing > 0 { parts.append("\(l.missing) to get") }
        if l.notCounted > 0 { parts.append("\(l.notCounted) not logged") }
        return parts.joined(separator: " · ")
    }

    private func name(_ id: String) -> String { model.groups.first { $0.id == id }?.name ?? "another deck" }

    private func rowMenu(_ l: DeckStatus.Line, card: CardRecord?) -> some View {
        Menu {
            if let deck {
                if l.freeCount > 0 {
                    Button { Task { await model.putInDeck(l.free, deck: deck) } } label: {
                        Label("Put in the \(l.freeCount) from your tin", systemImage: "tray.and.arrow.down")
                    }
                }
                ForEach(l.elsewhere.sorted(by: { $0.key < $1.key }), id: \.key) { id, picks in
                    Button { Task { await model.putInDeck(picks, deck: deck) } } label: {
                        Label("Move \(picks.reduce(0) { $0 + $1.qty }) from \(name(id))", systemImage: "arrow.turn.up.right")
                    }
                }
            }
            if let wants {
                Button { wants.toggle(l.id) } label: {
                    Label(wants.isWanted(l.id) ? "Remove from Wishlist" : "Add to Wishlist",
                          systemImage: wants.isWanted(l.id) ? "heart.slash" : "heart")
                }
            }
            Divider()
            Button { adjust(l, by: 1) } label: { Label("One more on the list", systemImage: "plus") }
            Button { adjust(l, by: -1) } label: { Label("One fewer on the list", systemImage: "minus") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Actions for \(card?.name ?? l.id)")
    }

    // MARK: The list itself

    private func save(_ change: @escaping (inout DeckBox) -> Void) {
        Task { await model.updateDeck(deckId, change) }
    }

    private func adjust(_ l: DeckStatus.Line, by n: Int) {
        save { $0.list = Deck.adjusting($0.list, card: l.id, by: n) }
    }

    private var menu: some View {
        Menu {
            Button { sheet = .addCard } label: { Label("Add a card", systemImage: "plus") }
            Button { sheet = .paste } label: { Label("Paste a deck list", systemImage: "doc.on.clipboard") }
            Section {
                Button { shareText() } label: { Label("Share as text", systemImage: "text.alignleft") }
                Button { shareLink() } label: { Label("Share a link", systemImage: "link") }
            }
            .disabled(deck.map { model.deckLines($0).isEmpty } ?? true)
            if !list.isEmpty {
                Button(role: .destructive) { confirmingClear = true } label: { Label("Clear list", systemImage: "trash") }
            }
        } label: {
            Label("Deck list options", systemImage: "ellipsis.circle")
        }
    }

    // MARK: Sharing

    /// Looked up fresh: a box with no list shares the cards in it.
    private func records(_ lines: [DeckLine]) -> [String: CardRecord] {
        Dictionary(((try? store.cards(ids: lines.map(\.cardId))) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func shareText() {
        guard let deck else { return }
        let lines = model.deckLines(deck)
        let known = records(lines)
        sheet = .share([DeckListText.text(lines, card: { known[$0] })])
    }

    private func shareLink() {
        guard let deck else { return }
        let lines = model.deckLines(deck)
        let known = records(lines)
        let sets = Dictionary(((try? store.sets()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        if let url = DeckShare.link(name: deck.name, lines: lines, card: { known[$0] }, setName: { sets[$0] }) {
            sheet = .share([url])
        } else {
            linkTooLong = true
        }
    }

    @ViewBuilder private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .addCard:
            NavigationStack {
                TradeCatalogPicker(store: store, wants: wants, title: "Add to the list",
                                   onTable: Dictionary(list.map { ($0.cardId, $0.qty) }, uniquingKeysWith: +)) { card in
                    save { $0.list = Deck.adjusting($0.list, card: card.id, by: 1) }
                }
            }
        case .paste:
            DeckPasteSheet(store: store, replacing: !list.isEmpty) { lines in save { $0.list = lines } }
        case .share(let items):
            ShareSheet(items: items)
        }
    }
}

/// Paste a whole list over the one a box has.
private struct DeckPasteSheet: View {
    let store: CatalogStore
    let replacing: Bool
    let use: ([DeckLine]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var found: DeckListText.Result?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeckPasteField(store: store, text: $text, found: $found)
                } footer: {
                    if replacing { Text("This replaces the list the box has now. The cards in the box don't move.") }
                }
            }
            .navigationTitle("Paste a deck list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use") { use(found?.lines ?? []); dismiss() }.disabled((found?.lines ?? []).isEmpty)
                }
            }
        }
    }
}
