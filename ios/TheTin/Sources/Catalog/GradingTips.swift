import Foundation

/// Grading tips and graph explanations (COPIES.md §6). Every tip says what it rests on, because
/// some are this card's own data, some are a grader's published standard, and some are Tomas's
/// rules of thumb — and the three deserve different trust.
///
/// Decided 2026-12-23: "PSA is hard to get a 7+ on these days" is replaced by each card's own
/// population figures (it conflicted with the published rates); the vintage and centering points
/// stay, worded as rules of thumb.
struct GradingTip: Equatable, Identifiable {
    enum Basis: Equatable {
        case thisCard
        /// A grader's own published standard. ⚠️ Re-check wording against the source before release.
        case publishedStandard(String)
        case ruleOfThumb

        var label: String {
            switch self {
            case .thisCard: return "This card's population"
            case .publishedStandard(let source): return source
            case .ruleOfThumb: return "Rule of thumb"
            }
        }
    }
    var text: String
    var basis: Basis
    var id: String { text }
}

enum GradingTips {
    /// Below this many graded copies, percentages say more about chance than about the card.
    static let minimumSample = 20
    /// Sets before this year read as "vintage" for the rule of thumb.
    static let vintageBefore = 2004

    static func forCard(psa rows: [PopulationRow], year: Int?) -> [GradingTip] {
        var tips: [GradingTip] = []
        let total = rows.first?.totalPopulation ?? rows.reduce(0) { $0 + $1.count }
        if total >= minimumSample {
            let grade = { (r: PopulationRow) in Double(r.displayGrade) ?? 0 }
            let tens = rows.filter { grade($0) >= 10 }.reduce(0) { $0 + $1.count }
            let sevenUp = rows.filter { grade($0) >= 7 }.reduce(0) { $0 + $1.count }
            let pct = { (n: Int) in (Double(n) / Double(total)).formatted(.percent.precision(.fractionLength(0))) }
            tips.append(GradingTip(
                text: "Of \(total.formatted()) copies PSA has graded, \(pct(tens)) came back a 10 and \(pct(sevenUp)) a 7 or better.",
                basis: .thisCard))
        } else if total > 0 {
            tips.append(GradingTip(text: "PSA has graded only \(total) of these — too few to say how this card tends to grade.",
                                   basis: .thisCard))
        }
        tips.append(GradingTip(
            text: "For a PSA 10, centering can be off by about 55/45 on the front and 75/25 on the back. Measure yours from its edit screen before you send it.",
            basis: .publishedStandard("PSA grading standards")))
        if let year {
            tips.append(year < vintageBefore
                ? GradingTip(text: "Older cards tend to grade lower: edge wear, print lines and centering from the era all count against them.",
                             basis: .ruleOfThumb)
                : GradingTip(text: "Modern cards often grade well, and the difference between a 9 and a 10 is usually centering.",
                             basis: .ruleOfThumb))
        }
        tips.append(GradingTip(
            text: "TAG scores out of 1,000 as well as 1–10: a Gem Mint 10 is 950–989 and a Pristine 10 is 990–1,000.",
            basis: .publishedStandard("TAG grading scale")))
        return tips
    }

    enum Graph {
        static let priceHistory = "Each point is the card's market price for one week, from recent sales. "
            + "A sudden step can be the catalog switching which printing it quotes, not the market moving."
        static let population = "Each bar is how many copies this grader has given that grade. "
            + "Resubmitted cards can be counted more than once, so totals run high. "
            + "A tall bar at 10 means 10s are common; a short one means they're scarce."
        static let gradeIt = "Weighs what this card sells for at each grade by how often PSA gives that grade, "
            + "against the raw price plus the fee. It's an average over every copy graded, not a read of yours."
    }
}
