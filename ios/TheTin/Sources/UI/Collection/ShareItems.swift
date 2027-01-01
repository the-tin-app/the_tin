import Foundation

/// What goes into a shared want list or trade list — ONE definition for both kinds of link.
///
/// A snapshot link (`ShareList.link`) and a living link (`LiveShareModel`) must never disagree
/// about what a list contains, so the per-card mapping lives here and both call it. The list
/// screens build snapshot links from their cached catalog reads; the root view builds the living
/// link's items with `wants(…)` / `trades(…)` below, because the list can change from any screen.
@MainActor
enum ShareItems {
    /// One wanted card. Target price and priority ride along — they're what turn a list of names
    /// into an ask. Normal priority is the default on the other side too, so it's not worth bytes.
    static func want(_ card: CardRecord, entry: WantEntry?, setName: String?) -> ShareList.Item {
        let priority = entry?.priority
        return ShareList.Item(c: card.id, n: card.name, s: setName,
                              // The link's `t` is dollars — the web page and older apps print it
                              // with "$" — so a target typed in euros is left off rather than
                              // shown as the same number of dollars.
                              t: entry?.currencyValue == .usd ? entry?.targetUsd : nil,
                              p: priority == nil || priority == .normal
                                 ? nil : priority?.label.lowercased())
    }

    /// One copy up for trade. Names ride along because whoever opens the link usually doesn't
    /// have the app. A slab goes out as its grade ("PSA 10") and no condition: its condition IS its
    /// grade, and an "NM" left on the record would sell it as a raw card.
    static func trade(_ entry: CollectionEntry, card: CardRecord?, setName: String?) -> ShareList.Item {
        ShareList.Item(c: entry.cardId, n: card?.name, s: setName, q: entry.qty,
                       d: entry.gradeValue == nil ? entry.condition : nil, g: gradeText(entry))
    }

    /// The whole wishlist, most valuable first (the same order a snapshot link truncates from).
    static func wants(_ wants: WantsModel, store: CatalogStore) -> [ShareList.Item] {
        let cards = (try? store.cards(ids: Array(wants.wanted))) ?? []
        let prices = ((try? store.prices(cardIds: cards.map(\.id))) ?? [:]).compactMapValues(\.rawUsd)
        let sets = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0) })
        let ordered = WishlistGrid.sorted(cards: cards, entries: wants.entries, prices: prices,
                                          setDates: sets.mapValues { $0.releaseDate ?? "" },
                                          by: .expensive)
        return ordered.map { want($0, entry: wants.entry($0.id), setName: sets[$0.setId]?.name) }
    }

    /// The whole trade list, in `tradeEntries` order (most valuable first).
    static func trades(_ model: CollectionModel, store: CatalogStore) -> [ShareList.Item] {
        let setNames = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0.name) })
        return model.tradeEntries.map { entry in
            // `try?` flattens the throwing optional: `card` is `CardRecord?`.
            let card = try? store.card(id: entry.cardId)
            return trade(entry, card: card, setName: card.flatMap { setNames[$0.setId] })
        }
    }

    /// The whole tin for the view-only web page: every unsold copy, divider by divider in the
    /// app's own divider order, cards by name within one.
    ///
    /// **No prices, of any kind** — not paid, not market, not a total. `ShareList` already keeps a
    /// collection total out of every link; a link to the whole tin is the one place that rule
    /// matters most, since a stranger it reaches could otherwise read what the shelf is worth.
    /// Sealed products and photos are left out too.
    static func collection(_ model: CollectionModel, store: CatalogStore) -> [ShareList.Item] {
        let sets = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0.name) })
        let live = model.entries.filter { !$0.isSold }
        let cards = Dictionary(((try? store.cards(ids: Array(Set(live.map(\.cardId))))) ?? []).map { ($0.id, $0) },
                               uniquingKeysWith: { a, _ in a })
        let order = Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, ($0.sortOrder, $0.name)) })
        func rank(_ e: CollectionEntry) -> (Int, String) {
            order[e.groupId].map { ($0.0, $0.1) } ?? (Int.max, "")
        }
        return live
            .sorted {
                let (a, b) = (rank($0), rank($1))
                if a != b { return a < b }
                let (na, nb) = (cards[$0.cardId]?.name ?? $0.cardId, cards[$1.cardId]?.name ?? $1.cardId)
                return (na, $0.id) < (nb, $1.id)
            }
            .map { e in
                let card = cards[e.cardId]
                let printing = e.variantValue.flatMap { $0 == .regular ? nil : $0.label }
                let art = card.flatMap(Self.tcgdexArtPath)
                return ShareList.Item(c: e.cardId, n: card?.name, s: card.flatMap { sets[$0.setId] },
                                      q: e.qty, d: e.conditionValue?.rawValue ?? e.condition,
                                      g: Self.gradeText(e), b: order[e.groupId]?.1,
                                      u: card?.number, v: printing, a: art,
                                      x: art == nil ? card?.tcgplayerId : nil)
            }
    }

    /// A binder's list: the cards and their pockets, never which of them you own.
    static func binder(_ binder: Place, model: CollectionModel, store: CatalogStore) -> ShareList.Payload {
        let list = BinderList(binder: binder, entries: model.entries)
        let (cards, setNames) = catalogNames(for: list.plan, store: store)
        return list.payload(cards: cards, setNames: setNames, art: tcgdexArtPath)
    }

    static func catalogNames(for plan: PocketPlan, store: CatalogStore)
        -> (cards: [String: CardRecord], setNames: [String: String]) {
        let ids = Array(Set(plan.slots.compactMap { $0?.cardId }))
        let cards = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sets = Dictionary(((try? store.sets()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return (cards, sets)
    }

    /// The grade as the slab says it: the grader and the grader's own words when there are any
    /// ("TAG Pristine 10", "BGS 9.5"), else the grader and the number ("PSA 10"). A graded row with
    /// no grader saved is PSA, as everywhere else in the app. "Other" names no grader, so it reads
    /// "Grade 9". The certification number never travels.
    static func gradeText(_ e: CollectionEntry) -> String? {
        guard let g = e.gradeValue else { return nil }
        let number = String(g.rawValue.dropFirst(3))
        var words = e.gradeLabel.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? number
        // "Black Label" alone doesn't say it's a 10, to a person or to `Slab`.
        if !words.contains(where: \.isNumber) { words = "\(number) \(words)" }
        guard let grader = e.graderValue, grader != .other else { return "Grade \(words)" }
        return "\(grader.label) \(words)"
    }

    /// `gradeText`, read back from a shared trade list: "PSA 10", "BGS 9.5", "TAG Pristine 10".
    struct Slab: Equatable {
        var grade: Grade
        var grader: GradingCompany
        /// The grader's own words, when they say more than the number does.
        var words: String?

        init?(_ text: String) {
            var tokens = text.split(separator: " ").map(String.init)
            guard let first = tokens.first else { return nil }
            let named = GradingCompany.allCases.first { $0 != .other && $0.label == first.uppercased() }
            if named != nil || first == "Grade" { tokens.removeFirst() }
            guard let number = tokens.lazy.compactMap(Double.init).first(where: { (1...10).contains($0) }),
                  let grade = Grade(numeric: Int(number)) else { return nil }
            self.grade = grade
            grader = named ?? .other
            // "10 Black Label" is a 10 whose label reads "Black Label".
            if tokens.count > 1, tokens[0] == String(grade.numeric) { tokens.removeFirst() }
            let rest = tokens.joined(separator: " ")
            words = rest == String(grade.numeric) ? nil : rest
        }
    }

    /// The TCGdex asset path behind a card's art ("en/swsh/swsh7/215"), or nil when its art isn't
    /// on TCGdex. Only the path travels: the shared page puts it back on the one host it trusts,
    /// and `site/assets/list-render.js` ignores a path that isn't shaped like this.
    static func tcgdexArtPath(_ card: CardRecord) -> String? {
        let prefix = "https://assets.tcgdex.net/"
        guard let base = card.imageBase, base.hasPrefix(prefix) else { return nil }
        let path = String(base.dropFirst(prefix.count))
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._!%-".contains($0)) })
        else { return nil }
        return path
    }
}
