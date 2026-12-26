import Foundation

/// Narrows an OCR-plate read to a ranked candidate pool and scores per-candidate OCR/twin
/// agreement, feeding `ScanSession`'s F1 lock gate. `CandidateIndex` is the production
/// conformance; tests inject a deterministic stub
/// since the fingerprint fixture ids aren't real catalog cards and can't be OCR-narrowed.
protocol CandidateNarrowing {
    func pool(fields: OcrFields) -> [String]
    func consistency(cardId: String, fields: OcrFields, pool: Set<String>) -> CandidateConsistency
    /// Every OTHER catalog card printed under exactly this card's name ("Mina" sm8-183 for sm8-211).
    func sameNameCards(as cardId: String) -> [String]
    /// The frame's OCR read this card's own collector number.
    func numberAgrees(cardId: String, fields: OcrFields) -> Bool
}

extension CandidateNarrowing {
    // Defaults keep today's behaviour for narrowings that can't answer: no siblings, so
    // `SameNameCheck` never steps in.
    func sameNameCards(as cardId: String) -> [String] { [] }
    func numberAgrees(cardId: String, fields: OcrFields) -> Bool { true }
}

final class CandidateIndex: CandidateNarrowing {
    private var byNumberTotal: [String: [String]] = [:]   // "normalizedNumber/total" -> [cardId]
    private var byNumber: [String: [String]] = [:]        // "normalizedNumber" -> [cardId]
    // RAW catalog number (never Int-collapsed) + hp + basename + setId, keyed by card id —
    // feeds pool()'s number/hp signals (raw number avoids the promo regression: a shared "-1"
    // bucket would let one promo's number match every other promo's card) and consistency()'s
    // name/denominator checks.
    private var byId: [String: (name: String, number: String, hp: Int?, basename: String, setId: String)] = [:]
    // printed_total per set, cached at init (store.printedTotal is a per-call DB hit) — twins()
    // stays live since card_twin lookups are already cheap single-row reads.
    private var printedTotalBySet: [String: Int] = [:]
    /// Lowercased full catalog name -> every card id printed under it (SameNameCheck).
    private var byName: [String: [String]] = [:]
    /// The card's German, Italian, French, Spanish and Portuguese names (where they differ from the
    /// English), as `baseName` forms of the accent-folded name — the name check's second chance.
    private var translatedBase: [String: [String]] = [:]
    /// Accent-folded words (3+ letters) of those names → card ids, sorted for prefix lookup — the
    /// text pass's second chance, beside the English FTS one.
    private var translatedWords: [(word: String, ids: [String])] = []
    private let store: CatalogStore

    init(store: CatalogStore, names: CardNames = .bundled) throws {
        self.store = store
        for set in try store.sets() {
            let total = set.total                        // catalog set total
            printedTotalBySet[set.id] = try store.printedTotal(setId: set.id)
            for c in try store.cards(inSet: set.id) {
                // Numeric catalog numbers normalize (strip leading zeros) to match OCR's
                // leading-zero-stripped query numbers; non-numeric (promo) numbers keep their
                // raw form instead of collapsing to a shared "-1" bucket.
                let normalized = Int(c.number).map(String.init) ?? c.number
                byNumberTotal["\(normalized)/\(total)", default: []].append(c.id)
                byNumber[normalized, default: []].append(c.id)
                byId[c.id] = (c.name.lowercased(), c.number, c.hp, Self.baseName(c.name), set.id)
                byName[c.name.lowercased(), default: []].append(c.id)
            }
        }
        // Translations only for cards this catalog has: the names file covers every TCGdex card,
        // and a translated name must never put a card the catalog can't show into the pool.
        var words: [String: [String]] = [:]
        for (id, langs) in names.names where byId[id] != nil {
            let folded = langs.values.map(CardLanguageReading.fold)
            translatedBase[id] = Array(Set(folded.map(Self.baseName))).filter { $0.count >= 3 }.sorted()
            for w in Set(folded.flatMap { $0.components(separatedBy: CharacterSet.alphanumerics.inverted) })
            where w.count >= 3 {
                words[w, default: []].append(id)
            }
        }
        translatedWords = words.map { ($0.key, $0.value.sorted()) }.sorted { $0.word < $1.word }
    }

    /// Cards whose translated name has a word the OCR read. A token matches a word it equals, or —
    /// four letters or more, because Vision breaks long German words — a word it begins.
    private func translatedTextIds(_ tokens: [String]) -> Set<String> {
        guard !translatedWords.isEmpty else { return [] }
        var out = Set<String>()
        for token in Set(tokens.map(CardLanguageReading.fold)) {
            // First word >= token: binary search on the sorted list.
            var lo = 0, hi = translatedWords.count
            while lo < hi { let mid = (lo + hi) / 2; if translatedWords[mid].word < token { lo = mid + 1 } else { hi = mid } }
            var i = lo
            while i < translatedWords.count, translatedWords[i].word.hasPrefix(token) {
                if translatedWords[i].word == token || token.count >= 4 { out.formUnion(translatedWords[i].ids) }
                i += 1
            }
        }
        return out
    }

    func sameNameCards(as cardId: String) -> [String] {
        guard let name = byId[cardId]?.name else { return [] }
        return (byName[name] ?? []).filter { $0 != cardId }.sorted()
    }

    func numberAgrees(cardId: String, fields: OcrFields) -> Bool {
        guard let info = byId[cardId] else { return false }
        return matchesNumber(info.number, fields.numerators)
    }

    func candidates(number: String?, total: Int?, name: String?) -> [String] {
        guard let number else { return [] }
        let lname = name?.lowercased()

        // 1. Exact number+total — near-unique when the printed denominator matches the catalog total.
        var ids: [String] = []
        if let total { ids = byNumberTotal["\(number)/\(total)"] ?? [] }

        // 2. Fallback: the PRINTED total frequently differs from the catalog total (EX-era secret
        //    rares inflate it — e.g. printed "58/112" vs catalog total 116). When number+total
        //    misses, gate on number + name instead. Require a name so the set stays small.
        if ids.isEmpty, let lname, !lname.isEmpty {
            ids = (byNumber[number] ?? []).filter { nameMatches($0, lname) }
        }

        // 3. Narrow a cross-set number+total hit by name when we have one.
        if ids.count > 1, let lname, !lname.isEmpty {
            let narrowed = ids.filter { nameMatches($0, lname) }
            if !narrowed.isEmpty { ids = narrowed }
        }
        return ids
    }

    private func nameMatches(_ cardId: String, _ lname: String) -> Bool {
        let cardName = byId[cardId]?.name ?? ""
        return cardName.contains(lname) || lname.contains(cardName)
    }

    // MARK: - E2 soft-narrow pool

    /// Ranked pool of candidate card ids for the visual matcher to confirm. Soft-narrow: a card
    /// matching EITHER the text pass (name/attack-name via FTS) OR the number pass is a
    /// candidate — nothing is hard-excluded here (F1 does the strict lock checks). Ranked by
    /// field agreement (text match + number match + hp match), capped at 160.
    /// Ported from `fingerprint/eval/scorer.py`'s proven pool block, extended with FTS-backed
    /// attack-name narrowing (Plan 1 indexed attack names into `card_text.body`).
    func pool(fields: OcrFields) -> [String] {
        let tokens = significantTokens(fields.rawText)
        let textIds = Set((try? store.cardIdsMatchingText(tokens: tokens)) ?? [])
            .union(translatedTextIds(tokens))

        var numberMatchIds = Set<String>()
        for (id, info) in byId where matchesNumber(info.number, fields.numerators) {
            numberMatchIds.insert(id)
        }

        let poolIds = textIds.union(numberMatchIds)
        guard !poolIds.isEmpty else { return [] }

        // The printed denominator, used for RANKING only — never to filter. `consistency()` has
        // always compared it (same expression, line ~134) but only AFTER the visual match, to
        // validate a winner we'd already paid for. As a narrowing signal it is the most
        // discriminating thing OCR gives us: "066" matches roughly one card per set across the
        // whole catalog, while "066" + printed total 182 is near-unique.
        //
        // Why this matters more than it looks: `matchRanked` early-exits after any batch of 16
        // where the leader clears stopFloor/stopRatio, so cost is set by WHERE the right card sits
        // in this list, not by the 160 cap. Without the denominator the true card ties on
        // agreement with every other text+number hit and the tie breaks by id ASCENDING — pure
        // alphabetical luck. Measured on an iPad 2026-07-27: sv10-066 won 96 inliers to 17, an
        // instant early-exit, but sorted behind A2b-*, bw7-* and me02.5-* so dozens of wrong cards
        // were RANSAC'd first — 5.0s per heavy frame, 0.25/s.
        //
        // Ranking, not filtering, is deliberate: the printed total often differs from the catalog
        // total (EX-era secret rares inflate it — see `candidates(number:total:name:)` step 2), so
        // a mismatch must cost the card its bonus, never its place in the pool.
        let denominator = fields.denominator.flatMap(Int.init)
        let scored: [(id: String, agreement: Int)] = poolIds.map { id in
            let textMatch = textIds.contains(id)
            let numberMatch = numberMatchIds.contains(id)
            let hpMatch = fields.hp != nil && byId[id]?.hp == fields.hp
            let denomMatch = denominator != nil
                && byId[id].map { printedTotalBySet[$0.setId] == denominator } == true
            let agreement = (textMatch ? 1 : 0) + (numberMatch ? 1 : 0) + (hpMatch ? 1 : 0)
                + (denomMatch ? 1 : 0)
            return (id, agreement)
        }

        // Sort by agreement DESC; break ties by id for a deterministic pool (both passes draw
        // from Sets, which have no inherent order).
        return scored
            .sorted { $0.agreement != $1.agreement ? $0.agreement > $1.agreement : $0.id < $1.id }
            .prefix(160)
            .map(\.id)
    }

    /// Lowercased alphanumeric words of length >= 3, for the FTS text pass.
    private func significantTokens(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
    }

    /// Mirrors scorer.py's `cn in numerators or cn.upper() in numerators or cn.lstrip('0') in
    /// numerators` — `cn` is the RAW catalog number string.
    private func matchesNumber(_ cn: String, _ numerators: [String]) -> Bool {
        guard !numerators.isEmpty else { return false }
        if numerators.contains(cn) { return true }
        if numerators.contains(cn.uppercased()) { return true }
        return numerators.contains(String(cn.drop { $0 == "0" }))
    }

    // MARK: - F1 consistency (name/denominator/twin agreement for the visual winner)

    /// Per-candidate OCR/twin agreement for `ScanSession`'s lock gate. `cardId` is the visual
    /// (RANSAC) winner; `fields` is this frame's full-plate OCR read; `pool` is the narrowing
    /// pool the winner was confirmed against.
    func consistency(cardId: String, fields: OcrFields, pool: Set<String>) -> CandidateConsistency {
        guard let info = byId[cardId] else {
            return CandidateConsistency(nameAgrees: false, denomOk: fields.denominator == nil, hasTwinInPool: false)
        }
        // ⚠️ Both sides are squashed to alphanumerics, and that is a correctness fix rather than a
        // loosening. `baseName` normalizes the CATALOG side (strips apostrophes, "mega ", mechanic
        // suffixes) while the OCR side was compared raw — so a card whose name Vision read perfectly
        // still failed, because Vision decides word breaks and punctuation for itself. Measured on
        // Tomas's two device pages: "GarchompEX" vs `garchomp-ex`, "Team Rocket's Moltres(" vs
        // `team rockets moltres`, "Ethan's Ho-Ohe" vs `ethans ho-oh` — three correct winners refused
        // by a comparison neither side was wrong about. A genuinely garbled read ("MegaChanizardXex"
        // for Charizard) still fails, which is what this leg is for.
        var nameAgrees = info.basename.count >= 3
            && Self.squashed(fields.rawText).contains(info.basename)
        // A German, Italian, French, Spanish or Portuguese printing prints its own name. Same
        // squashed comparison, on accent-folded text: OCR is pinned to en-US and drops the accents
        // ("Schwäche" comes back "Schwache") about as often as it keeps them.
        if !nameAgrees, let translated = translatedBase[cardId] {
            let folded = Self.squashed(CardLanguageReading.fold(fields.rawText))
            nameAgrees = translated.contains { folded.contains($0) }
        }
        let denomOk: Bool
        if let denominator = fields.denominator {
            denomOk = printedTotalBySet[info.setId] == Int(denominator)
        } else {
            denomOk = true
        }
        let twins = (try? store.twins(cardId: cardId)) ?? []
        let hasTwinInPool = !twins.isDisjoint(with: pool)
        return CandidateConsistency(nameAgrees: nameAgrees, denomOk: denomOk, hasTwinInPool: hasTwinInPool)
    }

    /// Ports `scorer.py`'s `base_name(n)`: lowercase, strip stage/mechanic suffixes and
    /// "mega "/apostrophes, so OCR text (which never prints "EX"/"VMAX" as part of the base
    /// species name search) can still substring-match the card's core name — then `squashed`,
    /// because the thing it is compared against is squashed too.
    private static func baseName(_ name: String) -> String {
        var n = name.lowercased()
        for suffix in [" ex", " vmax", " vstar", " v", " lv.x"] {
            n = n.replacingOccurrences(of: suffix, with: "")
        }
        return squashed(n.replacingOccurrences(of: "mega ", with: ""))
    }

    /// Lowercased alphanumerics, nothing else. ⚠️ Vision decides for itself where the word breaks
    /// and the punctuation go — "Team Rocket's Moltres" comes back as one word as readily as three
    /// — so any comparison against a catalog name has to happen in a space where that choice cannot
    /// matter. Both sides, always: normalizing one is the bug this exists to fix.
    private static func squashed(_ s: String) -> String {
        String(String.UnicodeScalarView(s.lowercased().unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)))
    }
}
