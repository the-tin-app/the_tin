import Foundation

/// The arithmetic of moving a divider: pulled to a new place (`DividerStack`), or a place at a time.
enum DividerOrder {
    /// The place under a point, `y` down a stack of equally tall strips. It takes a little more than
    /// crossing the line to leave the place it's in (`now`), or a finger resting on the line would
    /// send the strips back and forth.
    static func slot(at y: Double, height: Double, count: Int, now: Int) -> Int {
        guard count > 0, height > 0 else { return now }
        let at = y / height * Double(count)
        if abs(at - (Double(now) + 0.5)) < 0.5 + grip { return now }
        return min(max(Int(at.rounded(.down)), 0), count - 1)
    }

    /// How far past the line, in strips.
    static let grip = 0.15

    /// How many places a strip stands aside while the one from `from` is held over `to`.
    static func shift(at i: Int, from: Int, to: Int) -> Int {
        if i == from { return to - from }
        if from < i, i <= to { return -1 }
        if to <= i, i < from { return 1 }
        return 0
    }

    /// `ids` with one of them at `index`, the others keeping their order.
    static func moving(_ id: String, to index: Int, in ids: [String]) -> [String] {
        guard ids.contains(id) else { return ids }
        var out = ids.filter { $0 != id }
        out.insert(id, at: min(max(index, 0), out.count))
        return out
    }

    /// One place nearer the start of the order, or nearer its end: up and down, as they stand.
    enum Step { case up, down }

    /// `ids` with one of them a place further up or down, or nil when it is already at that end.
    static func stepping(_ id: String, _ step: Step, in ids: [String]) -> [String]? {
        guard let at = ids.firstIndex(of: id) else { return nil }
        let to = step == .up ? at - 1 : at + 1
        return ids.indices.contains(to) ? moving(id, to: to, in: ids) : nil
    }

    /// "Trainers moved up, now 2 of 5." What VoiceOver says, since the focus doesn't move.
    static func spoken(_ name: String, _ step: Step, id: String, in ids: [String]) -> String {
        let moved = "\(name) moved \(step == .up ? "up" : "down")"
        guard let at = ids.firstIndex(of: id) else { return moved + "." }
        return "\(moved), now \(at + 1) of \(ids.count)."
    }
}
