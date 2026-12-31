import Foundation

/// A deck opened from a shared link, on its way to becoming a deck box here.
struct SharedDeck: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var lines: [DeckLine]

    static let maxNameLength = 60

    init(payload: ShareList.Payload) {
        let title = (payload.t ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = title.isEmpty ? "Shared deck" : String(title.prefix(Self.maxNameLength))
        // A link is text anyone can write, so quantities are clamped rather than trusted.
        lines = Deck.merged(payload.i.map { DeckLine(cardId: $0.c, qty: min(max($0.q ?? 1, 1), Deck.size)) })
    }
}

enum DeckShare {
    /// The deck as a link that carries the whole list: nothing is uploaded (`ShareList`). nil when
    /// it can't all fit — half a deck list is worse than none, and the text version always works.
    static func link(name: String, lines: [DeckLine], card: (String) -> CardRecord?,
                     setName: (String) -> String?) -> URL? {
        let full = lines.map { l -> ShareList.Item in
            let c = card(l.cardId)
            return ShareList.Item(c: l.cardId, n: c?.name, s: c.flatMap { setName($0.setId) }, q: l.qty, u: c?.number)
        }
        // Set names go first if it's too long: the number and the name still say which card.
        let short = full.map { i in var i = i; i.s = nil; return i }
        for items in [full, short] {
            if let link = try? ShareList.link(kind: .deck, items: items, title: String(name.prefix(SharedDeck.maxNameLength))),
               link.included == items.count, !items.isEmpty { return link.url }
        }
        return nil
    }
}
