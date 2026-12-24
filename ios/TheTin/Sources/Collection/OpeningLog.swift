import Foundation

/// Opening a sealed product (COPIES.md §5): what each pull cost, and what the box turned into.
/// Decision 4 (2026-12-23): the box's price is spread over its pulls, and each pull's cost stays
/// editable like any other price paid.
enum OpeningLog {
    /// One box's cost: the row's total price over its quantity.
    static func boxCost(_ s: SealedEntry) -> Double? {
        guard let paid = s.pricePaid, s.qty > 0 else { return nil }
        return paid / Double(s.qty)
    }

    /// The box's cost spread over `pulls` cards, in cents, so the shares add up to the box exactly:
    /// the first few carry the odd cents. nil when the box has no price.
    static func shares(boxCost: Double?, pulls: Int) -> [Double]? {
        guard let boxCost, pulls > 0 else { return nil }
        let cents = Int((boxCost * 100).rounded())
        let base = cents / pulls, extra = cents % pulls
        return (0..<pulls).map { Double(base + ($0 < extra ? 1 : 0)) / 100 }
    }

    /// The box row after one is opened: a single box is marked opened; from a stack of several,
    /// one is split off as opened (with its share of the price) and the rest stay sealed.
    static func open(_ s: SealedEntry, at: Date) -> (remaining: SealedEntry?, opened: SealedEntry) {
        guard s.qty > 1 else {
            var o = s; o.openedAt = at
            return (nil, o)
        }
        let unit = boxCost(s)
        var rest = s
        rest.qty -= 1
        rest.pricePaid = unit.map { $0 * Double(rest.qty) }
        var o = s
        o.id = UUID().uuidString
        o.qty = 1
        o.pricePaid = unit
        o.openedAt = at
        return (rest, o)
    }
}
