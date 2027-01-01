import Foundation

/// The arithmetic of moving a divider: dragged to a new spot (`DividerGrid`), or a place at a time.
enum DividerOrder {
    /// The place in the order under a point, in a grid of equal cells filled row by row. A point past
    /// the last divider means the end.
    static func index(x: Double, y: Double, width: Double, height: Double, count: Int, columns: Int) -> Int {
        guard count > 0, columns > 0, width > 0, height > 0 else { return 0 }
        let rows = (count + columns - 1) / columns
        let col = min(max(Int(x / width * Double(columns)), 0), columns - 1)
        let row = min(max(Int(y / height * Double(rows)), 0), rows - 1)
        return min(row * columns + col, count - 1)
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
