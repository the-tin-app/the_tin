import Foundation

/// "Card stories": a year of the tin, worked out on the phone from what's already recorded.
struct YearRecap: Equatable {
    var year: Int
    var added = 0
    var pulled = 0
    var graded: [String] = []          // entry ids that came back from grading this year
    var gone = 0
    var withStories: [String] = []     // entry ids with a note
    var longestKept: String?           // the owned copy acquired earliest
    var bestGrade: String?             // highest grade returned this year

    static func compute(_ all: [CollectionEntry], year: Int, calendar: Calendar = .current) -> YearRecap {
        func inYear(_ d: Date?) -> Bool { d.map { calendar.component(.year, from: $0) == year } ?? false }
        var r = YearRecap(year: year)
        var best: (Int, String)?
        for e in all {
            if inYear(e.addedAt) { r.added += e.qty }
            if e.acquiredViaValue == .pulled, inYear(e.acquiredAt ?? e.addedAt) { r.pulled += e.qty }
            if inYear(e.soldAt) { r.gone += e.qty }
            if !(e.note ?? "").isEmpty { r.withStories.append(e.id) }
            for ev in e.events ?? [] where ev.kind == .returnedFromGrading && inYear(ev.at) {
                r.graded.append(e.id)
                if let g = ev.result.flatMap(Grade.init(rawValue:)), let n = Int(g.rawValue.dropFirst(3)),
                   n > (best?.0 ?? 0) { best = (n, e.id) }
            }
        }
        r.bestGrade = best?.1
        r.longestKept = all.filter { !$0.isSold && $0.acquiredAt != nil }.min { $0.acquiredAt! < $1.acquiredAt! }?.id
        return r
    }
}
