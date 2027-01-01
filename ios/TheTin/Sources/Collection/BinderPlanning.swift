import Foundation

// Digital binders (#196): a binder that says which card belongs in every pocket, so a page shows
// what you have and what is still missing. Design: COPIES.md, "Digital binders".
//
// A binder was already a `Place` with a page shape (1.0.8). This adds to it rather than inventing
// a second kind of binder: a plan, a cover, and whether it exists only on the phone. Everything
// here is an optional top-level field on `Place`, which is what lets 1.0.8 load the same file and
// hand the fields back untouched through sync (`SyncCodec.carryingUnknownFields`).
//
// Every type decodes leniently. A place sits in `collection.json` beside the cards, and that file
// decodes whole or not at all: one odd value in a binder must never empty a tin.

/// What belongs in a pocket. `variant` is a `CardVariant` rawValue; nil = any printing.
struct PlannedCard: Codable, Equatable, Hashable {
    var cardId: String
    var variant: String? = nil
}

/// The plan for a whole binder: one element per pocket, front to back, nil = nothing planned.
///
/// One flat list, not a list of pages, so changing the page size re-flows the cards onto the new
/// pages and never drops one.
struct PocketPlan: Codable, Equatable {
    private(set) var slots: [PlannedCard?]

    /// More pockets than any real binder has. Bounds a plan read from a file or someone's link.
    static let maxPockets = 5_000

    init(_ slots: [PlannedCard?] = []) {
        self.slots = Array(slots.prefix(Self.maxPockets))
        trim()
    }

    init(from decoder: any Decoder) throws {
        struct Lossy: Decodable {
            var card: PlannedCard?
            init(from decoder: any Decoder) throws { card = try? PlannedCard(from: decoder) }
        }
        let read = try? decoder.singleValueContainer().decode([Lossy?].self)
        self.init((read ?? []).map { $0?.card })
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(slots)
    }

    /// Trailing empty pockets are never stored, so "cleared" and "never planned" are one value.
    private mutating func trim() {
        while let last = slots.last, last == nil { slots.removeLast() }
    }

    var isEmpty: Bool { slots.isEmpty }
    var cardCount: Int { slots.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }

    subscript(_ pocket: Int) -> PlannedCard? {
        slots.indices.contains(pocket) ? slots[pocket] : nil
    }

    /// Put a card in one pocket, moving nothing. nil clears it.
    mutating func place(_ card: PlannedCard?, at pocket: Int) {
        guard pocket >= 0, pocket < Self.maxPockets else { return }
        if pocket >= slots.count { slots += Array(repeating: nil, count: pocket - slots.count + 1) }
        slots[pocket] = card
        trim()
    }

    /// The planned cards an insert here pushes along: this pocket up to the next empty one.
    /// Stopping at a gap is what happens on a table too. Nobody re-sleeves the pages behind it.
    func pushed(at pocket: Int) -> Range<Int> {
        guard slots.indices.contains(pocket) else { return pocket..<pocket }
        return pocket..<(slots[pocket...].firstIndex { $0 == nil } ?? slots.count)
    }

    mutating func insert(_ card: PlannedCard, at pocket: Int) {
        let run = pushed(at: pocket)
        guard !run.isEmpty else { return place(card, at: pocket) }
        guard run.upperBound < Self.maxPockets else { return }
        if run.upperBound < slots.count { slots.remove(at: run.upperBound) }
        slots.insert(card, at: pocket)
    }

    /// Take a pocket out and move everything behind it up by one.
    mutating func closeGap(at pocket: Int) {
        guard slots.indices.contains(pocket) else { return }
        slots.remove(at: pocket)
        trim()
    }

    /// Add cards behind what's there, optionally from the top of a fresh page.
    mutating func append(_ cards: [PlannedCard?], onNewPageOf perPage: Int? = nil) {
        if let perPage, perPage > 0, slots.count % perPage != 0 {
            slots += Array(repeating: nil, count: perPage - slots.count % perPage)
        }
        slots = Array((slots + cards).prefix(Self.maxPockets))
        trim()
    }
}

/// What a binder looks like on the shelf. A photo wins over a card, a card over the plain color.
struct BinderCover: Codable, Equatable {
    /// Index into `TinColors.names`; nil = nobody picked one, and it gets one no other binder has.
    var color: Int? = nil
    /// Art from any card in the catalog.
    var cardId: String? = nil
    /// The owner's own picture: a filename in `PhotoStore`, under the binder's id. Like every
    /// photo it is on this device and in the owner's iCloud, never in sync or a shared link.
    var photo: String? = nil

    init(color: Int? = nil, cardId: String? = nil, photo: String? = nil) {
        self.color = color; self.cardId = cardId; self.photo = photo
    }

    init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        color = (try? c?.decodeIfPresent(Int.self, forKey: .color)) ?? nil
        cardId = (try? c?.decodeIfPresent(String.self, forKey: .cardId)) ?? nil
        photo = (try? c?.decodeIfPresent(String.self, forKey: .photo)) ?? nil
    }

    var isEmpty: Bool { self == BinderCover() }
}

extension Place {
    var perPage: Int { (shape ?? .default).pocketsPerPage }

    /// A binder that exists only in the app. Nothing is ever recorded as kept in it, so it isn't
    /// offered where a card's real place is chosen.
    var isDigitalOnly: Bool { digital == true }

    /// A display case: one page, the shape of the case (DisplayCase.swift).
    var isCase: Bool { kind == .display }
    /// What one card's place in it is called. A case has no pockets.
    var spotWord: String { isCase ? "spot" : "pocket" }

    /// A pocket's title: "Page 3, pocket 4", or in a case "Column 1, row 2".
    func title(ofPocket index: Int) -> String {
        guard isCase else { return BinderPages.position(index, perPage: perPage) }
        let words = spot(index)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Where a pocket is, said the way you'd look for it: "page 3, column 1, row 2".
    func spot(_ index: Int) -> String {
        let cols = (shape ?? .default).cols, onPage = index % perPage
        let cell = "column \(onPage % cols + 1), row \(onPage / cols + 1)"
        return isCase ? cell : "page \(index / perPage + 1), \(cell)"
    }
}

extension Sequence where Element == Place {
    /// Places a card can physically be: everything but the binders that are only in the app.
    var physical: [Place] { filter { !$0.isDigitalOnly } }
    var binders: [Place] { filter { $0.kind == .binder } }
    var displayCases: [Place] { filter(\.isCase) }
}

/// One pocket as a page shows it.
struct BinderPocket: Equatable, Identifiable {
    /// Counted from the binder's first pocket.
    var index: Int
    /// What belongs here, if anything was planned.
    var planned: PlannedCard?
    /// The copy recorded in this pocket, else a copy you own that fits the plan.
    var copy: CollectionEntry?
    /// `copy` is recorded as physically in this pocket.
    var isFiled = false

    var id: Int { index }
    var cardId: String? { isFiled ? copy?.cardId : planned?.cardId }
    var isMissing: Bool { planned != nil && copy == nil }
    var isEmpty: Bool { planned == nil && copy == nil }
    /// The card in the pocket isn't the one the plan asks for.
    var holdsAnotherCard: Bool {
        guard isFiled, let copy, let planned else { return false }
        return !BinderPages.fits(copy, planned)
    }
}

/// Reads a binder: its pages, what each pocket shows, and how far along it is.
///
/// Nothing about "owned" is stored. A pocket asks the tin every time, so selling a card, folding
/// two rows into a ×2, an import or a restore can't leave a pocket claiming a card you don't have.
/// Each binder asks separately: one Charizard fills a pocket in every binder that plans it, and
/// one pocket at a time within a binder, since two pockets of one page do want two cards.
enum BinderPages {
    static func fits(_ copy: CollectionEntry, _ planned: PlannedCard) -> Bool {
        guard copy.cardId == planned.cardId else { return false }
        guard let raw = planned.variant else { return true }
        // Both sides through `CardVariant`, so "Reverse Holofoil" and "reverseHolo" are one
        // printing. A copy with no printing recorded counts as the regular one.
        return (copy.variantValue ?? .regular) == CardVariant(rawValue: raw)
    }

    static func pageCount(_ binder: Place, entries: [CollectionEntry]) -> Int {
        if binder.isCase { return 1 }
        let per = binder.perPage
        let planned = ((binder.plan?.slots.count ?? 0) + per - 1) / per
        let filed = entries.filter { !$0.isSold && $0.place?.placeId == binder.id && $0.place?.pocket != nil }
            .compactMap { $0.place?.page }.max().map { $0 + 1 } ?? 0
        return min(max(1, planned, filed, binder.pages ?? 0), PocketPlan.maxPockets / per)
    }

    /// Every pocket of every page, front to back.
    static func pockets(_ binder: Place, entries: [CollectionEntry]) -> [BinderPocket] {
        let per = binder.perPage
        let plan = binder.plan ?? PocketPlan()
        var out = (0..<pageCount(binder, entries: entries) * per).map { BinderPocket(index: $0, planned: plan[$0]) }

        // Copies left to spend, by card. A copy already in the right pocket of this binder is spent
        // there first; one filed in some other pocket still counts for the plan.
        var budget: [String: [(copy: CollectionEntry, left: Int)]] = [:]
        let wanted = Set(plan.slots.compactMap { $0?.cardId })
        for e in entries where !e.isSold && e.qty > 0 && (wanted.contains(e.cardId) || e.place?.placeId == binder.id) {
            var left = e.qty
            if e.place?.placeId == binder.id, let page = e.place?.page, let pocket = e.place?.pocket,
               pocket < per, page < out.count, out.indices.contains(page * per + pocket) {
                let i = page * per + pocket
                if out[i].copy == nil {
                    out[i].copy = e
                    out[i].isFiled = true
                    if let planned = out[i].planned, fits(e, planned) { left -= 1 }
                }
            }
            if left > 0 { budget[e.cardId, default: []].append((e, left)) }
        }

        // Pockets naming a printing choose first. Otherwise "any printing" could take the only
        // reverse holo while the reverse-holo pocket beside it reads as missing.
        for naming in [true, false] {
            for i in out.indices where out[i].copy == nil {
                guard let planned = out[i].planned, (planned.variant != nil) == naming,
                      let j = budget[planned.cardId]?.firstIndex(where: { $0.left > 0 && fits($0.copy, planned) })
                else { continue }
                out[i].copy = budget[planned.cardId]![j].copy
                budget[planned.cardId]![j].left -= 1
            }
        }
        return out
    }

    /// "72 of 102": planned pockets you have a card for. nil when nothing is planned.
    static func progress(_ pockets: [BinderPocket]) -> (have: Int, planned: Int)? {
        let planned = pockets.filter { $0.planned != nil }
        guard !planned.isEmpty else { return nil }
        return (planned.filter { $0.copy != nil && !$0.holdsAnotherCard }.count, planned.count)
    }

    /// Cards kept in this binder with no pocket the current page size has: never recorded, or
    /// recorded before the pages were made smaller. In a display case, every card put there before
    /// 1.0.9 gave cases a grid.
    static func loose(_ binder: Place, entries: [CollectionEntry]) -> [CollectionEntry] {
        entries.filter { e in
            guard !e.isSold, e.place?.placeId == binder.id else { return false }
            guard let pocket = e.place?.pocket, let page = e.place?.page else { return true }
            return pocket >= binder.perPage || (binder.isCase && page > 0)
        }
    }

    /// The binder's cards as a list to copy or share: the plan, and for a pocket with no plan the
    /// card that's in it. Says nothing about which of them you own.
    static func list(_ binder: Place, entries: [CollectionEntry]) -> PocketPlan {
        PocketPlan(pockets(binder, entries: entries).map { pocket in
            pocket.planned ?? pocket.copy.map { PlannedCard(cardId: $0.cardId, variant: $0.variantValue?.rawValue) }
        })
    }

    /// "Page 3, pocket 4", counted from 1 the way a person would.
    static func position(_ index: Int, perPage: Int) -> String {
        "Page \(index / perPage + 1), pocket \(index % perPage + 1)"
    }

    /// "6 cards move along, pages 3–4": what an insert costs you in real sleeves. nil when nothing moves.
    static func moveSummary(_ plan: PocketPlan, at pocket: Int, perPage: Int) -> String? {
        let run = plan.pushed(at: pocket)
        guard !run.isEmpty else { return nil }
        let first = pocket / perPage + 1, last = run.upperBound / perPage + 1
        return "\(run.count) \(run.count == 1 ? "card moves" : "cards move") along, "
            + (first == last ? "page \(first)" : "pages \(first)–\(last)")
    }
}

/// Filling a new binder in one go.
enum BinderStarter {
    /// A run of cards in the order given, one pocket each, with a reverse-holo pocket after every
    /// card in `reverseHolo`. That is how a master set is usually sleeved.
    static func cards(_ cards: [CardRecord], reverseHolo: Set<String> = []) -> [PlannedCard?] {
        cards.flatMap { card -> [PlannedCard?] in
            reverseHolo.contains(card.id)
                ? [PlannedCard(cardId: card.id), PlannedCard(cardId: card.id, variant: CardVariant.reverseHolo.rawValue)]
                : [PlannedCard(cardId: card.id)]
        }
    }

    /// Cards the catalog prices as a reverse holo. A pocket for every card would double a set
    /// with pockets nothing can ever fill.
    static func reverseHoloEligible(_ priced: [String: [VariantPrice]]) -> Set<String> {
        Set(priced.filter { _, rows in rows.contains { CardVariant.reverseHolo.matches(printing: $0.printing) } }.keys)
    }

    /// The cards behind a divider, once per card and printing, in the order given.
    static func copies(_ entries: [CollectionEntry]) -> [PlannedCard?] {
        var seen = Set<PlannedCard>()
        return entries.map { PlannedCard(cardId: $0.cardId, variant: $0.variantValue?.rawValue) }
            .filter { seen.insert($0).inserted }
    }
}
