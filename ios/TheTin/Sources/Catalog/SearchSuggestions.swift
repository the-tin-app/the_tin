import Foundation
import GRDB

/// "Did you mean Charizard?" for a search that found nothing.
///
/// Word by word, not name by name: in "charzard vmax 20/189" only the first word is wrong, and the
/// rest of what was typed has to survive. A word is suspect when nothing in the catalog has it, it is
/// compared with the words of every card, species, set and translated name, and a correction is only
/// offered once the corrected search has been run and found something.
///
/// An actor, so the word list is built once and everything here happens off the main thread. Only
/// asked after an empty search (`SearchModel`).
actor SearchSuggestions {
    private let store: CatalogStore
    private let names: @Sendable () -> TranslatedNameIndex
    private var words: SpellingWords?

    init(store: CatalogStore, names: @escaping @Sendable () -> TranslatedNameIndex) {
        self.store = store
        self.names = names
    }

    /// Searches close to `text`, best first, each of which finds something.
    func close(to text: String, limit: Int = 3) -> [String] {
        let query = SearchQuery.parse(text)
        guard !query.nameTokens.isEmpty, query.nameTokens.count <= 6, let words = wordList() else { return [] }
        var out: [String] = []
        for fix in fixes(query, words: words) {
            let candidate = SearchQuery.replacing(fix, in: text)
            guard !out.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }),
                  candidate.caseInsensitiveCompare(text) != .orderedSame, finds(candidate) else { continue }
            out.append(candidate)
            if out.count == limit { break }
        }
        return out
    }

    /// The same test the search itself ends on: a card or a set.
    private func finds(_ text: String) -> Bool {
        let query = SearchQuery.parse(text)
        if let found = try? store.search(query, names: names(), limit: 1), !found.cards.isEmpty { return true }
        return !((try? store.sets(named: query)) ?? []).isEmpty
    }

    /// What to change, cheapest first: each list is a replacement per word, nil where the word stays.
    private func fixes(_ query: SearchQuery, words: SpellingWords) -> [[String?]] {
        let typed = query.nameTokens
        // Words with a digit are numbers and promo codes: a near miss there is another card.
        let suspect = typed.indices.filter { i in
            !typed[i].contains(where: \.isNumber) && !finds(typed[i])
        }
        var all: [(cost: Int, fix: [String?])] = []

        if !suspect.isEmpty {
            var partial: [(cost: Int, fix: [String?])] = [(0, typed.map { _ in nil })]
            for i in suspect {
                let close = words.close(to: typed[i], limit: suspect.count == 1 ? 8 : 3)
                partial = partial.flatMap { p in
                    close.map { word in
                        var fix = p.fix
                        fix[i] = word.text
                        return (p.cost + word.cost, fix)
                    }
                }
            }
            all += partial
        }
        // One name typed with a space in it: "char izard", "mew two".
        if (2...3).contains(typed.count), !typed.contains(where: { $0.contains(where: \.isNumber) }),
           let whole = words.close(to: typed.joined(), limit: 1).first, whole.cost <= 1 {
            all.append((whole.cost, [whole.text] + typed.dropFirst().map { _ in "" }))
        }
        // Each one is a search, so there is an end to it. Stable, so equal costs keep their rank.
        return all.enumerated().sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
            .prefix(12).map(\.element.fix)
    }

    private func wordList() -> SpellingWords? {
        if let words { return words }
        guard let cards = try? store.cardNameCounts() else { return nil }
        let built = SpellingWords(cards: cards, species: ((try? store.pokemon()) ?? []).map(\.name),
                                  sets: ((try? store.sets()) ?? []).map(\.name),
                                  translated: names().distinctNames)
        words = built
        return built
    }
}

/// Every word a search could have meant, and the closest of them to a misspelled one.
struct SpellingWords {
    struct Close: Equatable {
        let text: String
        let cost: Int
    }

    private struct Word {
        let key: [UInt32]
        let text: String
        /// Cards with the word in their name: of two words equally close, the better known one.
        var cards: Int
        /// The English catalog's words come before other languages'.
        let isEnglish: Bool
        /// A name of several words, run together. Never guessed from its start: "evolvng" beside
        /// "skies" is the word Evolving, not the whole set name again.
        let isRun: Bool
    }
    private let words: [Word]

    init(cards: [(name: String, count: Int)], species: [String], sets: [String], translated: [String] = []) {
        var found: [[UInt32]: Word] = [:]
        func add(_ text: String, key: String, cards: Int, english: Bool, run: Bool = false) {
            guard key.count >= 3, !key.contains(where: \.isNumber) else { return }
            let key = key.unicodeScalars.map(\.value)
            if found[key] != nil { found[key]!.cards += cards }
            else { found[key] = Word(key: key, text: text, cards: cards, isEnglish: english, isRun: run) }
        }
        func addWords(of name: String, cards: Int, english: Bool) {
            for word in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                add(String(word), key: Self.key(String(word)), cards: cards, english: english)
            }
        }
        for card in cards { addWords(of: card.name, cards: card.count, english: true) }
        // Names of more than one word as one word too: "mrmime", "farfetchd", "teamup".
        for name in species + sets where TranslatedNameIndex.words(name).count > 1 {
            add(name, key: Self.key(name), cards: 1, english: true, run: true)
        }
        for name in sets { addWords(of: name, cards: 1, english: true) }
        for name in translated { addWords(of: name, cards: 1, english: false) }
        words = found.values.sorted { $0.text < $1.text }
    }

    private static func key(_ text: String) -> String { TranslatedNameIndex.words(text).joined() }

    /// The words nearest to `typed`, nearest first; none when nothing is near enough to be a typo.
    func close(to typed: String, limit: Int) -> [Close] {
        let key = Self.key(typed).unicodeScalars.map(\.value)
        guard key.count >= 3 else { return [] }
        let allowed = key.count <= 4 ? 1 : key.count <= 8 ? 2 : 3
        var near: [(word: Word, cost: Int)] = []
        var best = allowed
        for word in words {
            guard let cost = Self.cost(key, word.key, allowed: min(allowed, best + 1), starts: !word.isRun) else { continue }
            // Two slips and another first letter is another word, not a typo.
            if cost > 1, key[0] != word.key[0] { continue }
            best = min(best, cost)
            near.append((word, cost))
        }
        return near.filter { $0.cost <= best + 1 }.sorted { a, b in
            if a.cost != b.cost { return a.cost < b.cost }
            let first = (a: a.word.key[0] == key[0], b: b.word.key[0] == key[0])
            if first.a != first.b { return first.a }
            if a.word.isEnglish != b.word.isEnglish { return a.word.isEnglish }
            return a.word.cards != b.word.cards ? a.word.cards > b.word.cards : a.word.text < b.word.text
        }
        .prefix(limit).map { Close(text: $0.word.text, cost: $0.cost) }
    }

    /// How many slips apart two words are: a letter missing, extra, wrong, or swapped with its
    /// neighbour. A word still being typed ("charz") may also be the start of a longer one, for one
    /// more. nil when it's over `allowed`.
    static func cost(_ typed: [UInt32], _ word: [UInt32], allowed: Int, starts: Bool = true) -> Int? {
        let n = typed.count
        guard word.count + allowed >= n else { return nil }
        let asStart = starts && n >= 5 && word.count > n
        guard asStart || word.count <= n + allowed else { return nil }
        let m = min(word.count, n + allowed)
        var before = [Int](repeating: 0, count: m + 1)
        var above = Array(0...m)
        var row = above
        for i in 1...n {
            row[0] = i
            var smallest = i
            for j in 1...m {
                var d = min(above[j] + 1, row[j - 1] + 1, above[j - 1] + (typed[i - 1] == word[j - 1] ? 0 : 1))
                if i > 1, j > 1, typed[i - 1] == word[j - 2], typed[i - 2] == word[j - 1] {
                    d = min(d, before[j - 2] + 1)
                }
                row[j] = d
                smallest = min(smallest, d)
            }
            if smallest > allowed { return nil }
            (before, above, row) = (above, row, before)
        }
        var cost = word.count == m ? above[m] : Int.max
        if asStart { cost = min(cost, above.min()! + 1) }
        return cost <= allowed ? cost : nil
    }
}

extension SearchQuery {
    /// `text` with its name words changed, and its numbers, hp: and "quoted text" as they were typed.
    /// `words` has one item per name word, in order: nil keeps it, "" drops it.
    static func replacing(_ words: [String?], in text: String) -> String {
        let phrase = text.range(of: "\"[^\"]+\"", options: .regularExpression)
        var next = 0
        func changed(_ part: Substring) -> [String] {
            part.replacingOccurrences(of: "\"", with: " ").split(whereSeparator: \.isWhitespace).map { piece in
                let word = String(piece)
                guard parse(word).nameTokens == [word] else { return word }
                defer { next += 1 }
                return next < words.count ? words[next] ?? word : word
            }
        }
        guard let phrase else { return changed(text[...]).filter { !$0.isEmpty }.joined(separator: " ") }
        let before = changed(text[..<phrase.lowerBound])
        let after = changed(text[phrase.upperBound...])
        return (before + [String(text[phrase])] + after).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension CatalogStore {
    /// Every distinct card name, and how many cards have it.
    func cardNameCounts() throws -> [(name: String, count: Int)] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT name, COUNT(*) AS n FROM card GROUP BY name")
                .map { (name: $0["name"], count: $0["n"]) }
        }
    }
}
