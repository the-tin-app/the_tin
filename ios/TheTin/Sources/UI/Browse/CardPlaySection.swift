import SwiftUI

/// What the card does in play: abilities, attacks with their cost and damage, a Trainer's rules,
/// weakness, resistance and retreat (#197). The catalog has always carried these; until now they
/// only showed when a card's picture was missing (`CardFactSheet`).
struct CardPlaySection: View {
    let card: CardRecord

    var body: some View {
        if CardFacts.hasPlayText(card) {
            VStack(alignment: .leading, spacing: 10) {
                Text("On the card").font(.headline)
                ForEach(Array((card.detail?.abilities ?? []).enumerated()), id: \.offset) { _, ability in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(ability.type ?? "Ability")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary.opacity(0.4), in: Capsule())
                            Text(ability.name).font(.subheadline.weight(.semibold))
                        }
                        effect(ability.effect)
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(Array(card.attacks.enumerated()), id: \.offset) { _, attack in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            HStack(spacing: 2) {
                                ForEach(Array(attack.cost.enumerated()), id: \.offset) { _, type in EnergyChip(type: type) }
                            }
                            Text(attack.name).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 4)
                            if let damage = attack.damage, !damage.isEmpty {
                                Text(damage).font(.subheadline.weight(.semibold)).monospacedDigit().layoutPriority(1)
                            }
                        }
                        effect(attack.effect)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(attack))
                }
                // A Trainer's or special Energy's rules.
                effect(card.detail?.effect)
                let combat = CardFacts.combat(card)
                if !combat.isEmpty {
                    Text(combat.map { "\($0.label) \($0.value)" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func effect(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func spoken(_ a: Attack) -> String {
        var parts = [a.name]
        if let d = a.damage, !d.isEmpty { parts.append("\(d) damage") }
        if !a.cost.isEmpty { parts.append("costs \(a.cost.joined(separator: ", "))") }
        if let e = a.effect, !e.isEmpty { parts.append(e) }
        return parts.joined(separator: ". ")
    }
}

/// "Other Abra cards": the ones with moves this card doesn't have, each naming those moves (#197).
struct OtherPrintsSection: View {
    let pokemon: PokemonRecord
    let prints: [OtherPrint]
    let store: CatalogStore
    let collection: CollectionModel?
    let wants: WantsModel?

    /// Enough to see what else there is; "See all" has the rest.
    private static let limit = 12

    var body: some View {
        let owned = Set((collection?.entries ?? []).map(\.cardId))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Other \(pokemon.name) cards").font(.headline)
                Spacer()
                // Pushed by destination for the reason `evolutionChip` gives.
                NavigationLink("See all") {
                    SpeciesPage(mon: pokemon, store: store, collection: collection, wants: wants)
                }
                .font(.subheadline)
                .accessibilityLabel("See every \(pokemon.name) card")
            }
            Text("With moves this one doesn't have").font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(prints.prefix(Self.limit)) { print in
                        CardPageLink(key: print.card.id) {
                            CardDetailView(model: CardDetailModel(store: store, card: print.card,
                                                                  history: CatalogPriceHistory(store: store)),
                                           store: store, collection: collection, wants: wants)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                CardImageView(card: print.card, quality: "low")
                                    .growsIntoCardPage()
                                    .overlay(alignment: .topTrailing) {
                                        CardBadges(owned: owned.contains(print.card.id),
                                                   wanted: wants?.isWanted(print.card.id) == true)
                                    }
                                ForEach(print.newMoves, id: \.self) { move in
                                    Text(move).font(.caption).lineLimit(2)
                                }
                            }
                            .frame(width: 104)
                            .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(print.card.name), \(print.newMoves.joined(separator: ", "))")
                    }
                }
            }
        }
    }
}

/// "Add to…" on a card's screen: your tin, a deck box or the wishlist, from one place (#197). It
/// says whether you own the card first — the section above it lists the copies when you do.
struct CardAddRow: View {
    let card: CardRecord
    let store: CatalogStore
    let collection: CollectionModel
    let wants: WantsModel?
    let owned: Bool
    /// Opens the card's own save sheet, which already belongs to the screen.
    let addToTin: () -> Void
    @State private var choosingDeck = false

    var body: some View {
        HStack {
            if !owned {
                Label("Not in your tin", systemImage: "circle.dashed")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button(action: addToTin) { Label("Your tin…", systemImage: "square.stack.3d.up") }
                Button { choosingDeck = true } label: {
                    Label("A deck box…", systemImage: "rectangle.portrait.on.rectangle.portrait")
                }
                if let wants {
                    Button { wants.toggle(card.id) } label: {
                        Label(wants.isWanted(card.id) ? "Remove from Wishlist" : "Wishlist",
                              systemImage: wants.isWanted(card.id) ? "heart.slash" : "heart")
                    }
                }
            } label: {
                Label("Add to…", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        // Here, not on the screen's root, which already stacks several (see `ownedSection`).
        .sheet(isPresented: $choosingDeck) {
            DeckPickerSheet(model: collection, store: store, card: card)
        }
    }
}
