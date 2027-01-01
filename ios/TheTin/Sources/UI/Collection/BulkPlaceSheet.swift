import SwiftUI

/// "Set place" for the ticked cards: the edit form's "Where it is", once for all of them
/// (`BulkPlace`). Says what will happen before anything is written.
struct BulkPlaceSheet: View {
    let model: CollectionModel
    /// The ticked cards, in the order they're listed.
    let ids: [String]
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// nil = nothing chosen yet, "" = not recorded.
    @State private var placeId: String?
    @State private var givesPockets = true
    @State private var adding = false
    @State private var working = false

    private var places: [Place] { model.places.physical }
    private var place: Place? { places.first { $0.id == placeId } }
    /// Read live, so a card sold or split since it was ticked isn't written back as it was.
    private var cards: [CollectionEntry] {
        let byId = Dictionary(model.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byId[$0] }
    }
    private var plan: BinderFill.Plan? {
        guard placeId != nil else { return nil }
        return BulkPlace.plan(cards, to: place, pockets: givesPockets, all: model.allEntries)
    }

    var body: some View {
        let plan = plan
        NavigationStack {
            Form {
                Section {
                    Picker("Where they are", selection: $placeId) {
                        Text("Choose a place").tag(String?.none)
                        Text("Not recorded").tag(String?.some(""))
                        ForEach(places) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    if place?.kind == .binder {
                        Toggle("Give each card a pocket", isOn: $givesPockets)
                    }
                    Button("Add a place") { adding = true }
                } footer: {
                    if let note { Text(note) }
                }
                if let plan {
                    Section("What will happen") { summary(plan) }
                }
            }
            .navigationTitle("Set place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if let plan { save(plan) } }
                        .disabled(working || (plan?.result.isEmpty ?? true))
                }
            }
            .sheet(isPresented: $adding) { NavigationStack { PlaceEditor(model: model, place: nil) } }
        }
    }

    private var note: String? {
        guard let place else { return nil }
        if place.isCase { return "They're kept in the case without a spot. Open the case to lay them out." }
        guard place.kind == .binder else { return nil }
        return givesPockets
            ? "They go in the next empty pockets, in the order they're listed. A pocket planned for a card waits for that card. A ×3 takes three pockets."
            : "They're kept in the binder without a pocket. You can file them later."
    }

    @ViewBuilder private func summary(_ plan: BinderFill.Plan) -> some View {
        if plan.result.isEmpty {
            Text(place == nil ? "None of these cards has a place recorded." : "These cards are all there already.")
                .foregroundStyle(.secondary)
        } else {
            Text(headline(plan))
            if plan.splitCount > 0 {
                Text("Stacks are split, so each copy has its own pocket.").foregroundStyle(.secondary)
            }
            let moving = place == nil ? 0 : cards.filter { $0.place != nil && $0.place?.placeId != placeId }.cardCount
            if moving > 0 {
                Text("\(Self.counted(moving)) recorded somewhere else now, and will move.").foregroundStyle(.secondary)
            }
            if place != nil, !plan.alreadyHere.isEmpty {
                Text("Already there, left as they are: \(plan.alreadyHere.cardCount)").foregroundStyle(.secondary)
            }
        }
    }

    private func headline(_ plan: BinderFill.Plan) -> String {
        guard let place else { return "\(Self.counted(plan.cardCount)) will have no place recorded." }
        guard let last = plan.lastPage, let first = plan.placements.map(\.page).min() else {
            return "\(Self.counted(plan.cardCount)) in \(place.name)"
        }
        let pages = first == last ? "page \(first + 1)" : "pages \(first + 1) to \(last + 1)"
        return "\(Self.counted(plan.cardCount)) in \(place.name), \(pages)"
    }

    private static func counted(_ n: Int) -> String { n == 1 ? "1 card" : "\(n) cards" }

    private func save(_ plan: BinderFill.Plan) {
        working = true
        Task {
            let n = Self.counted(plan.cardCount)
            let saved = await model.applyFiling(plan.result, message: place.map { "Put \(n) in \($0.name)" }
                                                    ?? "Cleared the place of \(n)")
            working = false
            guard saved else { return }
            dismiss()
            onDone()
        }
    }
}
