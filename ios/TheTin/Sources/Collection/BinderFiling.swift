import Foundation

/// Putting cards you already own into binder pockets, in bulk — the two answers to Tomas's
/// "how do I turn an existing divider into a binder that I can organize and map?" (2026-12-23;
/// "Build both", 2026-12-24):
///
/// - `BinderFill`: "Put these cards in a binder…" on a divider — every card behind it, in an
///   order, into the next empty pockets.
/// - `BinderCheck.fileOwned`: the binder check files the copy you already have into the pocket
///   the photo shows it in, instead of adding a second one.
///
/// Pure: both return the rows to write and the rows as they were, so the model makes one write
/// and one undo. Two rules hold everywhere:
/// 1. **One card per pocket.** A pocket that already holds a card is never filled again.
/// 2. **A pocket holds one copy, so a stack splits.** Taking one copy out of a ×3 leaves a ×2;
///    the per-row totals (price paid, grading fee) are shared out so the tin's totals don't move.
struct FilingResult: Equatable {
    /// Rows to write: existing rows changed (filed, or a stack made smaller) and new single copies.
    var changed: [CollectionEntry] = []
    /// The ids in `changed` that are new rows — split off a stack. Undo deletes these.
    var minted: [String] = []
    /// The changed rows as they were before, for undo.
    var originals: [CollectionEntry] = []
    /// Rows that joined an identical copy and are gone (deck boxes). Undo brings them back.
    var deleted: [String] = []

    var isEmpty: Bool { changed.isEmpty && deleted.isEmpty }

    /// `entries` as they'll be once this is written, so the next card filed in the same go sees
    /// what the last one took.
    func applied(to entries: [CollectionEntry]) -> [CollectionEntry] {
        var out = entries.filter { !deleted.contains($0.id) }
        for row in changed {
            if let i = out.firstIndex(where: { $0.id == row.id }) { out[i] = row } else { out.append(row) }
        }
        return out
    }

    /// Record a row as gone. One this change itself created simply never happened.
    mutating func remove(_ id: String, was before: CollectionEntry?) {
        changed.removeAll { $0.id == id }
        if let i = minted.firstIndex(of: id) { minted.remove(at: i); return }
        deleted.append(id)
        if let before, !originals.contains(where: { $0.id == id }) { originals.append(before) }
    }

    /// Record `row` as written, remembering what it was the first time it's touched.
    mutating func write(_ row: CollectionEntry, was before: CollectionEntry?) {
        if let i = changed.firstIndex(where: { $0.id == row.id }) { changed[i] = row; return }
        changed.append(row)
        if let before { originals.append(before) } else { minted.append(row.id) }
    }
}

enum CopySplit {
    /// One copy out of a row. A single comes back whole as `one`; a stack comes back as the stack
    /// less one (`rest`, same id, keeps its photos) and a new single (`one`, `newId`) carrying its
    /// share of the price and fee. Per-row totals: `pricePaid` is the whole row's cost.
    static func takeOne(from e: CollectionEntry, newId: String) -> (rest: CollectionEntry?, one: CollectionEntry) {
        guard e.qty > 1 else { return (nil, e) }
        let n = Double(e.qty)
        var rest = e
        rest.qty -= 1
        rest.pricePaid = e.pricePaid.map { round2($0 * Double(rest.qty) / n) }
        rest.gradingFeeUsd = e.gradingFeeUsd.map { round2($0 * Double(rest.qty) / n) }
        var one = e
        one.id = newId
        one.qty = 1
        // Whatever rounding leaves goes on the single, so the two still add up to the original.
        one.pricePaid = e.pricePaid.map { round2($0 - (rest.pricePaid ?? 0)) }
        one.gradingFeeUsd = e.gradingFeeUsd.map { round2($0 - (rest.gradingFeeUsd ?? 0)) }
        one.photos = nil          // the photos are of whichever copy was photographed
        one.centering = nil
        // So are the ID, the cert and the history: two rows answering to one label is no ID at all.
        one.copyId = nil
        one.copyLink = nil
        one.certNumber = nil
        one.events = nil
        return (rest, one)
    }

    private static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}

/// Where a binder's pockets stand.
struct BinderPockets {
    let shape: BinderShape
    /// "page.pocket" keys already holding a card.
    private(set) var taken: Set<String>
    /// Pockets planned for a card, kept for it. nil = the plan isn't looked at.
    var plan: PocketPlan?

    init(place: Place, entries: [CollectionEntry]) {
        shape = place.shape ?? .default
        taken = Set(entries.compactMap { e -> String? in
            guard !e.isSold, e.place?.placeId == place.id, let p = e.place?.page, let k = e.place?.pocket else { return nil }
            return "\(p).\(k)"
        })
    }

    var perPage: Int { shape.rows * shape.cols }
    func isFree(page: Int, pocket: Int) -> Bool { !taken.contains("\(page).\(pocket)") }

    /// The first free pocket at or after this one, and take it.
    mutating func next(from page: inout Int, pocket: inout Int) -> (page: Int, pocket: Int) {
        while !isFree(page: page, pocket: pocket) || plan?[page * perPage + pocket] != nil {
            pocket += 1
            if pocket >= perPage { pocket = 0; page += 1 }
        }
        taken.insert("\(page).\(pocket)")
        return (page, pocket)
    }

    mutating func take(page: Int, pocket: Int) { taken.insert("\(page).\(pocket)") }

    /// The free pocket planned for this copy, one naming its printing first, and take it.
    mutating func planned(for copy: CollectionEntry) -> (page: Int, pocket: Int)? {
        guard let slots = plan?.slots else { return nil }
        let fits = slots.indices.filter { i in
            slots[i].map { BinderPages.fits(copy, $0) } ?? false && isFree(page: i / perPage, pocket: i % perPage)
        }
        guard let i = fits.first(where: { slots[$0]?.variant != nil }) ?? fits.first else { return nil }
        take(page: i / perPage, pocket: i % perPage)
        return (i / perPage, i % perPage)
    }
}

// MARK: - "Put these cards in a binder…"

enum BinderFill {
    struct Options: Equatable {
        /// The order the cards go in, pocket by pocket, page by page.
        var order: TinSort = .setOldest
        /// 0-based page to start on; earlier pages are left as they are.
        var startPage = 0
        /// Cards already in a pocket of ANOTHER binder, or kept in another place, move too.
        /// Off by default: a card you've already put somewhere stays there.
        var moveFiledElsewhere = false
        /// ×2/×3 rows: one pocket per copy (the row splits). Off: the stack goes in the binder
        /// without a pocket, listed under "pocket not recorded".
        var splitStacks = true
        /// A pocket planned for a card goes to that card and no other. Off when a whole divider is
        /// laid out in its own order; on for cards ticked one by one (`BulkPlace`).
        var followsPlan = false
    }

    struct Plan: Equatable {
        struct Placement: Equatable { var entry: CollectionEntry; var page: Int; var pocket: Int }
        var result = FilingResult()
        /// What goes where, in fill order — the preview.
        var placements: [Placement] = []
        /// Already in a pocket of this binder: left exactly where they are.
        var alreadyHere: [CollectionEntry] = []
        /// In a pocket or place elsewhere, left there (`moveFiledElsewhere` off).
        var keptElsewhere: [CollectionEntry] = []
        /// Put in the binder without a pocket: stacks with `splitStacks` off, and every row of a
        /// `BulkPlace` that gives no pockets.
        var stacksUnpocketed: [CollectionEntry] = []
        var splitCount = 0

        var cardCount: Int { placements.count + stacksUnpocketed.reduce(0) { $0 + $1.qty } }
        var lastPage: Int? { placements.map(\.page).max() }
    }

    /// - Parameters:
    ///   - cards: the divider's cards, ALREADY in the chosen order.
    ///   - all: every row in the tin (to see which pockets are taken).
    static func plan(_ cards: [CollectionEntry], into binder: Place, all: [CollectionEntry],
                     options: Options, now: Date = Date(),
                     newId: () -> String = { UUID().uuidString }) -> Plan {
        var plan = Plan()
        var pockets = BinderPockets(place: binder, entries: all)
        if options.followsPlan { pockets.plan = binder.plan }
        var page = max(0, options.startPage), pocket = 0
        let here = PlaceRef(placeId: binder.id)

        for e in cards where !e.isSold {
            if e.place?.placeId == binder.id, e.place?.pocket != nil { plan.alreadyHere.append(e); continue }
            let elsewhere = e.place.map { $0.placeId != binder.id } ?? false
            if elsewhere && !options.moveFiledElsewhere { plan.keptElsewhere.append(e); continue }

            if e.qty > 1 && !options.splitStacks {
                var moved = e; moved.place = here
                plan.result.write(moved, was: e)
                plan.stacksUnpocketed.append(moved)
                continue
            }
            // One pocket per copy; a stack is split down to singles, the last keeping its id.
            var remaining = e
            while true {
                let spot = pockets.planned(for: remaining) ?? pockets.next(from: &page, pocket: &pocket)
                let (rest, one) = CopySplit.takeOne(from: remaining, newId: newId())
                var filed = one
                filed.place = PlaceRef(placeId: binder.id, page: spot.page, pocket: spot.pocket)
                filed = CopyHistory.recordingChanges(from: one.id == e.id ? e : nil, to: filed, at: now)
                plan.result.write(filed, was: one.id == e.id ? e : nil)
                plan.placements.append(.init(entry: filed, page: spot.page, pocket: spot.pocket))
                guard let rest else { break }
                plan.splitCount += 1
                plan.result.write(rest, was: e)
                remaining = rest
            }
        }
        return plan
    }
}

// MARK: - "Set place" on many cards

enum BulkPlace {
    /// Say where these cards are, all at once: what the edit form's "Where it is" does to one.
    ///
    /// Like that form, a place is a place: no pocket unless asked for. With `pockets`, a binder gives
    /// each copy the next empty one, as "Put these cards in a binder" does, and a stack splits. A
    /// display case never does, since its cards are laid out on the case itself.
    ///
    /// Which divider or deck box a card is behind doesn't change, and neither does how many cards
    /// there are, so a deck box can't go over its 60 here.
    ///
    /// - Parameters:
    ///   - cards: the ticked cards in the order they're listed, which is the order pockets fill.
    ///   - place: nil clears it.
    static func plan(_ cards: [CollectionEntry], to place: Place?, pockets: Bool, all: [CollectionEntry],
                     now: Date = Date(), newId: () -> String = { UUID().uuidString }) -> BinderFill.Plan {
        if let place, pockets, place.kind == .binder {
            return BinderFill.plan(cards, into: place, all: all,
                                   options: .init(moveFiledElsewhere: true, followsPlan: true), now: now, newId: newId)
        }
        var plan = BinderFill.Plan()
        for e in cards where !e.isSold {
            // Already there, in a pocket or not: left as it is.
            guard e.place?.placeId != place?.id else { plan.alreadyHere.append(e); continue }
            var moved = e
            moved.place = place.map { PlaceRef(placeId: $0.id) }
            moved = CopyHistory.recordingChanges(from: e, to: moved, at: now)
            plan.stacksUnpocketed.append(moved)
            // Two stacks that were only apart because they were kept apart are one stack now.
            if let i = plan.result.changed.firstIndex(where: { $0.isSameCopy(as: moved) }) {
                plan.result.changed[i].qty += moved.qty
                plan.result.remove(e.id, was: e)
            } else {
                plan.result.write(moved, was: e)
            }
        }
        return plan
    }
}

// MARK: - The binder check files the copy you have

extension BinderCheck {
    /// Copies you own of `cardId` that aren't in any pocket — the ones a photographed pocket
    /// could be showing. Best guess first: already recorded in this binder, then not recorded
    /// anywhere, then kept in some other place.
    static func unpocketedCopies(of cardId: String, binder placeId: String,
                                 entries: [CollectionEntry]) -> [CollectionEntry] {
        func rank(_ e: CollectionEntry) -> Int {
            if e.place?.placeId == placeId { return 0 }
            return e.place == nil ? 1 : 2
        }
        return entries.filter { !$0.isSold && $0.cardId == cardId && $0.place?.pocket == nil }
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// True when it can't matter which of these copies goes in the pocket: same printing,
    /// condition, grade and grader, and none has its own identity (a copy ID or a history).
    static func interchangeable(_ copies: [CollectionEntry]) -> Bool {
        guard let first = copies.first else { return false }
        return copies.allSatisfy {
            $0.variant == first.variant && $0.condition == first.condition && $0.grade == first.grade
                && $0.grader == first.grader && $0.gradeLabel == first.gradeLabel
                && $0.copyId == nil && ($0.events ?? []).isEmpty && $0.place?.placeId == first.place?.placeId
        }
    }

    /// File `copy` into a pocket: moved if single, one split off if a stack.
    /// `recordsMove: false` for a card that was only just added: going in the binder is how it
    /// arrived, not something that happened to it later.
    static func file(_ copy: CollectionEntry, at ref: PlaceRef, into result: inout FilingResult,
                     now: Date = Date(), recordsMove: Bool = true, newId: () -> String = { UUID().uuidString }) {
        let (rest, one) = CopySplit.takeOne(from: copy, newId: newId())
        let isOriginal = one.id == copy.id
        var filed = one
        filed.place = ref
        if recordsMove { filed = CopyHistory.recordingChanges(from: isOriginal ? copy : nil, to: filed, at: now) }
        let before = result.originals.first { $0.id == copy.id } ?? copy
        result.write(filed, was: isOriginal ? before : nil)
        if let rest { result.write(rest, was: before) }
    }

    /// "B is here now": the card the record has in this pocket comes out of it, staying in the binder
    /// without one as "Take it out" leaves it, and `copy` goes in. One change, so one undo.
    static func replace(_ out: CollectionEntry, with copy: CollectionEntry, at ref: PlaceRef,
                        now: Date = Date(), newId: () -> String = { UUID().uuidString }) -> FilingResult {
        var result = FilingResult()
        takeOut(out, into: &result)
        file(copy, at: ref, into: &result, now: now, newId: newId)
        return result
    }

    /// The same for a card that isn't in the tin yet: `new` arrives in the pocket.
    static func replace(_ out: CollectionEntry, withNew new: CollectionEntry, at ref: PlaceRef) -> FilingResult {
        var result = FilingResult()
        takeOut(out, into: &result)
        var new = new
        new.place = ref
        result.write(new, was: nil)
        return result
    }

    private static func takeOut(_ e: CollectionEntry, into result: inout FilingResult) {
        var out = e
        out.place = e.place.map { PlaceRef(placeId: $0.placeId) }
        result.write(out, was: e)
    }

    /// Copies of `cardId` the record has in some other pocket, for a card that turned up where it
    /// wasn't expected: most often two cards that changed places. Leaves out copies this photo shows
    /// where they should be. This binder's first.
    static func copiesInOtherPockets(of cardId: String, binder placeId: String, rows: [BinderCheckRow],
                                     entries: [CollectionEntry]) -> [CollectionEntry] {
        let seenInPlace = Set(rows.filter { $0.result == .match }.compactMap { $0.expected?.id })
        let found = entries.filter {
            !$0.isSold && $0.cardId == cardId && $0.place?.pocket != nil && !seenInPlace.contains($0.id)
        }
        return found.filter { $0.place?.placeId == placeId } + found.filter { $0.place?.placeId != placeId }
    }

    /// "File all": every pocket the photo shows a card in that the tin has unpocketed, where it
    /// can't matter which copy goes in. Pockets whose copies differ are left for the owner to
    /// choose (`needsChoice`). Copies are used up as they're filed, so two pockets showing the
    /// same card take two copies, never one twice.
    static func fileOwned(_ rows: [BinderCheckRow], binder placeId: String, entries: [CollectionEntry],
                          now: Date = Date(), newId: () -> String = { UUID().uuidString })
        -> (result: FilingResult, filed: [String], needsChoice: [String]) {
        var working = entries
        var result = FilingResult()
        var filed: [String] = [], needsChoice: [String] = []
        for row in rows where row.result == .notLogged {
            guard let cardId = row.seen else { continue }
            let copies = unpocketedCopies(of: cardId, binder: placeId, entries: working)
            guard let copy = copies.first else { continue }          // really not in the tin
            guard interchangeable(copies) else { needsChoice.append(row.id); continue }
            file(copy, at: PlaceRef(placeId: placeId, page: row.page, pocket: row.pocket),
                 into: &result, now: now, newId: newId)
            working = result.applied(to: working)
            filed.append(row.id)
        }
        return (result, filed, needsChoice)
    }
}
