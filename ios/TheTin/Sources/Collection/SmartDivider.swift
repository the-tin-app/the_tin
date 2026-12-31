import Foundation

/// A divider with a saved rule instead of members (COPIES.md §5): "everything over $50",
/// "my TAG slabs", "Binder 2". Evaluated live — it never moves a card, and a card can be in a
/// smart divider and a real one at once.
struct DividerRule: Equatable, Codable {
    /// Only cards worth at least this much (USD, the copy's own value).
    var minValueUsd: Double? = nil
    var setId: String? = nil
    var rarity: String? = nil
    /// Pokémon type ("Psychic"), as `TinFilter` reads it.
    var type: String? = nil
    var gradedOnly: Bool? = nil
    var grader: String? = nil
    var placeId: String? = nil
    var forTradeOnly: Bool? = nil
    var awayForGradingOnly: Bool? = nil

    var isEmpty: Bool { self == DividerRule() }

    func matches(_ e: CollectionEntry, card: CardRecord?, value: Double?) -> Bool {
        if let minValueUsd, (value ?? 0) / Double(max(e.qty, 1)) < minValueUsd { return false }
        if let setId, card?.setId != setId { return false }
        if let rarity, card?.rarity != rarity { return false }
        if let type, !(card?.types ?? []).contains(type) { return false }
        if gradedOnly == true, e.grade == nil { return false }
        if let grader, e.graderValue?.rawValue != grader { return false }
        if let placeId, e.place?.placeId != placeId { return false }
        if forTradeOnly == true, !e.isForTrade { return false }
        if awayForGradingOnly == true, !e.isAwayForGrading { return false }
        return true
    }

    /// "Over $50 · TAG · Binder 2" for the divider's subtitle.
    func summary(placeName: (String) -> String?) -> String {
        // The rule's threshold is a dollar amount (it is held against `entryValue`, which is
        // dollars), so it is named in dollars whatever the display currency.
        [minValueUsd.map { "Over \(MoneyFormat.plain($0, .usd, fraction: 0))" },
         rarity, type, gradedOnly == true ? "Graded" : nil,
         grader.flatMap(GradingCompany.init(rawValue:))?.label,
         placeId.flatMap(placeName), forTradeOnly == true ? "For trade" : nil,
         awayForGradingOnly == true ? "Away for grading" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension CardGroup {
    var isSmart: Bool { rule != nil }
}

enum SmartDividers {
    /// Members of every smart divider, by divider id. A rule with no conditions matches nothing,
    /// rather than the whole tin. `CardGroup.ruleTag` is a condition too.
    static func members(groups: [CardGroup], entries: [CollectionEntry], cards: [String: CardRecord],
                        value: (CollectionEntry) -> Double?) -> [String: [CollectionEntry]] {
        var out: [String: [CollectionEntry]] = [:]
        for g in groups {
            guard let rule = g.rule, !rule.isEmpty || g.ruleTag != nil else { continue }
            out[g.id] = entries.filter { e in
                if let tag = g.ruleTag, !e.hasTag(tag) { return false }
                return rule.matches(e, card: cards[e.cardId], value: value(e))
            }
        }
        return out
    }
}
