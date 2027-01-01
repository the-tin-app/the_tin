import XCTest
@testable import TheTin

/// Adding many cards of a set at once: what goes in, where, and that one Undo takes it all back.
@MainActor
final class AddManyTests: XCTestCase {
    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!
    private let t0 = Date(timeIntervalSince1970: 0)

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
    private func cards() throws -> [CardRecord] { try store.cards(inSet: "swsh7") }

    private func copy(_ id: String, _ card: String, qty: Int = 1, variant: CardVariant = .regular) -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: "", qty: qty, condition: "NM", grade: nil, pricePaid: nil,
                        acquiredAt: nil, acquiredFrom: nil, addedAt: t0, variant: variant.rawValue)
    }

    func testMissingIsWhatIsOnScreenAndNotOwned() throws {
        XCTAssertEqual(AddMany.missing(try cards(), owned: ["swsh7-94", "sv1-25"]), ["swsh7-12", "swsh7-215", "swsh7-TG20"])
        XCTAssertTrue(AddMany.missing([], owned: []).isEmpty)
    }

    func testThePrintingIsTheRaritysUnlessTheCardWasNeverSoldInIt() throws {
        func card(_ rarity: String) -> CardRecord {
            CardRecord(id: "x", setId: "s", number: "1", name: "X", hp: nil, types: [], rarity: rarity,
                       artist: nil, imageBase: nil, imageUrl: nil, tcgplayerId: nil)
        }
        XCTAssertEqual(AddMany.printing(of: card("Rare Holo"), catalog: []), .holo)
        XCTAssertEqual(AddMany.printing(of: card("Rare Holo"), catalog: [VariantPrice(printing: CardVariant.reverseHolo.rawValue, usd: 1)]), .reverseHolo)
        XCTAssertEqual(AddMany.printing(of: card("Common"), catalog: []), .regular)
    }

    func testAnIdenticalPlainCopyIsCountedUpAndAnotherPrintingIsItsOwnRow() {
        let have = [copy("1", "a", qty: 2), copy("2", "b", variant: .holo), copy("3", "c")]
        var ids = ["new 1", "new 2", "new 3"][...]
        let plan = AddMany.plan([("a", .regular), ("b", .regular), ("d", .holo)], condition: .nm, groupId: "", place: nil,
                                entries: have, now: t0, newId: { ids.removeFirst() })
        XCTAssertEqual(plan.changed.map(\.cardId), ["a", "b", "d"])
        XCTAssertEqual(plan.changed[0].id, "1")
        XCTAssertEqual(plan.changed[0].qty, 3)
        XCTAssertEqual(plan.minted, ["new 2", "new 3"])
        XCTAssertEqual(plan.originals, [have[0]])
    }

    func testOneWriteOneUndoAndTheSetFillsUp() async throws {
        try await repo.addEntry(copy("1", "swsh7-94", variant: AddMany.printing(
            of: try XCTUnwrap(store.card(id: "swsh7-94")), catalog: try store.variantPrices(cardId: "swsh7-94"))))
        await settle()
        var told: [AcquiredCopy] = []
        model.onAcquired = { told.append($0) }

        let ok = await model.addMany(try cards(), condition: .lp, to: .tin, store: store)
        await settle()
        XCTAssertTrue(ok)
        XCTAssertEqual(GroupStats.setCompletion(entries: model.entries, setCards: try cards(), setTotal: 4).owned, 4)
        XCTAssertEqual(model.entries.cardCount, 5, "a Lightly Played copy beside the Near Mint one")
        XCTAssertEqual(model.undoable?.message, "Added 4 cards to your tin")
        XCTAssertEqual(Set(told.map(\.cardId)), Set(try cards().map(\.id)))
        XCTAssertTrue(told.allSatisfy { $0.count == 1 && $0.undo == model.undoable?.id })

        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.entries, [copy("1", "swsh7-94", variant: try XCTUnwrap(model.entries.first?.variantValue))])
    }

    func testADividersHomePlaceAppliesAndASmartDividerTakesNone() async throws {
        let place = await model.createPlace(name: "Binder 1", kind: .binder, shape: nil)
        let id = await model.createGroup(name: "Trades")
        await settle()
        var group = try XCTUnwrap(model.groups.first { $0.id == id })
        group.defaultPlaceId = try XCTUnwrap(place).id
        await model.saveGroup(group)
        let smart = await model.createSmartGroup(name: "Over $50", rule: DividerRule(minValueUsd: 50))
        await settle()

        await model.addMany([try cards()[0]], condition: .nm, to: .group(id), store: store)
        await settle()
        XCTAssertEqual(model.entries.map(\.groupId), [id])
        XCTAssertEqual(model.entries.first?.place, PlaceRef(placeId: try XCTUnwrap(place).id))
        XCTAssertEqual(model.undoable?.message, "Added 1 card to Trades")

        await model.addMany([try cards()[1]], condition: .nm, to: .group(smart), store: store)
        await settle()
        XCTAssertEqual(Set(model.entries.map(\.groupId)), [id, ""])
    }

    func testANewDividerIsMadeOnceForAllOfThem() async throws {
        await model.addMany(try cards(), condition: .nm, to: .newGroup("Evolving Skies"), store: store)
        await settle()
        XCTAssertEqual(model.groups.map(\.name), ["Evolving Skies"])
        XCTAssertEqual(Set(model.entries.map(\.groupId)), [model.groups[0].id])
    }

    func testAFullDeckBoxTakesNoneAndSaysWhy() async throws {
        let deck = await model.createDeck(name: "Mew", box: DeckBox())
        var filler = copy("f", "sv1-25", qty: 58)
        filler.groupId = deck
        try await repo.addEntry(filler)
        await settle()
        let ok = await model.addMany(try cards(), condition: .nm, to: .group(deck), store: store)
        await settle()
        XCTAssertFalse(ok)
        XCTAssertEqual(model.entries.cardCount, 58)
        XCTAssertEqual(model.writeError?.message, "Mew has room for 2 more, and this is 4. A deck is 60 cards.")
    }

    /// The questions about the wishlist and planned pockets wait for the Undo, and an Undo drops them.
    func testAnUndoneAddIsNotAskedAbout() {
        let undo = UUID()
        let added = AddedCards()
        added.add(AcquiredCopy(entryId: "1", cardId: "a", count: 1))
        added.add(AcquiredCopy(entryId: "2", cardId: "b", count: 1, undo: undo))
        added.forget(undo: undo)
        XCTAssertEqual(added.take().map(\.cardId), ["a"])
    }
}
