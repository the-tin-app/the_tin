import Foundation
import GRDB

struct CatalogSearchResult {
    var cards: [CardRecord]
    /// card id → the translated name that found it, "Glurak (German)". Only for cards the English
    /// name didn't find.
    var translated: [String: String]
}

extension CatalogStore {
    /// The search every screen uses: the English catalog search, plus cards whose German, Italian,
    /// French, Spanish or Portuguese name was typed ("Glurak" → Charizard).
    ///
    /// Order: English cards with the words in their NAME, then translated-name hits, then English
    /// cards that only have the words in an attack or its text. Without that a short French name
    /// ("Tic", which is Klink) sits below a hundred cards whose attack text begins the same way,
    /// and past `limit` it isn't there at all. When no translated name matches, or only names of
    /// cards the English search already leads with, the English order is untouched.
    func search(_ query: SearchQuery, names: TranslatedNameIndex, limit: Int = 100) throws -> CatalogSearchResult {
        let english = try search(query, limit: limit)
        let matches = names.matches(query.nameTokens)
        guard !matches.isEmpty else { return CatalogSearchResult(cards: english, translated: [:]) }

        let byName = english.filter { TranslatedNameIndex.name($0.name, begins: query.nameTokens) }
        let already = Set(byName.map(\.id))
        // First match wins: `matches` is best first, so a card gets the closest of its names.
        var caption: [String: String] = [:]
        var ids: [String] = []
        for match in matches {
            for id in match.cardIds where caption[id] == nil && !already.contains(id) {
                caption[id] = match.caption
                ids.append(id)
            }
        }
        let translated = try cards(ids: ids, matching: query, limit: max(0, limit - byName.count))
        guard !translated.isEmpty else { return CatalogSearchResult(cards: english, translated: [:]) }
        let shown = Set(translated.map(\.id))
        let rest = english.filter { !already.contains($0.id) && !shown.contains($0.id) }
        let all = byName + translated + rest
        let phone = try phoneGameSetIds()
        let cards = all.filter { !phone.contains($0.setId) } + all.filter { phone.contains($0.setId) }
        return CatalogSearchResult(cards: Array(cards.prefix(limit)),
                                   translated: caption.filter { shown.contains($0.key) })
    }

    /// Sets whose name has every typed word at the start of one of its words: "evolving", "sky
    /// evol", "151". Phone-game sets last, then the newest first, as the catalog lists them.
    func sets(named query: SearchQuery, limit: Int = 5) throws -> [SetRecord] {
        guard !query.nameTokens.isEmpty, query.hp == nil, query.number == nil, query.textPhrase == nil else { return [] }
        let found = SetNameSearch.matches(query.nameTokens.joined(separator: " "), in: try sets())
        return Array(found.prefix(limit))
    }

    private func phoneGameSetIds() throws -> Set<String> {
        Set(try sets().filter(Self.isPhoneGameSet).map(\.id))
    }

    /// Cards of the phone game go after every card that was printed: nobody has one in hand, and
    /// they have no price. Ordered in SQL, so `LIMIT` keeps the printed ones.
    private static let printedFirst = """
        card.set_id IN (SELECT id FROM set_info WHERE era LIKE '%Pocket%')
        """

    /// Species whose German, Italian, French, Spanish or Portuguese name was typed, for the Dex.
    /// The names file is per card, so this goes through cards named exactly after their species:
    /// "Glurak" is Charizard's, while "Team Rockets Smogon" says nothing about Koffing's own name.
    func dexIds(translatedName text: String, names: TranslatedNameIndex) throws -> Set<Int> {
        let ids = names.matches([text]).flatMap(\.cardIds)
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try dbQueue.read { db in
            try Set(Int.fetchAll(db, sql: """
                SELECT DISTINCT d.dex_id FROM json_each(?) AS wanted
                JOIN card ON card.id = wanted.value
                JOIN card_dex d ON d.card_id = card.id
                JOIN pokemon p ON p.dex_id = d.dex_id AND p.name = card.name
                """, arguments: [list]))
        }
    }

    /// The given cards that pass the query's hp, number and "quoted text" filters, in id-list order.
    /// ids go in as one JSON argument: a short prefix can match thousands of names, more than a
    /// list of `?` may hold. Ids the catalog doesn't have (a names file newer than it) drop out.
    private func cards(ids: [String], matching query: SearchQuery, limit: Int) throws -> [CardRecord] {
        guard !ids.isEmpty, limit > 0 else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let hp = Self.hpFilter(query), number = Self.numberFilter(query)
        var textSQL = ""
        var textArgs: [DatabaseValueConvertible] = []
        if let phrase = query.textPhrase {
            textSQL = " AND card.id IN (SELECT card_id FROM card_text WHERE card_text MATCH ?)"
            textArgs = ["body : \(ftsQuoted(phrase))"]
        }
        let sql = """
            SELECT card.* FROM json_each(?) AS wanted JOIN card ON card.id = wanted.value
            WHERE 1=1\(hp.sql)\(number.sql)\(textSQL)
            ORDER BY wanted.key LIMIT ?
            """
        var args: [DatabaseValueConvertible] = [list]
        args += hp.args
        args += number.args
        args += textArgs
        args.append(limit)
        return try dbQueue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map(CatalogStore.cardRecord)
        }
    }

    /// Offline FTS5 search per spec §5.1: name/body prefix tokens (unqualified — matches a
    /// Pokémon name OR an attack/ability name/effect, so "slash" alone finds every card with a
    /// Slash attack), optional exact body phrase, optional HP filter, optional card-number filter.
    func search(_ query: SearchQuery, limit: Int = 100) throws -> [CardRecord] {
        guard !query.isEmpty else { return [] }

        var matchParts: [String] = []
        if !query.nameTokens.isEmpty {
            // No column qualifier ⇒ FTS5 matches either indexed column, so a plain word finds a
            // Pokémon name AND an attack/ability name/effect in the same pass (card_text.body is
            // populated from attack+ability name+effect text — see flatten-cards-db.ts).
            let prefixes = query.nameTokens.map { "\(ftsQuoted($0))*" }.joined(separator: " ")
            matchParts.append("(\(prefixes))")
        }
        if let phrase = query.textPhrase {
            matchParts.append("body : \(ftsQuoted(phrase))")
        }

        let (hpSQL, hpArgs) = Self.hpFilter(query)
        let (numberSQL, numberArgs) = Self.numberFilter(query)

        return try dbQueue.read { db in
            var results: [CardRecord]
            if matchParts.isEmpty {
                // HP/number-only query: plain column scan, no FTS involved.
                let sql = "SELECT * FROM card WHERE 1=1\(hpSQL)\(numberSQL) ORDER BY \(Self.printedFirst), name LIMIT ?"
                results = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(hpArgs + numberArgs + [limit]))
                    .map(CatalogStore.cardRecord)
            } else {
                let sql = """
                    SELECT card.* FROM card_text
                    JOIN card ON card.id = card_text.card_id
                    WHERE card_text MATCH ?\(hpSQL)\(numberSQL)
                    ORDER BY \(Self.printedFirst), bm25(card_text) LIMIT ?
                    """
                let args: [DatabaseValueConvertible] = [matchParts.joined(separator: " AND ")] + hpArgs + numberArgs + [limit]
                results = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                    .map(CatalogStore.cardRecord)
            }
            // "Charizard 4" is a Charizard numbered 4, and it goes first. Found this way, the words
            // were read as meant, so the cards that are only numbered 4 stay out.
            var named: [CardRecord] = []
            // Not when the query also names a number or a phrase of its own: this looks at neither.
            for reading in query.number == nil && query.textPhrase == nil ? query.namedNumbers : [] {
                let names = reading.names.map { "\(ftsQuoted($0))*" }.joined(separator: " ")
                named += try Row.fetchAll(db, sql: """
                    SELECT card.* FROM card_text
                    JOIN card ON card.id = card_text.card_id
                    WHERE card_text MATCH ? AND UPPER(LTRIM(card.number, '0')) = ?\(hpSQL)
                    ORDER BY \(Self.printedFirst), card.set_id LIMIT ?
                    """, arguments: StatementArguments(["name : (\(names))", reading.number] + hpArgs + [limit]))
                    .map(CatalogStore.cardRecord)
            }
            if !named.isEmpty {
                var seen = Set<String>()
                return Array((named + results).filter { seen.insert($0.id).inserted }.prefix(limit))
            }
            // A bare numeric-ish token ("25", "swsh123") also matches card numbers — promos have
            // numerator-only numbers the FTS index can't see. FTS relevance first, number matches
            // appended after (deduped); other filters (hp) still apply.
            if query.number == nil, let candidate = query.numberCandidate, results.count < limit {
                let extra = try Row.fetchAll(db, sql: """
                    SELECT * FROM card WHERE UPPER(LTRIM(number, '0')) = ?\(hpSQL)
                    ORDER BY \(Self.printedFirst), set_id, number LIMIT ?
                    """, arguments: StatementArguments([candidate] + hpArgs + [limit - results.count]))
                    .map(CatalogStore.cardRecord)
                let seen = Set(results.map(\.id))
                results += extra.filter { !seen.contains($0.id) }
            }
            return results
        }
    }

    private static func hpFilter(_ query: SearchQuery) -> (sql: String, args: [DatabaseValueConvertible]) {
        switch query.hp {
        case .exact(let v): return (" AND card.hp = ?", [v])
        case .range(let min, let max):
            var sql = ""
            var args: [DatabaseValueConvertible] = []
            if let min { sql += " AND card.hp >= ?"; args.append(min) }
            if let max { sql += " AND card.hp <= ?"; args.append(max) }
            return (sql, args)
        case nil: return ("", [])
        }
    }

    private static func numberFilter(_ query: SearchQuery) -> (sql: String, args: [DatabaseValueConvertible]) {
        guard let number = query.number else { return ("", []) }
        // Normalized equality on both sides (uppercase + leading-zero strip, mirroring the
        // pipeline's normalizeNumber): "#25" matches "025" promos, "#tg20" matches "TG20".
        var sql = " AND UPPER(LTRIM(card.number, '0')) = ?"
        var args: [DatabaseValueConvertible] = [number.local]
        if let total = number.total {
            // The printed denominator lands in either `total` or `printed_total` depending on
            // era (secret rares push `total` past the printed count) — accept either.
            sql += " AND card.set_id IN (SELECT id FROM set_info WHERE total = ? OR printed_total = ?)"
            args += [total, total]
        }
        return (sql, args)
    }

    /// FTS5 string literal: double internal quotes, wrap in quotes. Neutralizes operator injection.
    private func ftsQuoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Body/name FTS token helper for E2's soft-narrow text pass. Unqualified `MATCH` (no
    /// `name :` / `body :` column filter) searches BOTH `name` and `body`, so a single query
    /// covers card-name matches AND attack-name matches (Plan 1 indexed attack names into
    /// `card_text.body`) — this is the "biggest win" narrowing signal from the OCR spike.
    /// Tokens shorter than 3 chars are dropped as too noisy for prefix MATCH; `[]` in ⇒ `[]` out
    /// (never falls back to matching everything).
    func cardIdsMatchingText(tokens: [String], limit: Int = 200) throws -> [String] {
        let usable = tokens.filter { $0.count >= 3 }
        guard !usable.isEmpty else { return [] }
        let matchExpr = "(" + usable.map { "\(ftsQuoted($0))*" }.joined(separator: " OR ") + ")"
        return try dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT card_id FROM card_text
                WHERE card_text MATCH ?
                ORDER BY bm25(card_text) LIMIT ?
                """, arguments: [matchExpr, limit])
        }
    }
}
