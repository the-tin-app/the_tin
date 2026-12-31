import Foundation

/// The arithmetic of dragging a divider to a new spot (`DividerGrid`).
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
}
