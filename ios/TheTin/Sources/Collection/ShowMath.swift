import Foundation

/// Show mode's arithmetic (COPIES.md §5): what to offer for a stack at a percentage of market, and
/// where that leaves a cash budget. Pure, so the view only shows it.
enum ShowMath {
    static let percents = [70, 80, 90, 100]

    /// What to offer for one line: market × percent × quantity, rounded down to the cent.
    /// nil when the card has no market price — an unpriced card is never offered $0.
    static func offer(market: Double?, percent: Int, qty: Int) -> Double? {
        guard let market, market > 0 else { return nil }
        return (market * Double(percent) / 100 * Double(qty) * 100).rounded(.down) / 100
    }

    struct Totals: Equatable {
        var market: Double
        var offer: Double
        var unpriced: Int
        /// Budget left after the offer; negative = over.
        var left: Double?
    }

    static func totals(lines: [(market: Double?, qty: Int)], percent: Int, budget: Double?) -> Totals {
        var market = 0.0, offer = 0.0, unpriced = 0
        for l in lines {
            guard let o = Self.offer(market: l.market, percent: percent, qty: l.qty) else { unpriced += l.qty; continue }
            market += (l.market ?? 0) * Double(l.qty)
            offer += o
        }
        return Totals(market: market, offer: offer, unpriced: unpriced, left: budget.map { $0 - offer })
    }
}
