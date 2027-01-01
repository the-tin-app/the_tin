import XCTest
@testable import TheTin

/// Deck boxes through the real model, the file, the backup, sync and links.
@MainActor
final class DeckModelTests: XCTestCase {
    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "hasCards")
        try store?.close()
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    private func add(_ id: String, _ cardId: String = "sv1-25", qty: Int, group: String = "") async throws {
        try await repo.addEntry(CollectionEntry(id: id, cardId: cardId, groupId: group, qty: qty, condition: "NM", grade: nil,
                                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0)))
        await settle()
    }

    private func makeDeck(_ name: String = "Mew", list: [DeckLine]? = nil) async throws -> CardGroup {
        let id = await model.createDeck(name: name, box: DeckBox(list: list))
        await settle()
        return try XCTUnwrap(model.decks.first { $0.id == id })
    }

    func testADeckIsItsOwnRowAndNotADivider() async throws {
        await model.createGroup(name: "Trades")
        let deck = try await makeDeck()
        XCTAssertEqual(model.decks.map(\.id), [deck.id])
        XCTAssertEqual(model.dividers.map(\.name), ["Trades"])
        XCTAssertTrue(model.fileableGroups.contains { $0.id == deck.id }, "cards can still be moved to it from any list")
    }

    /// Move up and Move down step over a deck box, which isn't in the list they're offered on.
    func testADividerMovesOnePlaceAmongTheDividers() async throws {
        await model.createGroup(name: "Trades")
        let deck = try await makeDeck()
        await model.createGroup(name: "Chase")
        await settle()
        let trades = try XCTUnwrap(model.dividers.first), chase = try XCTUnwrap(model.dividers.last)
        XCTAssertFalse(model.canMoveDivider(trades, .up))
        XCTAssertFalse(model.canMoveDivider(chase, .down))

        await model.moveDivider(chase, .up)
        await settle()
        XCTAssertEqual(model.dividers.map(\.name), ["Chase", "Trades"])
        XCTAssertEqual(model.decks.map(\.id), [deck.id])

        await model.moveDivider(chase, .up)
        await settle()
        XCTAssertEqual(model.dividers.map(\.name), ["Chase", "Trades"], "already first")
    }

    func testAnImaginaryDeckFillsFromTheTinAndUndoes() async throws {
        try await add("p", qty: 3)
        let deck = try await makeDeck(list: [DeckLine(cardId: "sv1-25", qty: 2), DeckLine(cardId: "sv1-1", qty: 1)])
        var s = model.deckStatus(deck, store: store)
        XCTAssertEqual([s.here, s.free, s.missing], [0, 2, 1])

        let ok = await model.putInDeck(s.freePicks, deck: deck)
        await settle()
        XCTAssertTrue(ok)
        s = model.deckStatus(deck, store: store)
        XCTAssertEqual([s.here, s.free, s.missing], [2, 0, 1])
        XCTAssertEqual(model.entries.cardCount, 3, "no copy made or lost")

        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.entries.map(\.qty), [3])
        XCTAssertEqual(model.entries(in: deck.id).count, 0)
    }

    func testABoxedCopyIsNotFreeForAnotherBox() async throws {
        let one = try await makeDeck("One"), two = try await makeDeck("Two", list: [DeckLine(cardId: "sv1-25", qty: 1)])
        try await add("p", qty: 1, group: one.id)
        XCTAssertTrue(model.freeCopies(of: "sv1-25").isEmpty)
        let line = try XCTUnwrap(model.deckStatus(two, store: store).lines.first)
        XCTAssertEqual(line.freeCount, 0)
        XCTAssertEqual(line.elsewhere[one.id]?.count, 1)
        XCTAssertEqual(line.missing, 0, "you own it; it's just in the other box")
        // Moving it over empties the first box: one copy is in one place.
        await model.putInDeck(line.elsewhere[one.id]!, deck: two)
        await settle()
        XCTAssertEqual(model.entries(in: one.id).count, 0)
        XCTAssertEqual(model.entries(in: two.id).cardCount, 1)
    }

    func testABoxStopsAtSixty() async throws {
        let deck = try await makeDeck()
        try await add("a", qty: 55, group: deck.id)
        try await add("b", "sv1-1", qty: 10)
        let ok = await model.putInDeck([.init(entryId: "b", qty: 10)], deck: deck)
        await settle()
        XCTAssertTrue(ok)
        XCTAssertEqual(model.entries(in: deck.id).cardCount, 60, "as many as fit")
        XCTAssertEqual(model.entries.first { $0.id == "b" }?.qty, 5)

        await model.moveEntries(ids: ["b"], toGroup: deck.id)
        await settle()
        XCTAssertNotNil(model.writeError, "Move to… says the box is full")
        XCTAssertEqual(model.entries(in: deck.id).cardCount, 60)
    }

    func testDisbandingSendsCardsBackAndUndoRestoresTheBox() async throws {
        let deck = try await makeDeck(list: [DeckLine(cardId: "sv1-25", qty: 2)])
        try await add("loose", qty: 1)
        try await add("boxed", qty: 2, group: deck.id)
        await model.disbandDeck(deck)
        await settle()
        XCTAssertTrue(model.decks.isEmpty)
        XCTAssertEqual(model.entries.map(\.qty), [3], "identical copies join back up")
        XCTAssertEqual(model.ungroupedEntries.count, 1)

        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.decks.first?.deck?.list, [DeckLine(cardId: "sv1-25", qty: 2)])
        XCTAssertEqual(model.entries(in: deck.id).cardCount, 2)
        XCTAssertEqual(model.ungroupedEntries.cardCount, 1)
    }

    // MARK: On disk, in a backup, in sync

    func testATinWithNoDeckBoxesWritesTheSameBytesAsBefore() throws {
        let g = CardGroup(id: "g", name: "Trades", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 0))
        let s = try XCTUnwrap(SyncCodec.string(g))
        XCTAssertFalse(s.contains("deck"))
    }

    func testABackupFrom108RestoresAndADeckSurvivesOne() throws {
        let old = """
        {"schemaVersion":5,"exportedAt":"2026-12-30T00:00:00Z","entries":[],"wanted":[],
         "groups":[{"id":"g","name":"Trades","sortOrder":0,"createdAt":"2026-12-01T00:00:00Z"}]}
        """
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(BackupSnapshot.self, from: Data(old.utf8))
        XCTAssertEqual(restored.groups.map(\.isDeck), [false])

        var g = restored.groups[0]
        g.deck = DeckBox(cover: "sv1-25", color: 3, list: [DeckLine(cardId: "sv1-25", qty: 4)])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let again = try decoder.decode(BackupSnapshot.self, from: encoder.encode(
            BackupSnapshot(exportedAt: Date(timeIntervalSince1970: 0), groups: [g], entries: [], wanted: [])))
        XCTAssertEqual(again.groups[0].deck, g.deck)
    }

    /// 1.0.8's divider: no `deck`.
    private struct Group108: Codable {
        var id: String, name: String, sortOrder: Int, createdAt: Date
        var rule: DividerRule?, defaultPlaceId: String?
    }

    func testAn108PhoneRenamingADeckKeepsItADeck() throws {
        let held = try XCTUnwrap(SyncCodec.string(CardGroup(id: "g", name: "Mew", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 0),
                                                            deck: DeckBox(list: [DeckLine(cardId: "sv1-25", qty: 4)]))))
        var seen = try XCTUnwrap(SyncCodec.value(Group108.self, held), "1.0.8 reads it as an ordinary divider")
        seen.name = "Mew box"
        let sent = SyncCodec.carryingUnknownFields(Group108.self, local: try XCTUnwrap(SyncCodec.string(seen)), held: held)
        let back = try XCTUnwrap(SyncCodec.value(CardGroup.self, sent))
        XCTAssertEqual(back.name, "Mew box")
        XCTAssertEqual(back.deck?.list, [DeckLine(cardId: "sv1-25", qty: 4)])
    }

    // MARK: Lists and links

    func testAPastedListIsFoundInTheCatalog() throws {
        // The fixture's set ids aren't real ones, so the codes can't match: name and number do.
        let r = try store.resolveDeckList(DeckListText.parse("2 Pikachu ZZZ 25\n1 rayquaza vmax\n1 Nobody"))
        XCTAssertEqual(r.lines.first { $0.qty == 1 }?.cardId, "swsh7-215", "case doesn't matter")
        XCTAssertEqual(r.lines.filter { $0.cardId.hasSuffix("25") }.map(\.qty), [2])
        XCTAssertEqual(r.unknown, ["1 Nobody"])
    }

    func testADeckLinkRoundTripsAndOthersAreUnchanged() throws {
        let lines = [DeckLine(cardId: "sv1-25", qty: 4), DeckLine(cardId: "sv1-1", qty: 2)]
        let url = try XCTUnwrap(DeckShare.link(name: "Mew", lines: lines, card: { try? self.store.card(id: $0) }, setName: { _ in "Set" }))
        let d = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
        let payload = try ShareList.decode(d)
        XCTAssertEqual(payload.k, .deck)
        let shared = SharedDeck(payload: payload)
        XCTAssertEqual(shared.name, "Mew")
        XCTAssertEqual(shared.lines, lines)

        let want = try ShareList.encodeRaw(ShareList.Payload(k: .want, i: []))
        XCTAssertEqual(want, try ShareList.encodeRaw(ShareList.Payload(k: .want, i: [], t: nil)))
        let json = try JSONEncoder().encode(ShareList.Payload(k: .want, i: []))
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("\"t\""), "a want link carries no title field")
    }

    func testALinkFromAnyoneIsClamped() {
        let p = ShareList.Payload(k: .deck, i: [.init(c: "a", q: 9999), .init(c: "a", q: -3), .init(c: "b")],
                                  t: String(repeating: "x", count: 500))
        let d = SharedDeck(payload: p)
        XCTAssertEqual(d.lines, [DeckLine(cardId: "a", qty: 61), DeckLine(cardId: "b", qty: 1)])
        XCTAssertEqual(d.name.count, SharedDeck.maxNameLength)
        XCTAssertEqual(SharedDeck(payload: .init(k: .deck, i: [])).name, "Shared deck")
    }

    func testABigDeckOfSinglesStillFitsOrSaysItDoesNot() throws {
        // 60 different cards with long names: either the whole deck is in the link or there is none.
        let card = CardRecord(id: "x", setId: "s", number: "123", name: "Team Rocket's Mewtwo ex", hp: 1, types: [], rarity: nil,
                              artist: nil, imageBase: nil, imageUrl: nil, tcgplayerId: nil)
        let lines = (0..<60).map { DeckLine(cardId: "sv10-\($0 * 37)", qty: 1) }
        if let url = DeckShare.link(name: "Singles", lines: lines, card: { _ in card }, setName: { _ in "Destined Rivals" }) {
            XCTAssertLessThanOrEqual(url.absoluteString.count, ShareList.maxURLLength)
            let d = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
            XCTAssertEqual(try ShareList.decode(d).i.count, 60)
        }
    }
}
