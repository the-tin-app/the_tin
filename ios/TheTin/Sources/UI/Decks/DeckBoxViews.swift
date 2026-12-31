import SwiftUI

/// Route to a deck box's list ("what goes in it, and what's missing").
struct DeckListRoute: Hashable { let deckId: String }

/// The front of a deck box: a card-shaped sleeve in one of the eight cover colours, with the
/// owner's card or symbol on it and the name on a label (#195's "card sized envelope").
struct DeckBoxFront: View {
    let name: String
    let color: Color
    let symbol: String?
    let cover: CardRecord?

    init(name: String, deckId: String, box: DeckBox?, cover: CardRecord?) {
        self.name = name
        self.color = Self.color(box, deckId: deckId)
        self.symbol = box?.symbol
        self.cover = cover
    }

    static func color(_ box: DeckBox?, deckId: String) -> Color {
        guard let i = box?.color, DividerPalette.colors.indices.contains(i) else { return DividerPalette.color(for: deckId) }
        return DividerPalette.colors[i]
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(color)
            .aspectRatio(0.717, contentMode: .fit)
            .overlay {
                VStack(spacing: 8) {
                    // Two lines at the most: the box keeps its shape and the name is read out whole.
                    Text(name)
                        .font(.system(.subheadline, design: .serif).italic().weight(.semibold))
                        .foregroundStyle(.black.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if let cover {
                        CardImageView(card: cover, quality: "low")
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.largeTitle)
                            .foregroundStyle(.black.opacity(0.55))
                            .frame(maxHeight: .infinity)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .padding(10)
            }
            .overlay(alignment: .top) {
                // The flap's edge, so it reads as a box and not a coloured card.
                Capsule().fill(.black.opacity(0.12)).frame(width: 36, height: 3).padding(.top, 4)
            }
            .accessibilityHidden(true)
    }
}

/// The deck boxes on the tin's own screen, side by side, with "New deck box" at the end.
///
/// Buttons, not links, so the tin can remember which one was tapped (`TinZoom`).
struct DeckBoxRow: View {
    let model: CollectionModel
    let store: CatalogStore
    let open: (String) -> Void
    let new: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 112

    var body: some View {
        let decks = model.decks
        let ids = decks.compactMap { $0.deck?.cover }
        let covers = Dictionary(((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 8) {
            Text("Deck boxes").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(decks) { deck in
                        Button { open(deck.id) } label: {
                            VStack(spacing: 4) {
                                DeckBoxFront(name: deck.name, deckId: deck.id, box: deck.deck,
                                             cover: deck.deck?.cover.flatMap { covers[$0] })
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
                    Button(action: new) {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                            .aspectRatio(0.717, contentMode: .fit)
                            .overlay { Image(systemName: "plus").font(.title3).foregroundStyle(.secondary) }
                            .contentShape(Rectangle())
                            .frame(width: min(width, 180))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New deck box")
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
        return DeckText.standing(model.deckStatus(deck, store: store))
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
