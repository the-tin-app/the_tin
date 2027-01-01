import SwiftUI

/// Asks about cards that have just gone in the tin: take them off the wishlist, and are they in the
/// pocket that was planned for them (`AddedCardQuestions`).
///
/// One sheet, never a popup per card. It waits until adding has stopped and nothing else is on
/// screen, so filing a tray of scans one by one asks once, about all of them, when the tray closes.
@MainActor
struct AddedCardPrompt: ViewModifier {
    let app: AppModel
    let collection: CollectionModel
    let store: CatalogStore
    @State private var questions: AddedCardQuestions?
    @State private var answer = AddedCardAnswer()

    func body(content: Content) -> some View {
        content
            .task(id: app.addedCards.token) { await ask() }
            // Applied once the sheet has gone, so the Undo toasts it raises have their full time in
            // view, and so swiping it away keeps whatever was already answered.
            .sheet(item: $questions, onDismiss: apply) {
                AddedCardSheet(questions: $0, places: collection.places, store: store, answer: $answer)
            }
    }

    private func ask() async {
        guard !app.addedCards.waiting.isEmpty else { return }
        // A new card restarts this task. The first wait also outlasts the form's own dismissal and
        // `printLabelAfterDismiss`, whose label sheet then goes first.
        repeat {
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled { return }
        } while Self.somethingIsOnScreen || canStillUndo
        let found = AddedCardQuestions.make(
            app.addedCards.take(), wanted: WishlistAutoRemove.choice == .ask ? app.wants?.wanted ?? [] : [],
            places: collection.places, entries: collection.entries)
        guard !found.isEmpty else { return }
        answer = AddedCardAnswer()
        questions = found
    }

    /// The Undo for these very cards is still at the bottom of the screen, where the sheet would
    /// cover it until it lapsed.
    private var canStillUndo: Bool {
        guard let offer = collection.undoable?.id else { return false }
        return app.addedCards.waiting.contains { $0.undo == offer }
    }

    /// A sheet, alert or menu over the tabs. UIKit is asked because SwiftUI has no way to: cards are
    /// added from a dozen screens, and a presentation raised under any other is silently dropped.
    private static var somethingIsOnScreen: Bool {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.contains { window in
            guard window.isKeyWindow else { return false }
            var top = window.rootViewController?.presentedViewController
            // An active search field counts as presented; it isn't in the way.
            while let search = top as? UISearchController { top = search.presentedViewController }
            return top != nil
        }
    }

    private func apply() {
        let given = answer
        answer = AddedCardAnswer()
        // In a task of its own, not inside the sheet's dismissal, where a toast's entrance can be lost.
        Task {
            let filed = await file(given.file)
            for id in given.remove { app.wants?.removeAcquired(id, named: name(id), goesWith: filed) }
        }
    }

    /// File the copies, and return the undo offer that raised so the wishlist's can join it.
    private func file(_ answers: [(entryId: String, spot: AddedCardQuestions.Spot)]) async -> UUID? {
        let filing = AddedCardQuestions.file(answers, places: collection.places, entries: collection.allEntries)
        guard !filing.isEmpty else { return nil }
        let filed = filing.changed.filter { $0.place?.pocket != nil }
        let message = if filed.count == 1, let copy = filed.first {
            "Filed \(name(copy.cardId)) in \(collection.place(copy.place?.placeId)?.name ?? "its pocket")"
        } else {
            "Filed \(filed.count) cards where they go"
        }
        guard await collection.applyFiling(filing, message: message) else { return nil }
        return collection.undoable?.id
    }

    private func name(_ id: String) -> String { (try? store.card(id: id))?.name ?? "the card" }
}

struct AddedCardAnswer {
    /// Wishlist cards to take off the list.
    var remove: [String] = []
    /// Copies that are in a planned pocket.
    var file: [(entryId: String, spot: AddedCardQuestions.Spot)] = []
}

private struct AddedCardSheet: View {
    let questions: AddedCardQuestions
    let places: [Place]
    let store: CatalogStore
    @Binding var answer: AddedCardAnswer

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var asksWishlist: Bool
    @State private var asksPockets: Bool
    /// Everything starts ticked: the button under the list is the answer, and says how many.
    @State private var removing: Set<String>
    @State private var filing: Set<Int>
    @State private var spots: [Int: AddedCardQuestions.Spot]

    init(questions: AddedCardQuestions, places: [Place], store: CatalogStore, answer: Binding<AddedCardAnswer>) {
        self.questions = questions; self.places = places; self.store = store
        _answer = answer
        _asksWishlist = State(initialValue: !questions.wishlist.isEmpty)
        _asksPockets = State(initialValue: !questions.pockets.isEmpty)
        _removing = State(initialValue: Set(questions.wishlist))
        _filing = State(initialValue: Set(questions.pockets.map(\.id)))
        _spots = State(initialValue: Dictionary(uniqueKeysWithValues: questions.pockets.compactMap { p in
            p.options.first.map { (p.id, $0) }
        }))
    }

    var body: some View {
        NavigationStack {
            List {
                if asksWishlist { wishlist }
                if asksPockets { pockets }
            }
            .navigationTitle("Just added")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Wishlist

    @ViewBuilder private var wishlist: some View {
        let ids = questions.wishlist
        Section {
            if ids.count == 1 {
                question(ids[0], "You just added \(name(ids[0])) to your tin, and it's on your wishlist. Do you want to remove it from your wishlist?")
            } else {
                Text("You just added \(ids.count) cards that are on your wishlist. Do you want to remove them from your wishlist?")
                ForEach(ids, id: \.self) { id in
                    tick(removing.contains(id), id, detail: number(id)) { removing.formSymmetricDifference([id]) }
                }
            }
            Button(ids.count == 1 ? "Remove from wishlist" : "Remove \(removing.count) from wishlist") {
                answer.remove = ids.filter(removing.contains)
                finish { asksWishlist = false }
            }
            .disabled(removing.isEmpty)
            Button(ids.count == 1 ? "Keep it" : "Keep them all") { finish { asksWishlist = false } }
        } header: { Text("Wishlist") } footer: {
            Text("The wishlist's sort menu can do this for you, or stop asking.")
        }
    }

    // MARK: Planned pockets

    @ViewBuilder private var pockets: some View {
        let asked = questions.pockets
        Section {
            if asked.count == 1, let spot = spots[asked[0].id] {
                question(asked[0].cardId, "You planned \(name(asked[0].cardId)) for \(describe(spot)). Is that where you put it?")
                choice(asked[0])
            } else {
                Text("You planned where \(asked.count) of these cards go. Is that where you put them?")
                ForEach(asked) { p in
                    tick(filing.contains(p.id), p.cardId, detail: spots[p.id].map(describe) ?? "") { toggle(p) }
                    if filing.contains(p.id) { choice(p) }
                }
            }
            Button(asked.count == 1 ? "Yes, it's there" : "Yes, \(filing.count) \(filing.count == 1 ? "is" : "are") there") {
                answer.file = asked.filter { filing.contains($0.id) }.compactMap { p in spots[p.id].map { (p.entryId, $0) } }
                finish { asksPockets = false }
            }
            .disabled(filing.isEmpty)
            Button(asked.count == 1 ? "No" : "No, none of them") { finish { asksPockets = false } }
        } header: { Text("Where it goes") }
    }

    /// The pockets the other ticked rows have.
    private func taken(besides p: AddedCardQuestions.Pocket) -> Set<AddedCardQuestions.Spot> {
        Set(questions.pockets.filter { $0.id != p.id && filing.contains($0.id) }.compactMap { spots[$0.id] })
    }

    /// Ticking a row whose pocket another row took meanwhile gives it the next one, if there is one.
    private func toggle(_ p: AddedCardQuestions.Pocket) {
        if filing.contains(p.id) { filing.remove(p.id); return }
        let others = taken(besides: p)
        if let mine = spots[p.id], others.contains(mine) {
            guard let next = p.options.first(where: { !others.contains($0) }) else { return }
            spots[p.id] = next
        }
        filing.insert(p.id)
    }

    /// Only when the card is planned in more than one free place, less the ones other rows took.
    @ViewBuilder private func choice(_ p: AddedCardQuestions.Pocket) -> some View {
        let others = taken(besides: p)
        let options = p.options.filter { !others.contains($0) }
        if options.count > 1 {
            Picker("Put it in", selection: Binding(get: { spots[p.id] ?? options[0] }, set: { spots[p.id] = $0 })) {
                ForEach(options, id: \.self) { Text(describe($0)).tag($0) }
            }
            .font(.footnote)
        }
    }

    // MARK: Pieces

    private func finish(_ answered: () -> Void) {
        withAnimation(reduceMotion ? nil : .snappy) { answered() }
        if !asksWishlist && !asksPockets { dismiss() }
    }

    private func question(_ cardId: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            CardImageView(card: card(cardId), quality: "low").frame(width: 64).accessibilityHidden(true)
            Text(text)
        }
    }

    private func tick(_ on: Bool, _ cardId: String, detail: String, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                CardImageView(card: card(cardId), quality: "low").frame(width: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name(cardId))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name(cardId)), \(detail)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func card(_ id: String) -> CardRecord? { try? store.card(id: id) }
    private func name(_ id: String) -> String { card(id)?.name ?? id }
    private func number(_ id: String) -> String { card(id).map { "#\($0.number)" } ?? "" }

    /// "Binder A, page 3, column 1, row 2".
    private func describe(_ spot: AddedCardQuestions.Spot) -> String {
        guard let place = places.first(where: { $0.id == spot.placeId }) else { return "" }
        return "\(place.name), \(place.spot(spot.index))"
    }
}
