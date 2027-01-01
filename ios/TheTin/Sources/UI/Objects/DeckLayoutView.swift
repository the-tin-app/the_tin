import SwiftUI

/// A deck box, open: the box, what the deck is and what it still needs, then the deck laid out by
/// kind, copies of a card stacked in one pile. The cards slide out of the box as it opens.
struct DeckLayoutView<Actions: View>: View {
    let model: CollectionModel
    let store: CatalogStore
    let deck: CardGroup
    /// The box's copies, in the order and with the filter the screen has set.
    let entries: [CollectionEntry]
    /// A filter hides part of the deck, so what's missing isn't shown either.
    let isFiltered: Bool
    let isOpen: Bool
    /// Tapping a card edits it instead of opening it.
    let editsOnTap: Bool
    @Binding var screen: DeckScreen
    let edit: (CollectionEntry) -> Void
    /// The long-press menu of one copy.
    @ViewBuilder let actions: (CollectionEntry) -> Actions

    @Environment(\.hidesPrices) private var hidesPrices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var pile: CGFloat = 54
    /// Worked out when the tin or the list changes, not on every redraw: it looks up every card you own.
    @State private var status = DeckStatus()

    private struct StatusKey: Equatable {
        let list: [DeckLine]?
        let entries: [CollectionEntry]
    }

    private static var space: String { "deck" }

    var body: some View {
        let piles = DeckPile.of(entries, list: isFiltered ? [] : status.lines)
        let cards = Dictionary(((try? store.cards(ids: piles.map(\.cardId))) ?? []).map { ($0.id, $0) },
                               uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 18) {
            header(status)
            ForEach(Deck.Kind.allCases) { kind in
                let mine = piles.filter { Deck.kind(cards[$0.cardId]) == kind }
                if !mine.isEmpty { section(kind, mine, cards) }
            }
        }
        .coordinateSpace(.named(Self.space))
        .onChange(of: StatusKey(list: deck.deck?.list, entries: model.entries), initial: true) {
            status = model.deckStatus(deck, store: store)
        }
    }

    // MARK: The box and what it says

    private func header(_ status: DeckStatus) -> some View {
        let count = model.entries(in: deck.id).cardCount
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 18))
        return layout {
            DeckBoxFront(name: deck.name, deckId: deck.id, box: deck.deck,
                         cover: deck.deck?.cover.flatMap { try? store.card(id: $0) },
                         count: count, lid: isOpen || reduceMotion ? 1 : 0)
                .frame(width: 96)
                .padding(.top, 22)   // room for the lid
            VStack(alignment: .leading, spacing: 5) {
                Text(deck.name)
                    .font(.system(.title, design: .serif).italic().weight(.semibold))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text("\(count) of \(Deck.size) cards").font(.headline).monospacedDigit()
                if count > Deck.size {
                    Text("\(count - Deck.size) over. A deck is \(Deck.size) cards.")
                        .font(.footnote).foregroundStyle(Color.statusCaution)
                }
                if let needs = needs(status) { Text(needs).font(.footnote).foregroundStyle(.secondary) }
                if let note = DeckText.energyNote(status) { Text(note).font(.footnote).foregroundStyle(.secondary) }
                if !hidesPrices, count > 0 { worth }
                if status.free > 0 {
                    Button { Task { await model.putInDeck(status.freePicks, deck: deck) } } label: {
                        Text("Put in the \(status.free) you have")
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                }
                buttons
            }
        }
    }

    /// "10 more in your tin, 7 to get", or nothing for a deck with no list, or a finished one.
    private func needs(_ s: DeckStatus) -> String? {
        var parts: [String] = []
        if s.free > 0 { parts.append("\(s.free) more in your tin") }
        if s.elsewhere > 0 { parts.append("\(s.elsewhere) in other deck boxes") }
        if s.missing > 0 { parts.append("\(s.missing) to get") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var worth: some View {
        let value = model.groupValue(deck.id).total
        return NavigationLink(value: PortfolioRoute(groupId: deck.id)) {
            HStack(spacing: 4) {
                Text("Worth \(MoneyContext.current.text(value, fraction: 0))").monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }
            .font(.footnote)
        }
        .accessibilityHint("Shows value over time")
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttonSet }
            VStack(alignment: .leading, spacing: 8) { buttonSet }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .padding(.top, 2)
    }

    @ViewBuilder private var buttonSet: some View {
        Button("Add cards") { screen.sheet = .add }
        NavigationLink(value: DeckListRoute(deckId: deck.id)) { Text("Deck list") }
        Menu {
            Button { screen.sheet = .edit } label: { Label("Name and front…", systemImage: "pencil") }
            Button(role: .destructive) { screen.confirmingDisband = true } label: {
                Label("Disband deck…", systemImage: "rectangle.stack.badge.minus")
            }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More for this deck")
    }

    // MARK: The cards

    private func section(_ kind: Deck.Kind, _ piles: [DeckPile], _ cards: [String: CardRecord]) -> some View {
        let here = piles.reduce(0) { $0 + $1.here }, want = piles.reduce(0) { $0 + $1.want }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kind.rawValue).font(.headline)
                Text(here == want ? "\(here)" : "\(here) of \(want)")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(pile, 110)), spacing: 10, alignment: .top)],
                      alignment: .leading, spacing: 14) {
                ForEach(Array(piles.enumerated()), id: \.element.id) { i, pile in
                    slot(pile, card: cards[pile.cardId])
                        // A card you still need isn't in the box, so it only fades in.
                        .outOfTheBox(isOpen: isOpen, moves: pile.here > 0 && !reduceMotion, index: i, space: Self.space,
                                     reduceMotion: reduceMotion)
                }
            }
        }
    }

    @ViewBuilder private func slot(_ pile: DeckPile, card: CardRecord?) -> some View {
        let copies = entries.filter { $0.cardId == pile.cardId }
        let view = DeckPileView(pile: pile, card: card)
        Group {
            if editsOnTap, let first = copies.first {
                Button { edit(first) } label: { view }.accessibilityHint("Edit this entry")
            } else {
                CardLink(pile.cardId, highlight: copies.first.flatMap { CardHighlight(entry: $0) }) { view }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if copies.count == 1, let only = copies.first {
                actions(only)
            } else {
                // Rows that differ by printing or condition each keep their own actions.
                ForEach(copies) { copy in
                    Menu(CollectionEntryRow.details(copy)) {
                        actions(copy)
                    }
                }
            }
        }
    }
}

/// Copies of one card, stacked so each one's top edge shows, with how many there are. Faded when none
/// is in the box yet.
private struct DeckPileView: View {
    let pile: DeckPile
    let card: CardRecord?

    var body: some View {
        let shown = max(1, min(4, pile.here))
        CardImageView(card: card, quality: "low")
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.2), lineWidth: 0.5) }
            .growsIntoCardPage()
            .padding(.top, CGFloat(shown - 1) * 5)
            .background(alignment: .top) {
                ForEach(0..<(shown - 1), id: \.self) { i in
                    CardImageView(card: card, quality: "low")
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.3), lineWidth: 0.5) }
                        .offset(y: CGFloat(i) * 5)
                }
            }
            .opacity(pile.here == 0 ? 0.35 : 1)
            .overlay {
                if pile.here == 0 {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4]))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(pile.badge)
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.primary, in: Capsule())
                    .offset(x: 3, y: 3)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
    }

    private var spoken: String {
        let name = card?.name ?? pile.cardId
        if pile.here == 0 { return "\(name), \(pile.want) not in the box yet" }
        return pile.isComplete ? "\(name), \(pile.here)" : "\(name), \(pile.here) of \(pile.want) in the box"
    }
}

private extension View {
    /// Starts inside the box in the corner and slides out to its own place, one after another.
    func outOfTheBox(isOpen: Bool, moves: Bool, index: Int, space: String, reduceMotion: Bool) -> some View {
        geometryGroup()
        .visualEffect { content, proxy in
            let inBox = !isOpen && moves
            let frame = proxy.frame(in: .named(space))
            return content
                .scaleEffect(inBox ? 0.7 : 1)
                .offset(x: inBox ? 48 - frame.midX : 0, y: inBox ? 70 - frame.midY : 0)
        }
        .opacity(isOpen ? 1 : 0)
        .animation(ObjectMotion.staggered(index, opening: isOpen, reduceMotion: reduceMotion), value: isOpen)
    }
}
