import Foundation

// Adding many cards of a set in one go, from the set's page. Picking is the view's
// (`SetDetailView`); what goes in the tin is worked out here, where a test can reach it.

enum AddMany {
    /// The picks "Select all missing" adds: every card on screen you don't own yet.
    static func missing(_ shown: [CardRecord], owned: Set<String>) -> Set<String> {
        Set(shown.map(\.id)).subtracting(owned)
    }

    /// The printing a card starts with when nobody is asked: the rarity's usual one, or the first the
    /// card is sold in when it was never sold in that. Same rule as the add form and the scan tray.
    static func printing(of card: CardRecord, catalog: [VariantPrice]) -> CardVariant {
        let usual = CardVariant.defaultFor(rarity: card.rarity)
        let offered = EntryFormView.offeredVariants(catalog: catalog)
        return offered.contains(usual) ? usual : offered.first ?? usual
    }

    /// One new copy of each card, as one change. A card already there as an identical plain copy
    /// gets its count raised instead of a second row, as every other way in does
    /// (`CollectionEntry.isSameCopy`).
    static func plan(_ cards: [(cardId: String, variant: CardVariant)], condition: CardCondition,
                     groupId: String, place: PlaceRef?, entries: [CollectionEntry], now: Date = Date(),
                     newId: () -> String = { UUID().uuidString }) -> FilingResult {
        let ids = Set(cards.map(\.cardId))
        let owned = Dictionary(grouping: entries.filter { ids.contains($0.cardId) }, by: \.cardId)
        var result = FilingResult()
        for card in cards {
            var entry = CollectionEntry(id: newId(), cardId: card.cardId, groupId: groupId, qty: 1,
                                        condition: condition.rawValue, grade: nil, pricePaid: nil,
                                        acquiredAt: nil, acquiredFrom: nil, addedAt: now,
                                        variant: card.variant.rawValue)
            entry.place = place
            if let twin = (owned[card.cardId] ?? []).first(where: { $0.isSameCopy(as: entry) }) {
                var more = twin
                more.qty += 1
                result.write(more, was: twin)
            } else {
                result.write(entry, was: nil)
            }
        }
        return result
    }

    /// "Added 12 cards to Trades", for the toast that offers Undo.
    static func message(count: Int, to divider: String?) -> String {
        "Added \(count) \(count == 1 ? "card" : "cards") to \(divider ?? "your tin")"
    }
}

extension CollectionModel {
    /// Put one copy of each card in the tin: one write, one Undo. Returns false when nothing was
    /// added, with the reason already on screen (`writeError`).
    @discardableResult
    func addMany(_ cards: [CardRecord], condition: CardCondition, to destination: RouteDestination,
                 store: CatalogStore) async -> Bool {
        guard !cards.isEmpty else { return true }
        var groupId = ""
        var divider: String?
        switch destination {
        case .tin: break
        // The rules every other way in follows: nothing is filed behind a smart divider, which picks
        // its own members, and a deck box stops at 60.
        case .group(let id):
            if let full = deckFullMessage(adding: cards.count, to: id) {
                writeError = WriteError(message: full)
                return false
            }
            if let group = fileableGroups.first(where: { $0.id == id }) { groupId = id; divider = group.name }
        case .newGroup(let name):
            groupId = await createGroup(name: name)
            guard !groupId.isEmpty else { return false }
            divider = name
        }
        let catalog = (try? store.variantPrices(cardIds: cards.map(\.id))) ?? [:]
        let plan = AddMany.plan(cards.map { ($0.id, AddMany.printing(of: $0, catalog: catalog[$0.id] ?? [])) },
                                condition: condition, groupId: groupId, place: homePlace(behind: groupId),
                                entries: entries)
        guard await applyFiling(plan, message: AddMany.message(count: cards.count, to: divider)) else { return false }
        let undo = undoable?.id
        for row in plan.changed {
            onAcquired?(AcquiredCopy(entryId: row.id, cardId: row.cardId, count: 1, undo: undo))
        }
        return true
    }
}
