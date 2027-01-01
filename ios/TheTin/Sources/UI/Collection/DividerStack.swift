import SwiftUI
import UniformTypeIdentifiers

/// The tin's dividers, one behind the other, in an order you change by moving them. Two ways: hold
/// one and drag it (holding without moving opens its menu, as icons do on the Home Screen), or tap
/// Reorder and pull a strip by its handle. `ArrangeDividersSheet` does the same in a plain list.
///
/// **Nothing changes place while one is being moved.** The strips stay where they are laid out and
/// are only drawn a slot higher or lower; the new order is laid out once, when you let go. Until
/// build 70 the strips swapped places under the finger. That left gaps with no divider in them, the
/// finger counted as having left the tin, every divider went back, which put the finger over one
/// again, and round it went (Tomas, 2027-01-01: "the other dividers are going crazy").
struct DividerStack<Cell: View>: View {
    let groups: [CardGroup]
    /// Strips move by their handles, and do nothing else.
    let arranging: Bool
    let carry: DividerCarry
    let reorder: ([String]) async -> Void
    /// A divider and the one behind it, with the place its tab is cut for.
    @ViewBuilder let cell: (_ group: CardGroup, _ behind: CardGroup?, _ cut: Int) -> Cell

    /// A strip on its way from one place to another.
    private struct Move: Equatable {
        let id: String
        let from: Int
        var to: Int
        /// How far the strip itself has been pulled. nil when the system carries it: then its own
        /// faint copy waits in the place it would land.
        var pulled: CGFloat?
    }

    /// The new order, from letting go until it is saved.
    @State private var order: [String]?
    /// The order the tabs are still cut for, so they slide to their new side after the strips land.
    @State private var cutOrder: [String]?
    @State private var move: Move?
    @State private var leaving: Task<Void, Never>?
    @State private var height: CGFloat = 0
    @GestureState private var pulling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var space: String { "dividers" }

    var body: some View {
        let shown = self.shown
        let ids = shown.map(\.id)
        let preview = move.map { DividerOrder.moving($0.id, to: $0.to, in: ids) } ?? ids
        let cuts = cutOrder ?? ids
        LazyVStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, group in
                strip(group, at: i, behind: behind(group.id, preview, shown), cut: cuts.firstIndex(of: group.id) ?? i)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .coordinateSpace(.named(Self.space))
        // The whole area, edge to edge: between two strips the finger is still in the tin.
        .contentShape(Rectangle())
        .onDrop(of: [.tinDivider], delegate: DividerDrop(carry: carry, over: { aimed(at: $0) }))
        .onChange(of: pulling) { if !pulling { letGo() } }
        .onChange(of: groups.map(\.id)) { _, now in saved(now) }
    }

    private var shown: [CardGroup] {
        guard let order else { return groups }
        let byId = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { byId[$0] }
    }

    private func behind(_ id: String, _ preview: [String], _ shown: [CardGroup]) -> CardGroup? {
        // Pulled out of the tin, a strip has nothing painted behind it.
        if let move, move.id == id, move.pulled != nil { return nil }
        guard let at = preview.firstIndex(of: id), at > 0 else { return nil }
        return shown.first { $0.id == preview[at - 1] }
    }

    private func strip(_ group: CardGroup, at i: Int, behind: CardGroup?, cut: Int) -> some View {
        let held = move?.id == group.id
        return cell(group, behind, cut)
            .opacity(held && move?.pulled == nil ? 0.4 : 1)
            .allowsHitTesting(!arranging)
            // While they are being put in order a strip doesn't open, but holding it still lifts it.
            .contentShape(Rectangle())
            .onDrag {
                pickUp(group.id)
                return NSItemProvider(dividerId: group.id)
            }
            .overlay(alignment: .trailing) {
                if arranging { handle(group.id, at: i) }
            }
            .offset(y: offset(at: i))
            .zIndex(held ? 1 : 0)
    }

    private func offset(at i: Int) -> CGFloat {
        guard let move else { return 0 }
        if i == move.from, let pulled = move.pulled { return pulled }
        return CGFloat(DividerOrder.shift(at: i, from: move.from, to: move.to)) * slot
    }

    /// Every strip is as tall as the next: one line on the tab, one on the sheet.
    private var slot: CGFloat { groups.isEmpty ? 0 : height / CGFloat(groups.count) }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.25) }

    private func aim(_ y: CGFloat, _ current: Int) -> Int {
        DividerOrder.slot(at: Double(y), height: Double(height), count: groups.count, now: current)
    }

    // MARK: By the handle

    private func handle(_ id: String, at i: Int) -> some View {
        Color.clear
            .frame(width: 76)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .updating($pulling) { _, now, _ in now = true }
                    .onChanged { pull(id, at: i, by: $0.translation.height, to: $0.location.y) }
            )
            .accessibilityHidden(true)   // Move up and Move down are on the strip itself
    }

    private func pull(_ id: String, at i: Int, by distance: CGFloat, to y: CGFloat) {
        guard move == nil || move?.id == id else { return }
        var next = move ?? Move(id: id, from: i, to: i, pulled: 0)
        next.pulled = distance
        let to = aim(y, next.to)
        if to == next.to {
            move = next
        } else {
            move = next
            withAnimation(motion) { move?.to = to }
        }
    }

    /// Runs when the finger lifts, and also when the system takes the touch away.
    private func letGo() {
        guard let held = move, held.pulled != nil else { return }
        withAnimation(motion) {
            move?.pulled = CGFloat(held.to - held.from) * slot
        } completion: {
            if move?.id == held.id { commit() }
        }
    }

    // MARK: Carried by the system

    private func pickUp(_ id: String) {
        carry.divider = id
        carry.stay = stay
        carry.leave = leave
        carry.land = land
    }

    private func aimed(at point: CGPoint) {
        guard let carried = carry.divider, let from = shown.firstIndex(where: { $0.id == carried }) else { return }
        stay()
        let now = move?.to ?? from
        let to = aim(point.y, now)
        guard move == nil || to != now else { return }
        withAnimation(motion) { move = Move(id: carried, from: from, to: to, pulled: nil) }
    }

    private func stay() {
        leaving?.cancel()
        leaving = nil
    }

    /// Off the screen the tin is on. Everything goes back, but not at once: going from the tin to the
    /// rest of the screen is reported as leaving the one before entering the other.
    private func leave() {
        leaving?.cancel()
        leaving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            withAnimation(motion) { move = nil }
        }
    }

    private func land() {
        stay()
        carry.divider = nil
        commit()
    }

    // MARK: Saving

    /// The strips are drawn where they belong; now lay them out there, which must not show.
    private func commit() {
        guard let done = move else { return }
        let old = shown.map(\.id)
        let new = DividerOrder.moving(done.id, to: done.to, in: old)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            move = nil
            if new != old { order = new; cutOrder = old }
        }
        guard new != old else { return }
        Task {
            withAnimation(motion) { cutOrder = nil }
            await reorder(new)
            // The saved order arrives by itself and clears this one. If saving failed it never
            // comes, and the dividers go back to where they really are.
            try? await Task.sleep(for: .seconds(1))
            if order == new { withAnimation(motion) { order = nil } }
        }
    }

    private func saved(_ now: [String]) {
        // An earlier move being saved while a later one is on screen: the later one is on its way.
        if let order, order != now, Set(order) == Set(now) { return }
        order = nil
        // A divider came or went underneath: the places being moved between aren't there any more.
        if let move, now.indices.contains(move.from), now[move.from] == move.id, now.indices.contains(move.to) { return }
        move = nil
    }
}

/// The divider the system is carrying, shared between the tin and the screen around it. Near an edge
/// the screen scrolls by itself, and can take the tin away from under the finger: a divider let go
/// there still lands in the last place it was shown in.
final class DividerCarry {
    fileprivate(set) var divider: String?
    fileprivate var stay: () -> Void = {}
    fileprivate var leave: () -> Void = {}
    fileprivate var land: () -> Void = {}
}

private struct DividerDrop: DropDelegate {
    let carry: DividerCarry
    /// nil around the tin, where there is no place to aim for.
    var over: ((CGPoint) -> Void)?

    func validateDrop(info: DropInfo) -> Bool { carry.divider != nil }
    func dropEntered(info: DropInfo) { aim(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        aim(info)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { carry.leave() }
    func performDrop(info: DropInfo) -> Bool {
        carry.land()
        return true
    }
    private func aim(_ info: DropInfo) { if let over { over(info.location) } else { carry.stay() } }
}

extension View {
    /// On the screen the tin is on, so a divider can be let go anywhere.
    func landsDividers(_ carry: DividerCarry) -> some View {
        onDrop(of: [.tinDivider], delegate: DividerDrop(carry: carry))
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
