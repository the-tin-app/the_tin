import Foundation

// The arithmetic behind the four objects on the Tin tab, away from the drawing so a test can read
// it. The drawing is in `UI/Objects`; DESIGN.md §5, "The four objects", says why they look as they do.

/// A display case from the front, worked out from the width of one card in it. Everything but the
/// frame and the name plate grows with the card, so one drawing serves the shelf and the open case.
struct CaseMetrics: Equatable {
    static let cardRatio = 0.717
    /// Below this a card in the case is a smudge, and a hundred of them are a hundred downloads.
    static let smallestArt = 20.0

    var rows: Int
    var cols: Int
    /// Width of one card.
    var card: Double
    var rim = 7.0
    var plate = 26.0

    var gap: Double { card * 0.10 }
    /// Air over a card, before the shelf above it.
    var headroom: Double { card * 0.15 }
    var shelf: Double { max(2, card * 0.045) }
    var cardHeight: Double { card / Self.cardRatio }
    var glassWidth: Double { Double(cols) * card + Double(cols + 1) * gap }
    var glassHeight: Double { Double(rows) * (cardHeight + headroom + shelf) + headroom * 0.4 }
    var width: Double { glassWidth + 2 * rim }
    var height: Double { glassHeight + rim + plate }
    var showsArt: Bool { card >= Self.smallestArt }

    /// The largest case of this shape inside a width and, on the shelf, a height.
    static func fitting(rows: Int, cols: Int, width: Double, height: Double? = nil,
                        rim: Double = 7, plate: Double = 26) -> CaseMetrics {
        let rows = max(1, rows), cols = max(1, cols)
        let across = Double(cols) * 1.10 + 0.10
        var card = (width - 2 * rim) / across
        if let height {
            let down = Double(rows) * (1 / cardRatio + 0.15 + 0.045) + 0.06
            card = min(card, (height - rim - plate) / down)
        }
        return CaseMetrics(rows: rows, cols: cols, card: max(1, card), rim: rim, plate: plate)
    }
}

/// A ring binder's thickness on the shelf: how many page edges show, from how many pages it has.
enum BinderThickness {
    static func edges(pages: Int) -> Int { min(9, max(3, (max(pages, 0) + 1) / 2 + 2)) }
}

/// The deck laid out: one pile per card, with how many copies are in the box and how many the deck
/// list asks for.
struct DeckPile: Equatable, Identifiable {
    var cardId: String
    /// Copies of this print in the box.
    var here: Int
    /// `here` plus what the list still lacks, leaving out basic energy that isn't logged. The same as
    /// `here` when there is no list.
    var want: Int
    var id: String { cardId }
    var isComplete: Bool { here >= want }
    /// "3", or "2/3" while the list asks for more.
    var badge: String { isComplete ? "\(here)" : "\(here)/\(want)" }

    /// The box's cards in the order given, then the ones the list names that aren't in it yet.
    ///
    /// What is here is counted from the box, print by print. A list line met by a reprint is met:
    /// only what a line still lacks adds to a pile, so nothing is counted twice.
    static func of(_ entries: [CollectionEntry], list lines: [DeckStatus.Line]) -> [DeckPile] {
        var piles: [DeckPile] = []
        var at: [String: Int] = [:]
        for e in entries where !e.isSold {
            if let i = at[e.cardId] {
                piles[i].here += e.qty
                piles[i].want += e.qty
            } else {
                at[e.cardId] = piles.count
                piles.append(DeckPile(cardId: e.cardId, here: e.qty, want: e.qty))
            }
        }
        for line in lines {
            let short = max(0, line.line.qty - line.here - line.notCounted)
            guard short > 0 else { continue }
            if let i = at[line.id] {
                piles[i].want += short
            } else {
                at[line.id] = piles.count
                piles.append(DeckPile(cardId: line.id, here: 0, want: short))
            }
        }
        return piles
    }
}
