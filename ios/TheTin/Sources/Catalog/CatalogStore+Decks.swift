import Foundation
import GRDB

/// The catalog reads deck lists need.
extension CatalogStore {
    /// Sets of the phone game (TCG Pocket). Its cards aren't printed, so a deck list or "other
    /// cards of this Pokémon" never means one.
    static func isPhoneGameSet(_ set: SetRecord) -> Bool {
        (set.era ?? "").localizedCaseInsensitiveContains("Pocket")
    }

    /// Match pasted deck-list lines against the catalog. Reads every card's name, so call it off
    /// the main thread.
    func resolveDeckList(_ raw: [DeckListText.Raw]) throws -> DeckListText.Result {
        guard !raw.isEmpty else { return DeckListText.Result() }
        let sets = Dictionary(try sets().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let phoneGame = Set(sets.values.filter(Self.isPhoneGameSet).map(\.id))

        /// Every spelling a line's name could have in the catalog.
        func spellings(_ name: String) -> [String] {
            let folded = DeckListText.fold(name)
            guard let type = DeckListText.basicEnergy(name) else { return [folded] }
            return ["\(type) energy", "basic \(type) energy"]
        }
        let names = Set(raw.flatMap { spellings($0.name) })
        // The lines' set and number, for a card this catalog spells differently.
        let slots = Set(raw.compactMap { line -> String? in
            guard let n = line.number, line.code != nil else { return nil }
            return DeckListText.fold(number: SetCodes.lookup(code: line.code, number: n).number)
        })

        var idsByName: [String: [String]] = [:], idsBySlot: [String: [String]] = [:]
        try dbQueue.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT id, set_id, number, name FROM card")
            while let r = try rows.next() {
                let setId: String = r["set_id"]
                guard !phoneGame.contains(setId) else { continue }
                let id: String = r["id"], name: String = r["name"], number: String = r["number"]
                let folded = DeckListText.fold(name)
                if names.contains(folded) { idsByName[folded, default: []].append(id) }
                let slot = DeckListText.fold(number: number)
                if slots.contains(slot) { idsBySlot["\(setId)|\(slot)", default: []].append(id) }
            }
        }
        let wantedIds = Set(idsByName.values.joined()).union(idsBySlot.values.joined())
        let cards = Dictionary(try cardsInBatches(ids: Array(wantedIds)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        /// Newest set first, then the lowest number in it: the plain print before the special ones.
        func ordered(_ ids: [String]) -> [CardRecord] {
            ids.compactMap { cards[$0] }.sorted { a, b in
                let (da, db) = (sets[a.setId]?.releaseDate ?? "", sets[b.setId]?.releaseDate ?? "")
                if da != db { return da > db }
                if a.setId != b.setId { return a.setId < b.setId }
                return a.number.localizedStandardCompare(b.number) == .orderedAscending
            }
        }
        return DeckListText.resolve(raw) { line in
            let byName = ordered(spellings(line.name).flatMap { idsByName[$0] ?? [] })
            guard byName.isEmpty, let n = line.number else { return byName }
            // "Boss's Orders (Giovanni)" against "Boss's Orders": same set and number, and a name
            // that starts the same way.
            let (inSets, number) = SetCodes.lookup(code: line.code, number: n)
            let start = DeckListText.fold(line.name).prefix(4)
            return ordered(inSets.flatMap { idsBySlot["\($0)|\(DeckListText.fold(number: number))"] ?? [] })
                .filter { DeckListText.fold($0.name).hasPrefix(start) }
        }
    }

    /// `cards(ids:)` in slices: SQLite caps how many values one query can bind.
    private func cardsInBatches(ids: [String]) throws -> [CardRecord] {
        try stride(from: 0, to: ids.count, by: 500).flatMap { try cards(ids: Array(ids[$0..<min($0 + 500, ids.count)])) }
    }

    /// Every other card of this card's Pokémon that has a move it doesn't (#197).
    func otherPrints(of card: CardRecord, dexId: Int) throws -> [OtherPrint] {
        let sets = Dictionary(try sets().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let all = try cards(forDex: dexId).filter { c in sets[c.setId].map { !Self.isPhoneGameSet($0) } ?? true }
        return OtherPrints.of(card, among: all, setDate: { sets[$0]?.releaseDate })
    }
}
