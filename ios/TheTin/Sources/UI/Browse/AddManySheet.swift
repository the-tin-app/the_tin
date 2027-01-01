import SwiftUI

/// Where the picked cards go and what condition they are in, asked once for all of them. The
/// same choices, in the same order, as "Save to tin" asks about one card.
struct AddManySheet: View {
    struct Choice {
        var destination: RouteDestination
        var condition: CardCondition
    }

    let count: Int
    /// How many of them are in the tin already.
    let owned: Int
    let collection: CollectionModel
    let onAdd: (Choice) -> Void

    private enum Target: Hashable { case tin, group(String), new }

    @Environment(\.dismiss) private var dismiss
    @State private var target = Target.tin
    @State private var newName = ""
    @State private var condition = CardCondition.nm

    var body: some View {
        NavigationStack {
            Form {
                dividerSection
                conditionSection
            }
            .navigationTitle("Add \(cards(count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let destination { onAdd(Choice(destination: destination, condition: condition)) }
                        dismiss()
                    }
                    .disabled(destination == nil || fullMessage != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var dividerSection: some View {
        Section {
            Picker("Divider", selection: $target) {
                Text("No divider").tag(Target.tin)
                ForEach(collection.fileableGroups) { Text($0.name).tag(Target.group($0.id)) }
                Text("New divider…").tag(Target.new)
            }
            if target == .new {
                TextField("New divider name", text: $newName)
            }
        } footer: {
            if let note = fullMessage ?? homeNote { Text(note) }
        }
    }

    private var conditionSection: some View {
        Section {
            Picker("Condition", selection: $condition) {
                ForEach(CardCondition.allCases) { Text($0.rawValue).tag($0) }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("One copy of each, in the printing it usually comes in. You can change any of them later.")
                if owned > 0 { Text(ownedNote) }
            }
        }
    }

    private var ownedNote: String {
        let which = owned < count ? "\(owned) of these" : count == 1 ? "this one" : "all of these"
        return "You already have \(which). You'll have one more of \(owned == 1 ? "it" : "each")."
    }

    /// nil while a new divider has no name yet.
    private var destination: RouteDestination? {
        switch target {
        case .tin: return .tin
        case .group(let id): return .group(id)
        case .new:
            let name = newName.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : .newGroup(name)
        }
    }

    /// A deck box stops at 60: said here, before anything is added.
    private var fullMessage: String? {
        guard case .group(let id) = target else { return nil }
        return collection.deckFullMessage(adding: count, to: id)
    }

    /// The divider's own "New cards go in" place, which these follow like any new card.
    private var homeNote: String? {
        guard case .group(let id) = target,
              let home = collection.place(collection.homePlace(behind: id)?.placeId) else { return nil }
        return "New cards behind this divider go in \(home.name)."
    }

    private func cards(_ n: Int) -> String { "\(n) \(n == 1 ? "card" : "cards")" }
}
