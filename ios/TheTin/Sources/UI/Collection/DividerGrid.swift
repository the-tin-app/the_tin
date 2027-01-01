import SwiftUI
import UniformTypeIdentifiers

/// The tin's dividers, which move when you hold one and drag it; the others make room as you go.
/// Holding without moving opens its menu, the way icons work on the Home Screen.
///
/// One drop area for the whole grid, not one per divider: leaving it puts everything back, so a drag
/// given up halfway can't leave an order on screen that was never saved. `ArrangeDividersSheet`
/// does the same job without dragging across the tin, as do Move up and Move down in the menu.
struct DividerGrid<Cell: View>: View {
    let groups: [CardGroup]
    /// 1 in the open tin, where they stand one behind the other.
    var columns = 1
    var spacing: CGFloat = 0
    let reorder: ([String]) async -> Void
    /// A divider and the one behind it, with its place in the order: the tin staggers the tabs and
    /// shows the sheet behind each, and both follow along while one is dragged.
    @ViewBuilder let cell: (_ group: CardGroup, _ behind: CardGroup?, _ index: Int) -> Cell

    /// The order while a divider is being dragged over the grid, and until it is saved.
    @State private var order: [String]?
    @State private var dragging: String?
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        layout
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onDrop(of: [.tinDivider], delegate: DividerDrop(accepts: dragging != nil, over: over, left: { settle(nil) }, drop: drop))
            .onChange(of: groups.map(\.id)) { order = nil }
    }

    private var layout: some View {
        let shown = self.shown
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: max(columns, 1)),
                  spacing: spacing) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, group in
                draggable(group, behind: i > 0 ? shown[i - 1] : nil, index: i)
            }
        }
    }

    private var shown: [CardGroup] {
        guard let order else { return groups }
        let byId = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { byId[$0] }
    }

    private func draggable(_ group: CardGroup, behind: CardGroup?, index: Int) -> some View {
        cell(group, behind, index)
            .opacity(order != nil && dragging == group.id ? 0.4 : 1)
            .onDrag {
                order = nil
                dragging = group.id
                return NSItemProvider(dividerId: group.id)
            }
    }

    private func over(_ point: CGPoint) {
        guard let dragging else { return }
        let now = order ?? groups.map(\.id)
        let index = DividerOrder.index(x: point.x, y: point.y, width: size.width, height: size.height,
                                       count: now.count, columns: columns)
        let next = DividerOrder.moving(dragging, to: index, in: now)
        if next != order { settle(next) }
    }

    private func settle(_ next: [String]?) {
        DragLog.shared.moves += 1
        withAnimation(reduceMotion ? nil : .snappy) { order = next }
    }

    private func drop() {
        dragging = nil
        guard let order, order != groups.map(\.id) else { settle(nil); return }
        Task {
            await reorder(order)
            // The saved order arrives by itself and clears this one. If saving failed it never
            // comes, and the dividers go back to where they really are.
            try? await Task.sleep(for: .seconds(1))
            if self.order == order { settle(nil) }
        }
    }
}

private struct DividerDrop: DropDelegate {
    let accepts: Bool
    let over: (CGPoint) -> Void
    let left: () -> Void
    let drop: () -> Void

    func validateDrop(info: DropInfo) -> Bool { accepts }
    func dropEntered(info: DropInfo) { DragLog.shared.enter += 1; over(info.location) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DragLog.shared.over += 1
        over(info.location)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { DragLog.shared.exit += 1; left() }
    func performDrop(info: DropInfo) -> Bool {
        DragLog.shared.drops += 1
        drop()
        return true
    }
}

extension UTType {
    /// A divider on the move. Its own type, so nothing dragged in from another app lands in the grid.
    static let tinDivider = UTType(exportedAs: "ai.reyes.thetin.divider")
}

private extension NSItemProvider {
    convenience init(dividerId: String) {
        self.init()
        registerDataRepresentation(forTypeIdentifier: UTType.tinDivider.identifier, visibility: .ownProcess) { done in
            done(Data(dividerId.utf8), nil)
            return nil
        }
    }
}
