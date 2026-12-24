import Foundation

/// Trade match by link (ALERTS.md §3): put a friend's two shared lists — what they want and what
/// they'll trade — against your own tin, and see both halves of a trade at once:
///
/// - **They have, you want:** their trade list ∩ your wishlist.
/// - **You have, they want:** their want list ∩ cards you own (unsold), trade-marked copies first.
///
/// Everything happens on this phone, after the lists are decrypted here. The server sees nothing
/// new — no endpoint was added: a living link is fetched exactly as opening it already does, and a
/// snapshot link is decoded from its own URL. Nothing about the match is saved or sent.
enum TradeMatch {
    struct Give: Equatable {
        /// Their want-list line.
        var item: ShareList.Item
        /// Your copies of it, trade-marked first, then most recently added. Never sold ones.
        var copies: [CollectionEntry]
        var markedForTrade: Bool { copies.first?.isForTrade == true }
    }

    struct Result: Equatable {
        var theyHaveYouWant: [ShareList.Item] = []
        var youHaveTheyWant: [Give] = []
        var isEmpty: Bool { theyHaveYouWant.isEmpty && youHaveTheyWant.isEmpty }

        /// The trade a match implies: their matching trade lines as their side, and ONE copy of
        /// each card you can give as yours (the trade-marked one if any). The trade screen then
        /// prices both and the person adjusts — the match proposes, it doesn't decide.
        var proposedTheirs: ShareList.Payload { ShareList.Payload(k: .trade, i: theyHaveYouWant) }
        var proposedYours: [String] { youHaveTheyWant.compactMap { $0.copies.first?.id } }
    }

    /// Pure. `theirWants`/`theirTrades` are the payloads' items (either may be empty: one list
    /// alone still answers its half). Order follows their lists, which arrive most valuable first.
    static func compute(theirWants: [ShareList.Item], theirTrades: [ShareList.Item],
                        myEntries: [CollectionEntry], myWants: Set<String>) -> Result {
        var result = Result()
        var seen = Set<String>()
        for item in theirTrades where myWants.contains(item.c) && seen.insert("t" + item.c).inserted {
            result.theyHaveYouWant.append(item)
        }
        let owned = Dictionary(grouping: myEntries.filter { !$0.isSold }, by: \.cardId)
        for item in theirWants where seen.insert("w" + item.c).inserted {
            guard let copies = owned[item.c], !copies.isEmpty else { continue }
            let ordered = copies.sorted {
                ($0.isForTrade ? 0 : 1, -$0.addedAt.timeIntervalSince1970, $0.id)
                    < ($1.isForTrade ? 0 : 1, -$1.addedAt.timeIntervalSince1970, $1.id)
            }
            result.youHaveTheyWant.append(Give(item: item, copies: ordered))
        }
        return result
    }
}

/// A pasted share link → its list. Both kinds of link: a snapshot carries the list in `?d=`, a
/// living link is fetched (ciphertext only) and decrypted here with the key from its fragment.
enum SharedLinkResolver {
    enum Failure: Error, Equatable { case notALink, gone, unreadable }

    static func resolve(_ text: String,
                        fetch: (String) async throws -> Data? = { try await LiveShare.fetch(id: $0) })
        async throws -> ShareList.Payload {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.pathComponents.count >= 2, url.pathComponents[1] == "l" else {
            throw Failure.notALink
        }
        if let (id, key) = LiveShare.parse(url) {
            guard let blob = try await fetch(id) else { throw Failure.gone }
            do { return try LiveShare.openPayload(blob, id: id, key: key) } catch { throw Failure.unreadable }
        }
        guard url.pathComponents.count == 2,
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "d" })?.value else { throw Failure.notALink }
        do { return try ShareList.decode(d) } catch { throw Failure.unreadable }
    }
}
