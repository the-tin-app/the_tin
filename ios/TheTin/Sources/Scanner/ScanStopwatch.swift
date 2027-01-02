import Foundation

/// How long one card took, from the first camera picture it was seen in to the answer (a card named,
/// or the four choices put up). The same rule for both scanners, so their times can be compared.
struct ScanStopwatch {
    /// Empty pictures in a row that mean the card left. Fewer than that is a flicker, and the
    /// clock keeps running: the person holding the card is still waiting.
    static let goneAfter = 12
    private var since: ContinuousClock.Instant?
    private var empty = 0

    /// Call once per picture, with what came of it. `latched`: the answer for this card has already
    /// been given, so nobody is waiting for one.
    mutating func note(_ outcome: inout FrameOutcome, start: ContinuousClock.Instant,
                       end: ContinuousClock.Instant, latched: Bool) {
        outcome.lookSeconds = Self.seconds(end - start)
        if outcome.noCard {
            empty += 1
            if empty >= Self.goneAfter { since = nil }
            return
        }
        empty = 0
        switch outcome.event {
        case .lock?, .ambiguous?:
            outcome.scanSeconds = Self.seconds(end - (since ?? start))
            since = nil
        default:
            if latched { since = nil } else if since == nil { since = start }
        }
    }

    mutating func reset() { since = nil; empty = 0 }

    static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
