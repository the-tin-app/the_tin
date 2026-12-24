import Foundation

/// 3, 6, 9 and 12-month changes (Tomas, 2026-12-23: "longer readouts… 3,6,9,12 months on Market
/// movers… Movers should have more options, not replacing them").
///
/// `price_delta` carries 1d/7d/30d, diffed against prior catalog artifacts that are kept 45 days —
/// so it can't reach a year back. `price_history` can: PPT's weekly series, up to two years, kept
/// current by the overnight sweep, shipped in the Standard and Complete catalogs. So the long
/// windows are worked out on the phone from that, and no catalog change is needed: every catalog
/// already published works, and older app versions see nothing different.
///
/// Honesty rules (the note asked for both):
/// - A card whose history doesn't reach back the full window gets NO figure — never a shorter
///   window shown under the longer label.
/// - Both ends come from the same series, so a change can't be the gap between two printings the
///   way `price_latest.raw_usd` once could (see `Movers.implausiblePct`). The series is PPT's
///   card-level Near Mint history, so only raw Near Mint copies are measured against it.
enum LongWindow: String, CaseIterable, Identifiable {
    case m3 = "3m", m6 = "6m", m9 = "9m", m12 = "12m"
    var id: String { rawValue }

    var days: Int {
        switch self {
        case .m3: return 91
        case .m6: return 182
        case .m9: return 273
        case .m12: return 365
        }
    }

    var short: String {
        switch self {
        case .m3: return "3M"
        case .m6: return "6M"
        case .m9: return "9M"
        case .m12: return "1Y"
        }
    }

    var label: String {
        switch self {
        case .m3: return "in 3 months"
        case .m6: return "in 6 months"
        case .m9: return "in 9 months"
        case .m12: return "in a year"
        }
    }
}

struct LongDelta: Equatable {
    let pct: Double
    let fromUsd: Double
    let toUsd: Double
    let from: Date
    let to: Date
}

enum LongMoves {
    /// History is weekly, so the point nearest a target date can sit up to a week either side.
    /// Two weeks of slack on the far end, and the latest point must be this fresh too.
    static let toleranceDays = 14

    /// The change over `window` in one card's oldest-first series, measured back from its latest
    /// point. nil when the latest point is stale against `asOf`, the series doesn't reach back far
    /// enough, either end is unpriced, or the move is implausible.
    static func delta(_ points: [PricePoint], window: LongWindow, asOf: Date,
                      calendar: Calendar = Calendar(identifier: .gregorian)) -> LongDelta? {
        guard let last = points.last, last.value > 0 else { return nil }
        let day: TimeInterval = 86_400
        guard asOf.timeIntervalSince(last.date) <= Double(toleranceDays) * day else { return nil }
        let target = last.date.addingTimeInterval(-Double(window.days) * day)
        let earliest = target.addingTimeInterval(-Double(toleranceDays) * day)
        guard let base = points.last(where: { $0.date <= target && $0.date >= earliest }), base.value > 0 else {
            return nil
        }
        let pct = last.value / base.value - 1
        guard abs(pct) <= Movers.implausiblePct else { return nil }
        return LongDelta(pct: pct, fromUsd: base.value, toUsd: last.value, from: base.date, to: last.date)
    }

    /// Whether a copy is measured against the card's Near Mint series: raw, and Near Mint or
    /// condition not recorded. Graded and played copies move on other prices.
    static func measures(_ e: CollectionEntry) -> Bool {
        e.grade == nil && (e.conditionValue == nil || e.conditionValue == .nm)
    }

    /// "What did my tin do over 6 months", for the copies the long series can speak for.
    static func summary(entries: [CollectionEntry], value: (CollectionEntry) -> Double?,
                        deltas: [String: LongDelta]) -> Movers.Summary {
        var valueByCard: [String: Double] = [:], impactByCard: [String: Double] = [:], qtyByCard: [String: Int] = [:]
        var owned = Set<String>()
        for e in entries {
            owned.insert(e.cardId)
            guard measures(e), let d = deltas[e.cardId], let v = value(e) else { continue }
            valueByCard[e.cardId, default: 0] += v
            impactByCard[e.cardId, default: 0] += v - v / (1 + d.pct)
            qtyByCard[e.cardId, default: 0] += e.qty
        }
        let rows = impactByCard.compactMap { id, impact -> Movers.Row? in
            guard abs(impact) >= 0.005 else { return nil }
            return Movers.Row(cardId: id, qty: qtyByCard[id] ?? 0, value: valueByCard[id] ?? 0, impact: impact,
                              printing: nil, condition: .nm)
        }.sorted { abs($0.impact) == abs($1.impact) ? $0.cardId < $1.cardId : abs($0.impact) > abs($1.impact) }
        return Movers.Summary(rows: rows, totalImpact: impactByCard.values.reduce(0, +),
                              cardsWithData: valueByCard.count, totalCards: owned.count)
    }
}
