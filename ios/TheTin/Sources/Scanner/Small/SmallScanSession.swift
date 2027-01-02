import Foundation

/// When the small scanner is sure, and when it asks.
///
/// Score and lead were picked on 3,000 made-up pictures (catalog art, changed as in training, on a
/// made-up background; never on real photos), one look each, 2027-01-02. At 1.1 and 0.15, 94% of the
/// right answers are taken and none of the 80 wrong ones was. With the card's own row removed from the
/// table, a look-alike is still taken 12% of the time: a card the table doesn't have can be named as
/// another. Lowering either number raises that quickly and gains almost nothing.
struct SmallLockConfig {
    /// Looks in a row that must name the same card.
    var steadyLooks = 3
    /// How alike the card and its catalog picture must be. Combined score, see `SmallScannerFormat`.
    var minScore: Float = 1.1
    /// How far ahead of every other card the winner must be.
    var minMargin: Float = 0.15
    /// Looks at one card without being sure before the four choices go up.
    var askAfterLooks = 15
    /// Empty looks in a row before the card counts as gone.
    var graceMisses = 6
}

/// The small scanner's half of `ScanSession`: same events, same rules for the person holding the
/// card (one answer per card, a chooser stays until it is answered, a new card sliding in frees the
/// scanner), on similarity scores instead of matched points.
///
/// One look at a card can be blurred or catch a reflection, so the looks are averaged. A wrong card
/// that wins one look rarely wins the next, while the right one is near the top of all of them.
final class SmallScanSession {
    private let config: SmallLockConfig
    /// Cards printed with the same picture, by row. A winner that has any is never taken without
    /// asking: the picture can't tell them apart.
    private let twins: (Int) -> [Int]

    private var sum: [Float] = []
    private(set) var looks = 0
    private var leader: Int?
    private var streak = 0
    private var misses = 0
    /// What the card that has had its answer may look like: itself, and every card it was put up
    /// beside. Any of them winning a look is that same card, not a new one.
    private var answered: Set<Int> = []
    private(set) var isLatched = false
    private var swapRow: Int?
    private var swapStreak = 0
    private var swapSum: [Float] = []
    /// Cards never to name, whatever they score: ones this phone's catalog doesn't have.
    private let hidden: Set<Int>
    private var suppressed: Set<Int> = []
    private var shown: [Int] = []
    private var chooserPending = false

    enum Event: Equatable {
        case idle
        case guide(Int?)
        case ambiguous([Int])
        case lock(Int)
    }

    init(config: SmallLockConfig = SmallLockConfig(), hidden: Set<Int> = [],
         twins: @escaping (Int) -> [Int] = { _ in [] }) {
        self.config = config; self.hidden = hidden; self.twins = twins
        suppressed = hidden
    }

    /// The card that has had its answer is still there and nothing has changed.
    var isResting: Bool { isLatched && swapStreak == 0 && misses == 0 }
    /// Nobody is waiting for an answer: this card has had one, and no other has turned up.
    var isAnswered: Bool { isLatched && swapStreak == 0 }

    var confirmations: Int { isLatched ? config.steadyLooks : min(streak, config.steadyLooks) }
    var confirmationsNeeded: Int { config.steadyLooks }

    /// No card in this look.
    func ingestEmpty() -> Event {
        if chooserPending { return .idle }
        misses += 1
        if misses >= config.graceMisses { clear() }
        return .idle
    }

    /// One look's score for every card in the catalog.
    func ingest(_ scores: [Float]) -> Event {
        if chooserPending { return .idle }
        misses = 0
        if isLatched {
            // The next pocket of a binder slides in with no gap. A different card that is clearly
            // itself for a few looks means the old one is gone.
            let top = Self.best(scores, count: 2, skipping: suppressed)
            if let first = top.first, !answered.contains(first), scores[first] >= config.minScore,
               top.count < 2 || scores[first] - scores[top[1]] >= config.minMargin || twins(first).contains(top[1]) {
                if first == swapRow, swapSum.count == scores.count {
                    swapStreak += 1
                } else {
                    swapStreak = 1; swapRow = first
                }
                guard swapStreak >= config.steadyLooks else {
                    if swapStreak == 1 { swapSum = scores } else { for i in scores.indices { swapSum[i] += scores[i] } }
                    return .idle
                }
                // Those looks were already looks at the new card: they count, so the person going
                // through a pile doesn't wait for them twice. This one is added below.
                let (earlier, count) = (swapSum, swapStreak - 1)
                clear()
                sum = earlier; looks = count; leader = first; streak = count
            } else {
                swapRow = nil; swapStreak = 0; swapSum = []
                return .idle
            }
        }

        if sum.count != scores.count { sum = scores } else { for i in scores.indices { sum[i] += scores[i] } }
        looks += 1
        let ranked = Self.best(sum, count: 8, skipping: suppressed)
        guard let top = ranked.first else { return .guide(nil) }
        // The streak follows each look's own winner, so an average carried by one lucky look can't
        // count as three looks agreeing.
        let own = Self.best(scores, count: 1, skipping: suppressed).first
        streak = (own == top && leader == top) ? streak + 1 : (own == top ? 1 : 0)
        leader = top

        let n = Float(looks)
        let same = twins(top)
        let rival = ranked.dropFirst().first { !same.contains($0) }
        let margin = rival.map { (sum[top] - sum[$0]) / n } ?? .infinity
        let sure = streak >= config.steadyLooks && sum[top] / n >= config.minScore && margin >= config.minMargin
        if sure {
            guard same.isEmpty else {
                // The reprints of this very picture first, then whatever else came close.
                return ask([top] + same.sorted { sum[$0] > sum[$1] } + ranked.dropFirst())
            }
            latch([top])
            return .lock(top)
        }
        if looks >= config.askAfterLooks { return ask(ranked) }
        return .guide(top)
    }

    private func ask(_ rows: [Int]) -> Event {
        var seen = Set<Int>()
        shown = Array(rows.filter { !suppressed.contains($0) && seen.insert($0).inserted }.prefix(4))
        latch(Set(shown))
        chooserPending = true
        return .ambiguous(shown)
    }

    private func latch(_ rows: Set<Int>) { isLatched = true; answered = rows; swapRow = nil; swapStreak = 0; swapSum = [] }

    /// The person picked a card: hold until this one leaves.
    func acknowledge(_ row: Int?) { latch(Set(shown).union(row.map { [$0] } ?? [])); chooserPending = false }

    /// "None of these": look at the same card again without the four just turned down.
    func dismissChooser() {
        let turnedDown = shown
        clear()
        suppressed.formUnion(turnedDown)
    }

    func reject(_ row: Int?) { clear(); if let row { suppressed.insert(row) } }
    func reset() { clear() }

    private func clear() {
        sum = []; looks = 0; leader = nil; streak = 0; misses = 0
        isLatched = false; answered = []; swapRow = nil; swapStreak = 0; swapSum = []
        suppressed = hidden; shown = []; chooserPending = false
    }

    /// Rows of the highest scores, best first. Ties go to the lower row, so the order never flickers.
    static func best(_ scores: [Float], count: Int, skipping: Set<Int> = []) -> [Int] {
        var top: [(row: Int, score: Float)] = []
        scores.withUnsafeBufferPointer { s in
            for row in 0..<s.count {
                let v = s[row]
                if top.count == count, v <= top[count - 1].score { continue }
                if !skipping.isEmpty, skipping.contains(row) { continue }
                var at = top.count
                while at > 0, top[at - 1].score < v { at -= 1 }
                top.insert((row, v), at: at)
                if top.count > count { top.removeLast() }
            }
        }
        return top.map(\.row)
    }
}
