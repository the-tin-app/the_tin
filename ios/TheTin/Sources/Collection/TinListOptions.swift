import Foundation

/// How a divider's (or Everything's) cards are ordered and narrowed — #193: "I cannot find a way
/// to sort my Pokémon by type and that's essential to me." Pure over a card lookup so it's
/// testable without a catalog or a view; `GroupDetailView` supplies the lookups.

/// Entry orderings offered by the View options menu.
enum TinSort: String, CaseIterable, Identifiable {
    case newest = "Newest first", value = "Highest value", name = "A to Z"
    /// Collector order: set by release date, then the printed number within it.
    case setOldest = "Set order, oldest first", setNewest = "Set order, newest first"
    case rarity = "Rarest first", hp = "Highest HP"
    /// National Pokédex number, then set order: every Pikachu together, oldest print first.
    case dex = "Pokédex number"
    /// The two a player lays cards out by (#195). Trainers and Energy have neither and go last.
    case type = "Type, then stage", stage = "Stage, then type"
    var id: String { rawValue }
}

/// One value per facet; nil = any. Single-choice on purpose: "Psychic, Stage 1" is the question
/// people sort a binder by, and a menu of checkboxes per facet is a lot of menu for that.
struct TinFilter: Equatable {
    var type: String?
    var stage: String?
    var weakness: String?
    var rarity: String?
    /// One of the owner's own tags. A fact about the copy, not the card: see `admits`.
    var tag: String?

    private var narrowsCards: Bool { type != nil || stage != nil || weakness != nil || rarity != nil }
    var isActive: Bool { narrowsCards || tag != nil }
    /// "Psychic · Stage 1" — what the summary line under the plaque says is narrowing the list.
    var summary: String {
        [type, stage, weakness.map { "Weak to \($0)" }, rarity, tag.map { "Tagged \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Whether one copy gets through: its own tags, then what is printed on its card.
    func admits(_ entry: CollectionEntry, card: CardRecord?) -> Bool {
        if let tag, !entry.hasTag(tag) { return false }
        return matches(card)
    }

    /// The printed facets only.
    func matches(_ card: CardRecord?) -> Bool {
        guard narrowsCards else { return true }
        guard let card else { return false }
        if let type, !card.types.contains(type) { return false }
        if let stage, Self.stage(of: card) != stage { return false }
        if let weakness, !(card.detail?.weaknesses ?? []).contains(where: { $0.type == weakness }) { return false }
        if let rarity, card.rarity != rarity { return false }
        return true
    }

    /// "Basic", "Stage 1", "VMAX"… for a Pokémon; "Trainer" / "Energy" for the rest, so one facet
    /// also answers "just my Trainers". nil on catalogs older than the `detail` column.
    static func stage(of card: CardRecord) -> String? {
        switch card.detail?.category {
        case "Trainer": return "Trainer"
        case "Energy": return "Energy"
        default: return card.detail?.stage
        }
    }

    /// The values each facet can take IN THIS LIST — a menu offering "Dragon" in a divider with no
    /// Dragon cards would be a filter to an empty screen.
    struct Options: Equatable {
        var types: [String] = []
        var stages: [String] = []
        var weaknesses: [String] = []
        var rarities: [String] = []
        var tags: [String] = []
    }

    static func options(for cards: [CardRecord], entries: [CollectionEntry] = []) -> Options {
        var types = Set<String>(), stages = Set<String>(), weaknesses = Set<String>(), rarities = Set<String>()
        for card in cards {
            types.formUnion(card.types)
            if let s = stage(of: card) { stages.insert(s) }
            weaknesses.formUnion((card.detail?.weaknesses ?? []).map(\.type))
            if let r = card.rarity, !r.isEmpty { rarities.insert(r) }
        }
        return Options(types: types.sorted(),
                       stages: stages.sorted { stageOrder($0) < stageOrder($1) },
                       weaknesses: weaknesses.sorted(),
                       rarities: rarities.sorted { (TinSorting.rarityRank($0), $0) < (TinSorting.rarityRank($1), $1) },
                       tags: CardTags.used(in: entries))
    }

    /// Evolution order, then the mechanics, then the non-Pokémon — not alphabetical, which would
    /// put "Stage 2" after "BREAK" and "Basic" in the middle.
    static func stageOrder(_ s: String) -> (Int, String) {
        switch s {
        case "Basic": return (0, s)
        case "Stage 1": return (1, s)
        case "Stage 2": return (2, s)
        case "Trainer": return (8, s)
        case "Energy": return (9, s)
        default: return (5, s)
        }
    }
}

enum TinSorting {
    /// - Parameters:
    ///   - card: the catalog record for an entry's card (cached by the caller).
    ///   - setDate: a set's release date, "yyyy-MM-dd" (sorts lexicographically).
    ///   - value: the entry's current value, the same figure its row shows.
    static func sorted(_ entries: [CollectionEntry], by sort: TinSort,
                       card: (String) -> CardRecord?, setDate: (String) -> String?,
                       value: (CollectionEntry) -> Double?,
                       dex: (String) -> Int? = { _ in nil }) -> [CollectionEntry] {
        func name(_ e: CollectionEntry) -> String { card(e.cardId)?.name ?? e.cardId }
        func byName(_ a: CollectionEntry, _ b: CollectionEntry) -> Bool {
            let order = name(a).localizedStandardCompare(name(b))
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        /// Set release date, then printed number ("2" < "10" < "TG20"); undated sets last.
        func collectorOrder(_ a: CollectionEntry, _ b: CollectionEntry, newestFirst: Bool) -> Bool {
            let (ca, cb) = (card(a.cardId), card(b.cardId))
            let (da, db) = (ca.flatMap { setDate($0.setId) }, cb.flatMap { setDate($0.setId) })
            if da != db {
                guard let da else { return false }
                guard let db else { return true }
                return newestFirst ? da > db : da < db
            }
            if ca?.setId != cb?.setId { return (ca?.setId ?? "") < (cb?.setId ?? "") }
            let order = (ca?.number ?? "").localizedStandardCompare(cb?.number ?? "")
            return order == .orderedSame ? byName(a, b) : order == .orderedAscending
        }

        switch sort {
        case .newest:
            return entries.sorted { $0.addedAt == $1.addedAt ? $0.id < $1.id : $0.addedAt > $1.addedAt }
        case .value:
            // Precomputed: the comparator runs n log n times and a value walks a price ladder.
            let values = Dictionary(entries.map { ($0.id, value($0) ?? -1) }, uniquingKeysWith: { a, _ in a })
            return entries.sorted { (values[$0.id] ?? -1, $1.id) > (values[$1.id] ?? -1, $0.id) }
        case .name:
            return entries.sorted(by: byName)
        case .setOldest:
            return entries.sorted { collectorOrder($0, $1, newestFirst: false) }
        case .setNewest:
            return entries.sorted { collectorOrder($0, $1, newestFirst: true) }
        case .rarity:
            return entries.sorted {
                let (ra, rb) = (rarityRank(card($0.cardId)?.rarity), rarityRank(card($1.cardId)?.rarity))
                return ra == rb ? byName($0, $1) : ra > rb
            }
        case .dex:
            // A card naming several Pokémon (Tag Teams) files under its lowest number. Trainers
            // and Energy have none and go last, in set order — the back of a Dex binder.
            let numbers = Dictionary(entries.map { ($0.id, dex($0.cardId)) }, uniquingKeysWith: { a, _ in a })
            return entries.sorted {
                switch (numbers[$0.id] ?? nil, numbers[$1.id] ?? nil) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return collectorOrder($0, $1, newestFirst: false)
                }
            }
        case .hp:
            // Trainers and Energy have no HP; they sink rather than reading as "0 HP".
            return entries.sorted {
                let (ha, hb) = (card($0.cardId)?.hp ?? -1, card($1.cardId)?.hp ?? -1)
                return ha == hb ? byName($0, $1) : ha > hb
            }
        case .type, .stage:
            let keys = Dictionary(entries.map { ($0.id, playerOrder(card($0.cardId), stageFirst: sort == .stage)) },
                                  uniquingKeysWith: { a, _ in a })
            return entries.sorted {
                let (a, b) = (keys[$0.id] ?? [], keys[$1.id] ?? [])
                return a == b ? byName($0, $1) : a.lexicographicallyPrecedes(b)
            }
        }
    }

    /// Pokémon, then Trainers (Supporters, Items, Tools and Stadiums each together), then Energy.
    /// Pokémon by type and evolution stage, in the order asked for.
    private static func playerOrder(_ card: CardRecord?, stageFirst: Bool) -> [String] {
        guard let card else { return ["9"] }
        switch Deck.kind(card) {
        case .pokemon:
            let stage = CardFacts.humanStage(TinFilter.stage(of: card) ?? "")
            let (rank, name) = TinFilter.stageOrder(stage)
            // A card with no type in the catalog goes after the typed ones.
            let type = card.types.first ?? "~"
            return ["0"] + (stageFirst ? ["\(rank)\(name)", type] : [type, "\(rank)\(name)"])
        case .trainer: return ["1", card.detail?.trainerType ?? "~"]
        case .energy: return ["2", Deck.basicEnergyType(card.name) == nil ? "1" : "0"]
        }
    }

    /// Commonest 1 → rarest 10. The catalog's rarity strings span 28 years of naming ("Rare Holo",
    /// "Double rare", "Special illustration rare"), so this ranks by keyword, most specific first,
    /// and anything unrecognised that still says "rare" sits with plain Rare.
    /// ponytail: a keyword ladder, not a table of every string — add a rung when a new era names
    /// something this misplaces.
    static func rarityRank(_ rarity: String?) -> Int {
        let r = rarity?.lowercased() ?? ""
        let ladder: [(String, Int)] = [
            ("special illustration", 9), ("hyper", 10), ("secret", 10), ("rainbow", 10),
            ("shiny ultra", 8), ("ultra", 8), ("illustration", 7), ("full art", 7),
            ("shiny", 6), ("double", 6), ("ace spec", 6), ("radiant", 6), ("amazing", 6),
            ("prime", 6), ("legend", 6), ("break", 6), ("vmax", 6), ("vstar", 6),
            ("holo ex", 6), ("holo gx", 6), ("holo v", 6), ("holo", 5),
            ("promo", 3), ("uncommon", 2), ("common", 1), ("rare", 4),
        ]
        return ladder.first { r.contains($0.0) }?.1 ?? 0
    }
}
