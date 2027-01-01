import Foundation

/// Finds cards by the name printed on a German, Italian, French, Spanish or Portuguese copy:
/// "Glurak" → Charizard.
///
/// The catalog's own text index is English only, and `card-names.json` already ships in the app
/// for the scanner, so this searches that file in memory instead of asking the catalog for more.
/// One entry per DISTINCT name (about 12,000 for 18,000 cards), which makes a plain scan per
/// keystroke cheap enough to need no further index.
final class TranslatedNameIndex: Sendable {
    /// One translated name, and the cards and languages that print it.
    struct Match: Equatable {
        let name: String
        let languages: [CardLanguage]
        let cardIds: [String]
        /// "Glurak (German)": what a search row shows, so a hit under another name explains itself.
        var caption: String { "\(name) (\(languages.map(\.label).joined(separator: ", ")))" }
    }

    private struct Entry {
        let match: Match
        let words: [String]
    }
    private let entries: [Entry]
    /// card id → every folded word of its translated names, for filtering lists of known cards.
    private let wordsByCard: [String: Set<String>]

    init(names: CardNames) {
        // (name → language → ids): one card's Spanish and Italian names are often the same word.
        var grouped: [String: (langs: Set<CardLanguage>, ids: Set<String>)] = [:]
        for (id, row) in names.names {
            for (lang, name) in row {
                grouped[name, default: ([], [])].langs.insert(lang)
                grouped[name]!.ids.insert(id)
            }
        }
        var byCard: [String: Set<String>] = [:]
        entries = grouped.map { name, group in
            let words = Self.words(name)
            for id in group.ids { byCard[id, default: []].formUnion(words) }
            return Entry(match: Match(name: name,
                                      languages: CardLanguage.pickerOrder.filter(group.langs.contains),
                                      cardIds: group.ids.sorted()),
                         words: words)
        }
        // Names closest to what was typed first: fewer words, then shorter, then alphabetical —
        // "Glurak" before "Glurak-VMAX" before "Team Rockets Glurak". Fixed here, so a query
        // only has to filter.
        .sorted {
            if $0.words.count != $1.words.count { return $0.words.count < $1.words.count }
            if $0.match.name.count != $1.match.name.count { return $0.match.name.count < $1.match.name.count }
            return $0.match.name < $1.match.name
        }
        wordsByCard = byCard
    }

    /// The bundled names, indexed once. Touch it off the main thread first (`SearchModel` does):
    /// reading the file is the one slow step.
    static let bundled = TranslatedNameIndex(names: .bundled)
    static let empty = TranslatedNameIndex(names: .empty)

    /// Each translated name once, for guessing at a misspelled one (`SearchSuggestions`).
    var distinctNames: [String] { entries.map(\.match.name) }

    /// Every translated name in which each typed word begins a word, best first. All the words
    /// have to be in the same name, exactly as an English name search works. A lone
    /// letter matches nothing: it begins thousands of names and means none of them.
    func matches(_ tokens: [String]) -> [Match] {
        let typed = tokens.flatMap(Self.words)
        guard typed.reduce(0, { $0 + $1.count }) >= 2 else { return [] }
        return entries.lazy.filter { Self.allBegin(typed, in: $0.words) }.map(\.match)
    }

    /// Whether one typed word is in the card's translated names, for lists already on screen (the
    /// tin, the wishlist). Stricter than `matches`, because these lists have no ranking to push a
    /// stray hit down: a whole word, or four letters or more of one. "drac" finds a Dracaufeu;
    /// "dra" stays with the Dratini its owner most likely meant.
    func card(_ cardId: String, has token: String) -> Bool {
        guard let words = wordsByCard[cardId] else { return false }
        let typed = Self.words(token)
        guard !typed.isEmpty else { return false }
        return typed.allSatisfy { t in
            words.contains(t) || (t.count >= 4 && words.contains { $0.hasPrefix(t) })
        }
    }

    /// Whether each typed word begins a word of `name`. Same rule for English and translated names.
    static func name(_ name: String, begins tokens: [String]) -> Bool {
        allBegin(tokens.flatMap(words), in: words(name))
    }

    private static func allBegin(_ typed: [String], in words: [String]) -> Bool {
        typed.allSatisfy { t in words.contains { $0.hasPrefix(t) } }
    }

    /// Accent- and case-folded words. ß, œ and æ are spelled out on both sides, since "Weisses"
    /// and "Noeufnoeuf" are how those names get typed on a keyboard without the letter.
    static func words(_ s: String) -> [String] {
        CardLanguageReading.fold(s)
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "œ", with: "oe")
            .replacingOccurrences(of: "æ", with: "ae")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
