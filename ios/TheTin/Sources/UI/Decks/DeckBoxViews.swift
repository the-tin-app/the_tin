import SwiftUI

/// Route to a deck box's list ("what goes in it, and what's missing").
struct DeckListRoute: Hashable { let deckId: String }

/// The deck boxes on the tin's own screen, side by side, with "New" beside the title.
///
/// Buttons, not links, so the tin can remember which one was tapped (`TinZoom`).
struct DeckBoxRow: View {
    let model: CollectionModel
    let store: CatalogStore
    let open: (String) -> Void
    let new: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 108

    var body: some View {
        let decks = model.decks
        let ids = decks.compactMap { $0.deck?.cover }
        let covers = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 8) {
            TinSectionTitle(title: "Deck boxes") { TinNewButton(name: "New deck box", action: new) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(decks) { deck in
                        Button { open(deck.id) } label: {
                            VStack(spacing: 4) {
                                DeckBoxFront(name: deck.name, deckId: deck.id, box: deck.deck,
                                             cover: deck.deck?.cover.flatMap { covers[$0] }, count: count(deck))
                                Text("\(count(deck)) of \(Deck.size)")
                                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .frame(width: min(width, 180))
                        }
                        .buttonStyle(.plain)
                        .tinZoomSource(.divider(deck.id))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(deck.name), deck box, \(count(deck)) of \(Deck.size) cards")
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
        }
    }

    private func count(_ deck: CardGroup) -> Int { Deck.count(in: deck.id, entries: model.entries) }
}

/// What a divider's screen adds when the divider is a deck box. Several rows, for a List section
/// or the grid's stack.
struct DeckSummaryRows: View {
    let model: CollectionModel
    let store: CatalogStore
    let deck: CardGroup
    @Binding var screen: DeckScreen

    var body: some View {
        let entries = model.entries(in: deck.id)
        let count = entries.cardCount
        let cards = Dictionary(((try? store.cards(ids: Array(Set(entries.map(\.cardId))))) ?? []).map { ($0.id, $0) },
                               uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count) of \(Deck.size) cards").font(.headline).monospacedDigit()
            if count > 0 {
                Text(Deck.breakdown(entries.map { (cards[$0.cardId], $0.qty) }))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if count > Deck.size {
                Text("\(count - Deck.size) over. A deck is \(Deck.size) cards.")
                    .font(.caption).foregroundStyle(Color.statusCaution)
            }
        }
        .accessibilityElement(children: .combine)

        Button { screen.sheet = .add } label: { Label("Add cards from your tin", systemImage: "plus") }
        NavigationLink(value: DeckListRoute(deckId: deck.id)) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Deck list", systemImage: "list.bullet.rectangle")
                Text(listCaption).font(.caption).foregroundStyle(.secondary)
            }
        }
        Button { screen.sheet = .edit } label: { Label("Name and front…", systemImage: "pencil") }
        Button(role: .destructive) { screen.confirmingDisband = true } label: {
            Label("Disband deck…", systemImage: "rectangle.stack.badge.minus")
        }
    }

    private var listCaption: String {
        guard let list = deck.deck?.list, !list.isEmpty else { return "Plan the deck, with cards you don't have yet" }
        let status = model.deckStatus(deck, store: store)
        return [DeckText.standing(status), DeckText.energyNote(status)].compactMap { $0 }.joined(separator: "\n")
    }
}

/// The sentence for where a deck list stands, said the same way on every screen.
enum DeckText {
    /// "45 of 60 here · 9 more in your tin · 2 in other deck boxes · 4 to get"
    static func standing(_ s: DeckStatus) -> String {
        guard s.wanted > 0 else { return "No list yet" }
        var parts = ["\(s.here) of \(s.wanted) here"]
        if s.free > 0 { parts.append("\(s.free) more in your tin") }
        if s.elsewhere > 0 { parts.append("\(s.elsewhere) in other deck boxes") }
        if s.missing > 0 { parts.append("\(s.missing) to get") }
        return parts.joined(separator: " · ")
    }

    /// Said wherever the numbers are, while the list asks for basic energy that isn't logged.
    static func energyNote(_ s: DeckStatus) -> String? {
        s.notCounted > 0 ? "Basic energy isn't counted unless you log it." : nil
    }

    static func cards(_ n: Int) -> String { "\(n) \(n == 1 ? "card" : "cards")" }
}

/// What a deck box's screen is presenting.
struct DeckScreen {
    enum Sheet: String, Identifiable {
        case add, edit
        var id: String { rawValue }
    }
    var sheet: Sheet?
    var confirmingDisband = false
    /// The starting sort has been set; coming back to the screen mustn't undo the owner's pick.
    var sorted = false
}

/// The presentations behind `DeckSummaryRows`, attached to the screen's root: a sheet hung off a
/// List row goes when the row scrolls away.
struct DeckScreenSheets: ViewModifier {
    let model: CollectionModel
    let store: CatalogStore
    let deck: CardGroup?
    @Binding var screen: DeckScreen
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .sheet(item: $screen.sheet) { sheet in
                if let deck {
                    switch sheet {
                    case .add: DeckAddSheet(model: model, store: store, deck: deck)
                    case .edit: DeckEditSheet(model: model, store: store, deck: deck)
                    }
                }
            }
            .alert("Disband “\(deck?.name ?? "")”?", isPresented: $screen.confirmingDisband) {
                Button("Disband", role: .destructive) {
                    guard let deck else { return }
                    dismiss()   // this screen is the deck's, and the deck is about to be gone
                    Task { await model.disbandDeck(deck) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(disbandMessage)
            }
    }

    private var disbandMessage: String {
        guard let deck else { return "" }
        let n = model.entries(in: deck.id).cardCount
        let cards = n == 0 ? "The box is empty." : "\(DeckText.cards(n)) \(n == 1 ? "goes" : "go") back to No divider, ready for another deck."
        return cards + (deck.deck?.list == nil ? "" : " Its deck list goes with the box.")
    }
}

/// A deck opened from a link. Split out of `MainTabView.body`, whose chain is at the type
/// checker's limit already.
struct SharedDeckSheet: ViewModifier {
    @Bindable var app: AppModel
    let collection: CollectionModel
    let store: CatalogStore

    func body(content: Content) -> some View {
        content.sheet(item: $app.sharedDeck) { shared in
            DeckEditSheet(model: collection, store: store, deck: nil, shared: shared)
        }
    }
}
