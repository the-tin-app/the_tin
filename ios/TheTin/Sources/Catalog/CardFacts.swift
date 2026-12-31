import Foundation

/// What a card does in play, as plain text (#197) — shared by the card screen, the flip-through
/// and the no-art fact sheet. Pure, so it's testable without a view.
enum CardFacts {
    /// "Stage1" → "Stage 1". The API packs the digit against the word.
    static func humanStage(_ raw: String) -> String {
        guard let i = raw.firstIndex(where: \.isNumber), i != raw.startIndex,
              raw[raw.index(before: i)] != " " else { return raw }
        return "\(raw[raw.startIndex..<i]) \(raw[i...])"
    }

    /// Something to show: a move, an ability, a Trainer's rules, a weakness.
    static func hasPlayText(_ card: CardRecord) -> Bool {
        !card.attacks.isEmpty || !(card.detail?.abilities ?? []).isEmpty
            || !(card.detail?.effect ?? "").isEmpty || !combat(card).isEmpty
    }

    /// ("Weakness", "Fighting ×2"), ("Resistance", …), ("Retreat", "1"): only what the card prints.
    static func combat(_ card: CardRecord) -> [(label: String, value: String)] {
        guard let d = card.detail else { return [] }
        func text(_ values: [CardTypeValue]?) -> String? {
            guard let values, !values.isEmpty else { return nil }
            return values.map { "\($0.type) \($0.value)" }.joined(separator: ", ")
        }
        var out: [(label: String, value: String)] = []
        if let w = text(d.weaknesses) { out.append(("Weakness", w)) }
        if let r = text(d.resistances) { out.append(("Resistance", r)) }
        if let n = d.retreat { out.append(("Retreat", "\(n)")) }
        return out
    }

    /// Every move and ability name on the card.
    static func moves(_ card: CardRecord) -> [String] {
        (card.detail?.abilities ?? []).map(\.name) + card.attacks.map(\.name)
    }
}

/// Another card of the same Pokémon with something this one doesn't have (#197: "other Abra cards
/// and moves that those Abras have that yours doesn't").
struct OtherPrint: Identifiable, Equatable {
    let card: CardRecord
    /// The moves on it that the card on screen lacks.
    let newMoves: [String]
    var id: String { card.id }
}

enum OtherPrints {
    /// - Parameters:
    ///   - cards: every card of the Pokémon.
    ///   - setDate: a set's release date, "yyyy-MM-dd".
    ///
    /// Reprints with the same moves collapse to the newest one, so a card printed six times is one
    /// answer rather than six. Newest first.
    static func of(_ card: CardRecord, among cards: [CardRecord], setDate: (String) -> String?) -> [OtherPrint] {
        let mine = Set(CardFacts.moves(card).map { $0.lowercased() })
        func newer(_ a: CardRecord, _ b: CardRecord) -> Bool {
            (setDate(a.setId) ?? "", a.id) > (setDate(b.setId) ?? "", b.id)
        }
        var best: [Set<String>: CardRecord] = [:]
        for other in cards where other.id != card.id {
            let moves = Set(CardFacts.moves(other).map { $0.lowercased() })
            guard !moves.subtracting(mine).isEmpty else { continue }
            if let held = best[moves], !newer(other, held) { continue }
            best[moves] = other
        }
        return best.values.sorted(by: newer).map { other in
            var seen = mine
            return OtherPrint(card: other, newMoves: CardFacts.moves(other).filter { seen.insert($0.lowercased()).inserted })
        }
    }
}
