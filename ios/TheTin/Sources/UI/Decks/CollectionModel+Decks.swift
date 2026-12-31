import Foundation

/// Deck boxes over the model (DECKS.md). Everything goes through the same writes and the same undo
/// as any other filing.
extension CollectionModel {
    var decks: [CardGroup] { groups.filter(\.isDeck) }
    /// The tin's dividers without the deck boxes, which have a row of their own.
    var dividers: [CardGroup] { groups.filter { !$0.isDeck } }

    /// Why these cards can't go in, said out loud, or nil when they fit. A box takes 60.
    func deckFullMessage(adding n: Int, to groupId: String) -> String? {
        guard let deck = groups.first(where: { $0.id == groupId }), deck.isDeck else { return nil }
        let room = Deck.room(in: groupId, entries: entries)
        guard n > room else { return nil }
        return room == 0
            ? "\(deck.name) already holds \(Deck.size) cards, which is a full deck. Take some out first."
            : "\(deck.name) has room for \(room) more, and this is \(n). A deck is \(Deck.size) cards."
    }

    /// Returns the new box's id, or "" when it wasn't saved (the write already said so).
    @discardableResult
    func createDeck(name: String, box: DeckBox) async -> String {
        let id = await createGroup(name: name)
        guard !id.isEmpty else { return "" }
        // The groups stream may not have delivered the new divider yet — same as a smart divider.
        var g = groups.first { $0.id == id }
            ?? CardGroup(id: id, name: name, sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date())
        g.deck = box
        await saveGroup(g)
        // Callers go straight on to put a card in it, which reads `groups`: let the write land.
        for _ in 0..<200 where !decks.contains(where: { $0.id == id }) { await Task.yield() }
        return id
    }

    /// Change a box's list, cover or colour. Reads the stored box, so two quick edits both land.
    func updateDeck(_ id: String, _ change: (inout DeckBox) -> Void) async {
        guard var g = groups.first(where: { $0.id == id }), var box = g.deck else { return }
        change(&box)
        guard box != g.deck else { return }
        g.deck = box
        await saveGroup(g)
    }

    func deckStatus(_ deck: CardGroup, store: CatalogStore) -> DeckStatus {
        let list = deck.deck?.list ?? []
        guard !list.isEmpty else { return DeckStatus() }
        let ids = Set(entries.map(\.cardId)).union(list.map(\.cardId))
        let cards = Dictionary(((try? store.cards(ids: Array(ids))) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return DeckStatus.of(list, deck: deck.id, entries: entries, deckIds: Set(decks.map(\.id)), card: { cards[$0] })
    }

    /// Put copies in a box, as many as fit. One write, one undo.
    @discardableResult
    func putInDeck(_ picks: [DeckStatus.Pick], deck: CardGroup) async -> Bool {
        var room = Deck.room(in: deck.id, entries: entries)
        let fitting = picks.compactMap { p -> DeckStatus.Pick? in
            let n = min(p.qty, room)
            room -= max(n, 0)
            return n > 0 ? DeckStatus.Pick(entryId: p.entryId, qty: n) : nil
        }
        let n = fitting.reduce(0) { $0 + $1.qty }
        guard n > 0 else {
            if let first = picks.first, let full = deckFullMessage(adding: first.qty, to: deck.id) {
                writeError = WriteError(message: full)
            }
            return false
        }
        return await applyFiling(DeckFiling.move(fitting, to: deck.id, entries: entries),
                                 message: "Put \(n) \(n == 1 ? "card" : "cards") in \(deck.name)")
    }

    /// Take copies out of whatever box they are in, back to No divider.
    @discardableResult
    func takeOutOfDeck(_ picks: [DeckStatus.Pick]) async -> Bool {
        let n = picks.reduce(0) { $0 + $1.qty }
        return await applyFiling(DeckFiling.move(picks, to: "", entries: entries),
                                 message: "Took out \(n) \(n == 1 ? "card" : "cards")")
    }

    /// Copies of exactly this card that could go in a box: playable, and in no box yet.
    func freeCopies(of cardId: String) -> [CollectionEntry] {
        let boxes = Set(decks.map(\.id))
        return entries.filter { $0.cardId == cardId && Deck.isPlayable($0) && !boxes.contains($0.groupId) }
            .sorted { ($0.groupId.isEmpty ? 0 : 1, $0.addedAt) < ($1.groupId.isEmpty ? 0 : 1, $1.addedAt) }
    }

    /// What a shared or copied list says: the deck's list if it has one, else the cards in the box.
    func deckLines(_ deck: CardGroup) -> [DeckLine] {
        if let list = deck.deck?.list, !list.isEmpty { return list }
        return Deck.lines(from: entries(in: deck.id))
    }
}
