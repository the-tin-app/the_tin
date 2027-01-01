import Foundation
import Observation

// What the app asks after a card goes in the tin (Tomas, 2026-12-31): "it was on your wishlist, do
// you want to remove it?" and "you planned it for binder A, page 3, column 1, row 2 — is that where
// you put it?" Both questions, for every card added in one go, come on one sheet (`AddedCardPrompt`).

/// A copy that has just gone in the tin (`CollectionModel.onAcquired`).
struct AcquiredCopy: Equatable {
    /// The row it is on: its own, or the stack it joined.
    var entryId: String
    var cardId: String
    /// How many went in.
    var count: Int
    /// The Undo offer standing for the change that added it, when there is one (`addMany`).
    var undo: UUID? = nil
}

/// Cards added and not asked about yet. In memory only: a question is about what you're doing now,
/// and one asked on the next launch would be about a card already put away.
@MainActor @Observable
final class AddedCards {
    private(set) var waiting: [AcquiredCopy] = []
    /// Changes with every card, so whoever is about to ask waits for the last of a batch.
    private(set) var token = 0

    func add(_ copy: AcquiredCopy) {
        waiting.append(copy)
        token += 1
    }

    /// Undone: those cards are out again, so there is nothing to ask about them.
    func forget(undo: UUID) { waiting.removeAll { $0.undo == undo } }

    func take() -> [AcquiredCopy] {
        defer { waiting = [] }
        return waiting
    }
}

/// The questions a batch of added cards raises. Pure, and worked out at the moment of asking, so a
/// card un-hearted or filed in the meantime isn't asked about.
struct AddedCardQuestions: Equatable, Identifiable {
    /// One pocket of one binder, or one spot in a display case.
    struct Spot: Hashable {
        var placeId: String
        /// Counted from the place's first pocket.
        var index: Int
    }

    /// One copy, and the planned pockets it could have gone in. The likeliest is first.
    struct Pocket: Equatable, Identifiable {
        var id: Int
        var entryId: String
        var cardId: String
        var options: [Spot]
    }

    let id = UUID()
    /// Added cards that are on the wishlist, each once, in the order they went in.
    var wishlist: [String] = []
    var pockets: [Pocket] = []

    var isEmpty: Bool { wishlist.isEmpty && pockets.isEmpty }

    static func == (a: Self, b: Self) -> Bool { a.wishlist == b.wishlist && a.pockets == b.pockets }

    /// - Parameter wanted: the wishlist, or nothing when the owner chose not to be asked about it.
    static func make(_ added: [AcquiredCopy], wanted: Set<String>, places: [Place],
                     entries: [CollectionEntry]) -> AddedCardQuestions {
        var out = AddedCardQuestions()
        for copy in added where wanted.contains(copy.cardId) && !out.wishlist.contains(copy.cardId) {
            out.wishlist.append(copy.cardId)
        }

        // Every planned pocket with no card recorded in it, by the card it's for. Binders that exist
        // only in the app are left out: nothing is put in those.
        var open: [String: [(spot: Spot, planned: PlannedCard)]] = [:]
        for place in places.physical where place.kind.hasPockets {
            guard let plan = place.plan else { continue }
            let pockets = BinderPockets(place: place, entries: entries)
            let last = place.isCase ? min(plan.slots.count, place.perPage) : plan.slots.count
            for i in 0..<last {
                guard let planned = plan[i], pockets.isFree(page: i / place.perPage, pocket: i % place.perPage) else { continue }
                open[planned.cardId, default: []].append((Spot(placeId: place.id, index: i), planned))
            }
        }
        guard !open.isEmpty else { return out }

        // A stack added to twice is one row: ask once per copy, never more than the row has.
        var rows: [String] = [], counts: [String: Int] = [:]
        for copy in added {
            if counts[copy.entryId] == nil { rows.append(copy.entryId) }
            counts[copy.entryId, default: 0] += copy.count
        }
        var suggested = Set<Spot>()
        for id in rows {
            // Already in a pocket, sold or gone again: nothing to ask. A copy the owner said is kept
            // somewhere is only asked about pockets there.
            guard let e = entries.first(where: { $0.id == id }), !e.isSold, e.place?.pocket == nil else { continue }
            let fits = (open[e.cardId] ?? []).filter {
                BinderPages.fits(e, $0.planned) && (e.place == nil || e.place?.placeId == $0.spot.placeId)
            }
            // A pocket naming this printing is a better guess than one that takes any.
            let options = fits.filter { $0.planned.variant != nil }.map(\.spot) + fits.filter { $0.planned.variant == nil }.map(\.spot)
            for _ in 0..<min(counts[id] ?? 0, e.qty) {
                guard let guess = options.first(where: { !suggested.contains($0) }) else { break }
                suggested.insert(guess)
                out.pockets.append(Pocket(id: out.pockets.count, entryId: id, cardId: e.cardId,
                                          options: [guess] + options.filter { $0 != guess }))
            }
        }
        return out
    }

    /// Put copies in the pockets the owner said they're in. A pocket filled since the question was
    /// asked, or named twice, takes one card.
    static func file(_ answers: [(entryId: String, spot: Spot)], places: [Place], entries: [CollectionEntry],
                     newId: () -> String = { UUID().uuidString }) -> FilingResult {
        var result = FilingResult()
        for answer in answers {
            let now = result.applied(to: entries)
            guard let place = places.first(where: { $0.id == answer.spot.placeId }),
                  let copy = now.first(where: { $0.id == answer.entryId }), !copy.isSold, copy.place?.pocket == nil
            else { continue }
            let page = answer.spot.index / place.perPage, pocket = answer.spot.index % place.perPage
            guard BinderPockets(place: place, entries: now).isFree(page: page, pocket: pocket) else { continue }
            BinderCheck.file(copy, at: PlaceRef(placeId: place.id, page: page, pocket: pocket), into: &result,
                             recordsMove: false, newId: newId)
        }
        return result
    }
}
