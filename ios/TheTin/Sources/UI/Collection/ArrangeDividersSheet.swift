import SwiftUI

/// Order, rename and delete dividers, all in one list. On the Tin tab a long press does all three,
/// but it is easy to miss and dragging needs a steady hand, so this is the way that can be seen. Each
/// row's menu also moves its divider a place at a time, for anyone who can't drag at all.
struct ArrangeDividersSheet: View {
    let model: CollectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: CardGroup?
    @State private var deleting: CardGroup?

    var body: some View {
        NavigationStack {
            List {
                // The app's own undo toast sits under this sheet, so the sheet offers the same undo.
                if let offer = model.undoable {
                    Button { Task { await model.undoLastDelete() } } label: {
                        Label("Undo: \(offer.message)", systemImage: "arrow.uturn.backward")
                    }
                }
                Section {
                    ForEach(model.dividers) { row($0) }
                        .onMove { from, to in
                            var ids = model.dividers.map(\.id)
                            ids.move(fromOffsets: from, toOffset: to)
                            Task { await model.reorderGroups(ids: ids) }
                        }
                } footer: {
                    Text("Drag a divider to move it, or use Move up and Move down in its menu.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Arrange dividers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .dividerAlerts(model: model, renaming: $renaming, deleting: $deleting)
        }
    }

    private func row(_ group: CardGroup) -> some View {
        let n = model.entries(in: group.id).cardCount
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(DividerPalette.color(for: group.id))
                .frame(width: 18, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.name)
                Text("\(n) \(n == 1 ? "card" : "cards")").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .dividerMoveActions(model: model, group: group)
            Spacer()
            Menu {
                DividerMoveButtons(model: model, group: group)
                Button { renaming = group } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { deleting = group } label: { Label("Delete divider", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Move, rename or delete \(group.name)")
        }
    }
}

/// Move up and Move down, for a divider's menu. Grayed out at the ends, so the two stay put.
struct DividerMoveButtons: View {
    let model: CollectionModel
    let group: CardGroup

    var body: some View {
        Button { Task { await model.moveDivider(group, .up) } } label: { Label("Move up", systemImage: "arrow.up") }
            .disabled(!model.canMoveDivider(group, .up))
        Button { Task { await model.moveDivider(group, .down) } } label: { Label("Move down", systemImage: "arrow.down") }
            .disabled(!model.canMoveDivider(group, .down))
    }
}

extension View {
    /// The same two as VoiceOver actions on the divider itself. An action can't be grayed out, so at
    /// either end the one that would do nothing isn't offered.
    func dividerMoveActions(model: CollectionModel, group: CardGroup) -> some View {
        modifier(DividerMoveActions(model: model, group: group))
    }

    /// Rename and delete for a divider, asked the same way wherever they are offered.
    func dividerAlerts(model: CollectionModel, renaming: Binding<CardGroup?>,
                       deleting: Binding<CardGroup?>) -> some View {
        modifier(DividerAlerts(model: model, renaming: renaming, deleting: deleting))
    }
}

private struct DividerMoveActions: ViewModifier {
    let model: CollectionModel
    let group: CardGroup

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if model.canMoveDivider(group, .up) {
                Button("Move up") { Task { await model.moveDivider(group, .up) } }
            }
            if model.canMoveDivider(group, .down) {
                Button("Move down") { Task { await model.moveDivider(group, .down) } }
            }
        }
    }
}

private struct DividerAlerts: ViewModifier {
    let model: CollectionModel
    @Binding var renaming: CardGroup?
    @Binding var deleting: CardGroup?
    /// Second-stage confirmation for the one action that destroys cards rather than just a
    /// divider. Set only from the first alert's destructive button.
    @State private var destroying: CardGroup?
    /// The divider whose name is being asked for, set together with `name`: an alert reads its text
    /// field once, as it appears, so the name has to be there by then.
    @State private var naming: CardGroup?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming?.id) {
                guard let group = renaming else { return }
                name = group.name
                naming = group
                renaming = nil
            }
            .alert("Rename divider", isPresented: shown($naming), presenting: naming) { group in
                TextField("Name", text: $name)
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { return }
                    Task { await model.renameGroup(id: group.id, name: trimmed) }
                }
                Button("Cancel", role: .cancel) {}
            }
            // An ALERT, not a confirmationDialog. On iPad the dialog renders as a popover with no
            // anchor, so it appeared at the top of the screen — nowhere near the row you swiped —
            // and the choice you hadn't noticed was the one you didn't take (reported 2026-07-27).
            // Alerts are centred and identical on both platforms.
            .alert("Delete “\(deleting?.name ?? "")”?", isPresented: shown($deleting), presenting: deleting) { group in
                let n = count(group)
                if n > 0 {
                    Button("Keep \(n == 1 ? "the card" : "the \(n) cards")") {
                        Task { await model.deleteGroup(id: group.id, keepingEntries: true) }
                    }
                    // Hands off to a second alert rather than deleting here. Losing cards is not the
                    // same kind of act as losing a divider, and it shouldn't cost the same one tap.
                    Button("Delete \(n == 1 ? "card" : "cards") too", role: .destructive) { destroying = group }
                } else {
                    Button("Delete divider", role: .destructive) {
                        Task { await model.deleteGroup(id: group.id) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { group in
                let n = count(group)
                Text(n == 0 ? "This divider is empty."
                            : "\(n == 1 ? "1 card is" : "\(n) cards are") filed here. Keeping \(n == 1 ? "it moves it" : "them moves them") to No divider.")
            }
            // Step two, and the only place cards are actually destroyed. Named counts on purpose: the
            // number is the thing you're about to lose, so it belongs in the title, not the body.
            .alert(destroyTitle, isPresented: shown($destroying), presenting: destroying) { group in
                Button("Delete", role: .destructive) { Task { await model.deleteGroup(id: group.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This removes the cards from your tin, not just the divider. You'll get a moment to undo it.")
            }
    }

    private var destroyTitle: String {
        let n = destroying.map(count) ?? 0
        return "Delete \(n) \(n == 1 ? "card" : "cards") permanently?"
    }

    private func count(_ group: CardGroup) -> Int { model.entries(in: group.id).cardCount }

    private func shown(_ group: Binding<CardGroup?>) -> Binding<Bool> {
        Binding(get: { group.wrappedValue != nil }, set: { if !$0 { group.wrappedValue = nil } })
    }
}
