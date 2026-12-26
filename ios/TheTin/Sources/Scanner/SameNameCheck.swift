import Foundation

/// Live scanner only: before a visual winner may be accepted, make sure no card with the same
/// printed name was skipped.
///
/// ⚠️ Why: `Matcher.matchRanked` stops at the first batch whose leader clears 20 inliers by 1.3×.
/// When the collector number isn't read, every printing of a name ties on pool agreement and the
/// tie breaks by id, so a different printing can sit a batch ahead of the real card, clear the
/// floor on shared frame and text structure, stop the match — and then pass the name check,
/// because the name IS the same. Measured on worn renders (langscan, 2026-12-26): Mina sm8-211
/// locked as sm8-183, Voltorb xy12-39 as bw9-32, Giratina VSTAR swsh11-212 as swsh11-131.
///
/// So when the leader's own number wasn't read and other catalog cards share its name, those
/// cards are compared too: every one in the pool, plus up to `outsideBudget` that the pool left
/// out. The candidates go back to `ScanSession` unchanged in kind, so its usual 1.3× margin
/// decides between them. A same-name card that still wasn't compared marks the leader
/// `sameNameUnresolved`, which turns a lock into the chooser. A read number keeps today's path.
enum SameNameCheck {
    /// Same-name cards compared from outside the pool, at most per frame: one `matchRanked` batch.
    static let outsideBudget = 16

    struct Outcome {
        let results: [MatchCandidate]
        /// Candidates that share a name with a card left uncompared.
        let unresolved: Set<String>
    }

    static func resolve(results: [MatchCandidate], query: CardFingerprint, fields: OcrFields,
                        pool: [String], narrowing: CandidateNarrowing,
                        match: ([String]) -> [MatchCandidate]) -> Outcome {
        var results = results
        var unresolved = Set<String>()
        var compared = Set(results.map(\.cardId))
        var handled = Set<String>()
        let poolSet = Set(pool)
        // At most twice: once for the leader, once more if a different name takes the lead.
        for _ in 0..<2 {
            guard let leader = results.first?.cardId, !handled.contains(leader),
                  !narrowing.numberAgrees(cardId: leader, fields: fields) else { break }
            let siblings = narrowing.sameNameCards(as: leader)
            guard !siblings.isEmpty else { break }
            let group = Set(siblings + [leader])
            handled.formUnion(group)
            let inPool = siblings.filter { poolSet.contains($0) && !compared.contains($0) }
            let outside = siblings.filter { !poolSet.contains($0) && !compared.contains($0) }
            let toCompare = inPool + outside.prefix(outsideBudget)
            if !toCompare.isEmpty {
                let extra = match(toCompare)
                compared.formUnion(toCompare)
                // Stable: the matcher's own order breaks ties, as before.
                results = (results + extra).enumerated()
                    .sorted { $0.element.inliers != $1.element.inliers ? $0.element.inliers > $1.element.inliers
                                                                       : $0.offset < $1.offset }
                    .map(\.element)
            }
            if outside.count > outsideBudget { unresolved.formUnion(group) }
        }
        return Outcome(results: results, unresolved: unresolved)
    }

    /// The live-scanner wiring: `resolve` with the matcher's RANSAC, then consistency per candidate.
    static func confirm(results: [MatchCandidate], query: CardFingerprint, fields: OcrFields, pool: [String],
                        narrowing: CandidateNarrowing, matcher: Matcher)
        -> (results: [MatchCandidate], consistency: [String: CandidateConsistency]) {
        let outcome = resolve(results: results, query: query, fields: fields, pool: pool, narrowing: narrowing) {
            (try? matcher.match(query: query, candidateIds: $0)) ?? []
        }
        let poolSet = Set(pool)
        let cons = Dictionary(outcome.results.map { r -> (String, CandidateConsistency) in
            var c = narrowing.consistency(cardId: r.cardId, fields: fields, pool: poolSet)
            c.sameNameUnresolved = outcome.unresolved.contains(r.cardId)
            return (r.cardId, c)
        }, uniquingKeysWith: { a, _ in a })
        return (outcome.results, cons)
    }
}
