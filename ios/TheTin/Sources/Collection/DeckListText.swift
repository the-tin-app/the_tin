import Foundation

/// Plain-text deck lists, the kind Pokémon TCG Live and most deck sites copy and paste:
///
///     Pokémon: 2
///     4 Abra MEW 63
///     2 Alakazam ex MEW 65
///
///     Trainer: 1
///     4 Ultra Ball SVI 196
///
///     Energy: 1
///     8 Basic {P} Energy SVE 5
///
///     Total Cards: 18
///
/// Reading is two steps so most of it is testable without a catalog: `parse` turns text into
/// (count, name, set code, number), and `resolve` finds each one among the catalog's cards.
enum DeckListText {
    struct Raw: Equatable {
        var qty: Int
        var name: String
        /// "MEW", "BRS-TG"… upper-cased; nil when the line has only a name.
        var code: String?
        var number: String?
        /// The line as pasted, for telling the owner which ones weren't found.
        var source: String
    }

    // MARK: Reading

    static func parse(_ text: String) -> [Raw] {
        text.split(whereSeparator: \.isNewline).compactMap { parseLine(String($0)) }
    }

    /// nil for a heading, a total, a blank or anything that doesn't start with a count.
    static func parseLine(_ line: String) -> Raw? {
        let source = line.trimmingCharacters(in: .whitespaces)
        var words = source.split(whereSeparator: \.isWhitespace).map(String.init)
        // "* 4 Abra" (older exports), "4x Abra", "4× Abra".
        if words.first == "*" || words.first == "-" { words.removeFirst() }
        guard let first = words.first else { return nil }
        let digits = first.last.map { "xX×".contains($0) } == true ? String(first.dropLast()) : first
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let qty = Int(digits), (1...999).contains(qty) else { return nil }
        words.removeFirst()
        // A trailing "PH" is TCG Live's mark for a parallel holo; the card is the same.
        if words.count > 3, words.last == "PH" { words.removeLast() }

        var code: String?, number: String?
        if words.count >= 3, isNumber(words[words.count - 1]), isCode(words[words.count - 2]) {
            number = words.removeLast()
            code = words.removeLast()
        } else if words.count >= 2, isNumber(words[words.count - 1]), words[words.count - 1].contains(where: \.isNumber),
                  basicEnergy(words.dropLast().joined(separator: " ")) != nil {
            words.removeLast()   // "8 Psychic Energy 5": TCG Live leaves the set off its energies
        }
        let name = words.joined(separator: " ")
        guard !name.isEmpty else { return nil }
        return Raw(qty: qty, name: name, code: code, number: number, source: source)
    }

    /// "MEW", "SVI", "PR-SV", "BRS-TG", "30C": capitals, with a letter in it.
    private static func isCode(_ s: String) -> Bool {
        (2...7).contains(s.count) && s.contains(where: \.isLetter)
            && s.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-" || $0 == ":") }
    }

    /// "63", "TG23", "GG44", "SWSH284", "H11", "12a".
    private static func isNumber(_ s: String) -> Bool {
        s.count <= 8 && s.contains(where: \.isNumber) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static let energySymbols: [String: String] = [
        "{G}": "Grass", "{R}": "Fire", "{W}": "Water", "{L}": "Lightning", "{P}": "Psychic",
        "{F}": "Fighting", "{D}": "Darkness", "{M}": "Metal", "{Y}": "Fairy",
    ]

    /// "psychic" for "Basic {P} Energy", "Psychic Energy" and "Basic Psychic Energy".
    static func basicEnergy(_ name: String) -> String? { Deck.basicEnergyType(spelledOut(name)) }

    /// `{P}` → "Psychic", and curly quotes made straight.
    static func spelledOut(_ name: String) -> String {
        energySymbols.reduce(name) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    /// Names compared the way people retype them: no case, accents or curly quotes.
    static func fold(_ name: String) -> String {
        spelledOut(name).replacingOccurrences(of: "’", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "063" and "63", "TG09" and "TG9", are one number.
    static func fold(number: String) -> String {
        let s = number.uppercased()
        let prefix = s.prefix { !$0.isNumber }
        let rest = s.dropFirst(prefix.count).drop { $0 == "0" }
        return String(prefix) + (rest.first?.isNumber == true ? "" : "0") + String(rest)
    }

    struct Result: Equatable {
        var lines: [DeckLine] = []
        /// Lines that named no card in the catalog, as pasted.
        var unknown: [String] = []
        /// Lines matched by name to a different print, because the one named isn't in the catalog.
        var otherPrint: [String] = []
        var count: Int { lines.reduce(0) { $0 + $1.qty } }
    }

    /// - Parameters:
    ///   - named: the catalog's cards for a line, newest set first (`CatalogStore.deckCards`).
    static func resolve(_ raw: [Raw], named: (Raw) -> [CardRecord]) -> Result {
        var out = Result()
        for line in raw {
            let candidates = named(line)
            guard let newest = candidates.first else { out.unknown.append(line.source); continue }
            guard let number = line.number, basicEnergy(line.name) == nil else {
                out.lines.append(DeckLine(cardId: newest.id, qty: line.qty)); continue
            }
            let (sets, wanted) = SetCodes.lookup(code: line.code, number: number)
            let sameNumber = candidates.filter { fold(number: $0.number) == fold(number: wanted) }
            // Promos: a list says "PR-SW 284" where the card says SWSH284.
            let exact = sameNumber.first { sets.contains($0.setId) }
                ?? candidates.first { sets.contains($0.setId) && fold(number: $0.number.filter(\.isNumber)) == fold(number: wanted) }
            if let exact {
                out.lines.append(DeckLine(cardId: exact.id, qty: line.qty))
            } else if sets.isEmpty, sameNumber.count == 1 {
                // A set this build has no code for yet: the name and number settle it.
                out.lines.append(DeckLine(cardId: sameNumber[0].id, qty: line.qty))
            } else {
                out.lines.append(DeckLine(cardId: newest.id, qty: line.qty))
                out.otherPrint.append(line.source)
            }
        }
        out.lines = Deck.merged(out.lines)
        return out
    }

    // MARK: Writing

    /// The list as text, grouped the way TCG Live groups it. A card from a set with no code is
    /// written by name alone, which still reads back.
    static func text(_ lines: [DeckLine], card: (String) -> CardRecord?) -> String {
        var out: [String] = []
        for kind in Deck.Kind.allCases {
            let rows = lines.compactMap { l in card(l.cardId).map { (l.qty, $0) } }.filter { Deck.kind($0.1) == kind }
            guard !rows.isEmpty else { continue }
            let title: String
            switch kind {
            case .pokemon: title = "Pokémon"
            case .trainer: title = "Trainer"
            case .energy: title = "Energy"
            }
            out.append("\(title): \(rows.count)")
            out += rows.map { qty, card in
                var parts = ["\(qty)", card.name]
                if let code = SetCodes.code(forSet: card.setId) { parts += [code, shortNumber(card.number)] }
                return parts.joined(separator: " ")
            }
            out.append("")
        }
        // Cards this catalog doesn't know are left out of the rows, so out of the total too.
        let total = lines.reduce(0) { $0 + (card($1.cardId) == nil ? 0 : $1.qty) }
        out.append("Total Cards: \(total)")
        return out.joined(separator: "\n")
    }

    /// Plain numbers lose their padding ("063" → "63"), as printed lists write them.
    private static func shortNumber(_ n: String) -> String {
        n.allSatisfy(\.isNumber) ? String(Int(n) ?? 0) : n
    }
}
