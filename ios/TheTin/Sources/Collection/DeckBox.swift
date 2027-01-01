import Foundation

/// A deck box (#195): a divider that holds one 60-card deck. See DECKS.md.
///
/// It lives on `CardGroup`, not in a store of its own, because a divider already does the hard
/// part of the ask: a copy sits behind exactly one divider, so a card in one deck box can't be in
/// another unless you own a second copy. Backup, sync, search, sort, filter, labels and undo all
/// come with it.
struct DeckBox: Codable, Equatable {
    // Every field is a real Optional, for the decode reason `CollectionEntry.acquiredVia` documents.

    /// The front of the box: a card's art (its id), or an SF Symbol from `DeckBox.symbols`.
    /// Both nil = the box shows just its name.
    var cover: String? = nil
    var symbol: String? = nil
    /// Index into the eight divider covers; nil = the colour the divider's id picks.
    var color: Int? = nil
    /// The deck list: what the finished deck should hold, owned or not. A box with a list and no
    /// cards in it is the issue's "imaginary deck box". nil = no list, just the cards in the box.
    var list: [DeckLine]? = nil

    static let symbols = ["bolt.fill", "flame.fill", "drop.fill", "leaf.fill", "moon.fill",
                          "star.fill", "sparkles", "shield.fill", "crown.fill", "eye.fill"]
}

/// "4 × this card" on a deck list.
struct DeckLine: Codable, Equatable, Identifiable {
    var cardId: String
    var qty: Int
    var id: String { cardId }
}

extension CardGroup {
    var isDeck: Bool { deck != nil }
}

enum Deck {
    /// Standard for play. A box never takes more through the app's own "add" paths; a copy saved
    /// straight into one from the card form can still go over, and the box says so.
    static let size = 60

    // MARK: What a card is, for a deck

    enum Kind: String, CaseIterable, Identifiable {
        case pokemon = "Pokémon", trainer = "Trainers", energy = "Energy"
        var id: String { rawValue }
    }

    /// From the catalog's category; read off the card itself on catalogs older than `detail`.
    static func kind(_ card: CardRecord?) -> Kind {
        guard let card else { return .pokemon }
        switch card.detail?.category?.lowercased() {
        case "trainer": return .trainer
        case "energy": return .energy
        case .some: return .pokemon
        case nil:
            if card.hp != nil || !card.attacks.isEmpty { return .pokemon }
            return card.name.hasSuffix("Energy") ? .energy : .trainer
        }
    }

    private static let basicTypes: Set<String> = ["grass", "fire", "water", "lightning", "psychic",
                                                  "fighting", "darkness", "metal", "fairy"]

    /// "psychic" for "Psychic Energy" and "Basic Psychic Energy"; nil for special energy and
    /// everything else.
    static func basicEnergyType(_ name: String) -> String? {
        var words = name.lowercased().split(separator: " ").map(String.init)
        if words.first == "basic" { words.removeFirst() }
        guard words.count == 2, words[1] == "energy", basicTypes.contains(words[0]) else { return nil }
        return words[0]
    }

    /// Basic energy, which nobody hunts for and most players never log. Special energy is a card like
    /// any other.
    static func isBasicEnergy(_ card: CardRecord?) -> Bool {
        guard let card, kind(card) == .energy else { return false }
        return basicEnergyType(card.name) != nil
    }

    /// Two prints with the same key are the same card to a player: a Trainer or Energy by its
    /// name, a Pokémon by its name, HP and moves. So a deck list that names one print is met by a
    /// reprint you own, while the Abra with different attacks is a different card.
    ///
    /// Printed effect text is left out: it was reworded between printings of the same card.
    static func playKey(_ card: CardRecord) -> String {
        let name = card.name.lowercased()
        switch kind(card) {
        case .energy: return "e|" + (basicEnergyType(card.name) ?? name)
        case .trainer: return "t|" + name
        case .pokemon:
            // Nothing printed to compare by: only this exact print counts.
            guard card.hp != nil || !card.attacks.isEmpty else { return "id|" + card.id }
            let moves = card.attacks.map { "\($0.name.lowercased())/\($0.damage ?? "")/\($0.cost.joined(separator: ","))" }
            let powers = (card.detail?.abilities ?? []).map { $0.name.lowercased() }
            return (["p", name, card.hp.map(String.init) ?? ""] + moves + powers).joined(separator: "|")
        }
    }

    /// A copy you could shuffle into a deck: still yours, not in a slab, not away being graded.
    static func isPlayable(_ e: CollectionEntry) -> Bool {
        !e.isSold && e.grade == nil && !e.isAwayForGrading
    }

    static func count(in deckId: String, entries: [CollectionEntry]) -> Int {
        entries.reduce(0) { $0 + ($1.groupId == deckId && !$1.isSold ? $1.qty : 0) }
    }

    /// Spaces left in the box, never negative.
    static func room(in deckId: String, entries: [CollectionEntry]) -> Int {
        max(0, size - count(in: deckId, entries: entries))
    }

    /// "18 Pokémon · 30 Trainers · 12 Energy", leaving out what there is none of.
    static func breakdown(_ counts: [(card: CardRecord?, qty: Int)]) -> String {
        var by: [Kind: Int] = [:]
        for c in counts { by[kind(c.card), default: 0] += c.qty }
        return Kind.allCases.compactMap { k in by[k].map { "\($0) \(label(k, $0))" } }.joined(separator: " · ")
    }

    private static func label(_ k: Kind, _ n: Int) -> String { k == .trainer && n == 1 ? "Trainer" : k.rawValue }

    // MARK: Building a list

    /// One line per card, in first-seen order, quantities added up, nothing at zero.
    static func merged(_ lines: [DeckLine]) -> [DeckLine] {
        var order: [String] = [], qty: [String: Int] = [:]
        for l in lines where l.qty > 0 {
            if qty[l.cardId] == nil { order.append(l.cardId) }
            qty[l.cardId, default: 0] += l.qty
        }
        return order.map { DeckLine(cardId: $0, qty: qty[$0]!) }
    }

    /// The list that describes the cards in a box right now.
    static func lines(from entries: [CollectionEntry]) -> [DeckLine] {
        merged(entries.map { DeckLine(cardId: $0.cardId, qty: $0.qty) })
    }

    /// `list` with one card's quantity changed; nil when that leaves nothing.
    static func adjusting(_ list: [DeckLine]?, card cardId: String, by change: Int) -> [DeckLine]? {
        var out = list ?? []
        if let i = out.firstIndex(where: { $0.cardId == cardId }) {
            out[i].qty += change
            if out[i].qty <= 0 { out.remove(at: i) }
        } else if change > 0 {
            out.append(DeckLine(cardId: cardId, qty: change))
        }
        return out.isEmpty ? nil : out
    }
}

/// Where a deck list stands: for each card, how many are in the box, how many you own elsewhere,
/// and how many you still need. Pure, over a card lookup.
struct DeckStatus: Equatable {
    /// Some copies of one entry.
    struct Pick: Equatable {
        var entryId: String
        var qty: Int
    }

    struct Line: Equatable, Identifiable {
        var line: DeckLine
        /// Copies already in this box.
        var here = 0
        /// Copies you own that are in no deck box.
        var free: [Pick] = []
        /// Copies sitting in other deck boxes, by box id.
        var elsewhere: [String: [Pick]] = [:]
        /// `Deck.isBasicEnergy`: what you've logged shows as owned, what you haven't isn't "to get".
        var isBasicEnergy = false

        var id: String { line.cardId }
        var freeCount: Int { free.reduce(0) { $0 + $1.qty } }
        var elsewhereCount: Int { elsewhere.values.joined().reduce(0) { $0 + $1.qty } }
        /// Copies you have for this line, wherever they are.
        var owned: Int { here + freeCount + elsewhereCount }
        /// Still to get, once every copy you own is counted. Never basic energy.
        var missing: Int { isBasicEnergy ? 0 : max(0, line.qty - owned) }
        /// Basic energy the list asks for that isn't logged.
        var notCounted: Int { isBasicEnergy ? max(0, line.qty - owned) : 0 }
    }

    var lines: [Line] = []
    /// Copies in the box that the list doesn't call for.
    var extra = 0

    var wanted: Int { lines.reduce(0) { $0 + $1.line.qty } }
    var here: Int { lines.reduce(0) { $0 + $1.here } }
    var free: Int { lines.reduce(0) { $0 + $1.freeCount } }
    var elsewhere: Int { lines.reduce(0) { $0 + $1.elsewhereCount } }
    var owned: Int { lines.reduce(0) { $0 + $1.owned } }
    var missing: Int { lines.reduce(0) { $0 + $1.missing } }
    var notCounted: Int { lines.reduce(0) { $0 + $1.notCounted } }
    /// The cards behind "Add what's missing to your wishlist": one each, and no basic energy.
    func toWish(isWanted: (String) -> Bool) -> [String] {
        lines.filter { $0.missing > 0 && !isWanted($0.id) }.map(\.id)
    }
    /// Everything you own for this list that isn't in any box.
    var freePicks: [Pick] { lines.flatMap(\.free) }

    /// - Parameters:
    ///   - deckIds: every deck box, so a copy in another one isn't offered as free.
    ///   - card: the catalog record for an id.
    ///
    /// Each copy is counted once however many lines could use it. The exact print goes to its own
    /// line first; reprints fill what is left.
    static func of(_ list: [DeckLine], deck deckId: String, entries: [CollectionEntry],
                   deckIds: Set<String>, card: (String) -> CardRecord?) -> DeckStatus {
        func key(_ cardId: String) -> String { card(cardId).map(Deck.playKey) ?? "id|" + cardId }

        /// Copies not yet given to a line, in the order they should be used.
        var left: [(entry: CollectionEntry, key: String, qty: Int)] = entries
            // Whatever is in the box counts, graded or not: you put it there. Elsewhere, only
            // copies you could actually play.
            .filter { !$0.isSold && ($0.groupId == deckId || Deck.isPlayable($0)) }
            .sorted { rank($0) < rank($1) }
            .map { ($0, key($0.cardId), $0.qty) }

        /// Loose cards before filed ones, cards you mean to trade last, then oldest first.
        func rank(_ e: CollectionEntry) -> (Int, Date, String) {
            ((e.isForTrade ? 2 : 0) + (e.groupId.isEmpty ? 0 : 1), e.addedAt, e.id)
        }

        var out = list.map { Line(line: $0, isBasicEnergy: Deck.isBasicEnergy(card($0.cardId))) }
        let keys = list.map { key($0.cardId) }

        func take(_ i: Int, from scope: (CollectionEntry) -> Bool, exact: Bool, use: (inout Line, CollectionEntry, Int) -> Void) {
            for j in left.indices where left[j].qty > 0 && scope(left[j].entry) {
                let need = out[i].line.qty - out[i].here - out[i].freeCount - out[i].elsewhereCount
                guard need > 0 else { return }
                guard exact ? left[j].entry.cardId == out[i].line.cardId : left[j].key == keys[i] else { continue }
                let n = min(need, left[j].qty)
                left[j].qty -= n
                use(&out[i], left[j].entry, n)
            }
        }
        func pass(_ scope: (CollectionEntry) -> Bool, _ use: (inout Line, CollectionEntry, Int) -> Void) {
            for exact in [true, false] {
                for i in out.indices { take(i, from: scope, exact: exact, use: use) }
            }
        }

        pass({ $0.groupId == deckId }) { line, _, n in line.here += n }
        pass({ !deckIds.contains($0.groupId) }) { line, e, n in line.free.append(Pick(entryId: e.id, qty: n)) }
        pass({ $0.groupId != deckId && deckIds.contains($0.groupId) }) { line, e, n in
            line.elsewhere[e.groupId, default: []].append(Pick(entryId: e.id, qty: n))
        }

        return DeckStatus(lines: out, extra: left.reduce(0) { $0 + ($1.entry.groupId == deckId ? $1.qty : 0) })
    }
}

extension CopySplit {
    /// `n` copies out of a row, as one new row — the many-at-once sibling of `takeOne`, for a deck
    /// that wants two of your four. Same rule: the per-row totals are shared out and still add up.
    ///
    /// The part that leaves is a plain copy: photos, centering, the ID, the cert, the history and
    /// the exact pocket belong to the row they were recorded on.
    static func take(_ n: Int, from e: CollectionEntry, newId: String) -> (rest: CollectionEntry?, part: CollectionEntry) {
        guard n < e.qty, n > 0 else { return (nil, e) }
        func share(_ total: Double?) -> (rest: Double?, part: Double?) {
            guard let total else { return (nil, nil) }
            let rest = (total * Double(e.qty - n) / Double(e.qty) * 100).rounded() / 100
            return (rest, ((total - rest) * 100).rounded() / 100)
        }
        let paid = share(e.pricePaid), fee = share(e.gradingFeeUsd)
        var rest = e, part = e
        rest.qty = e.qty - n
        rest.pricePaid = paid.rest
        rest.gradingFeeUsd = fee.rest
        part.id = newId
        part.qty = n
        part.pricePaid = paid.part
        part.gradingFeeUsd = fee.part
        part.photos = nil
        part.centering = nil
        part.copyId = nil
        part.copyLink = nil
        part.certNumber = nil
        part.events = nil
        if part.place?.isSpecificSpot == true { part.place = part.place.map { PlaceRef(placeId: $0.placeId) } }
        return (rest, part)
    }
}

/// Moving copies into and out of deck boxes. Pure: returns the rows to write and what they were,
/// so the model makes one write and one undo (`FilingResult`).
enum DeckFiling {
    /// Move these copies behind `groupId` ("" = no divider). Part of a stack splits off; an arrival
    /// identical to a plain copy already there joins it, exactly as adding one does.
    static func move(_ picks: [DeckStatus.Pick], to groupId: String, entries: [CollectionEntry],
                     newId: () -> String = { UUID().uuidString }) -> FilingResult {
        let before = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var working = entries
        var result = FilingResult()
        for pick in picks {
            guard pick.qty > 0, let i = working.firstIndex(where: { $0.id == pick.entryId }),
                  !working[i].isSold, working[i].groupId != groupId else { continue }
            let source = working[i]
            let (rest, taken) = CopySplit.take(min(pick.qty, source.qty), from: source, newId: newId())
            var part = taken
            part.groupId = groupId
            if let rest {
                working[i] = rest
                result.write(rest, was: before[rest.id])
            }
            if let t = working.firstIndex(where: { $0.id != part.id && $0.isSameCopy(as: part) }) {
                working[t].qty += part.qty
                result.write(working[t], was: before[working[t].id])
                if rest == nil {
                    working.removeAll { $0.id == part.id }
                    result.remove(part.id, was: before[part.id])
                }
            } else {
                if rest == nil { working[i] = part } else { working.append(part) }
                result.write(part, was: before[part.id])
            }
        }
        return result
    }
}
