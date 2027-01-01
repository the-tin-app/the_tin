import XCTest
@testable import TheTin

/// A display case as one page of rows and columns.
final class DisplayCaseTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 0)

    private func shelf(_ rows: Int = 2, _ cols: Int = 3, _ slots: [String?] = []) -> Place {
        var p = Place(id: "c", name: "Shelf", kind: .display, shape: DisplayCase.grid(rows: rows, cols: cols), sortOrder: 0, createdAt: t0)
        let plan = PocketPlan(slots.map { $0.map { PlannedCard(cardId: $0) } })
        p.plan = plan.isEmpty ? nil : plan
        return p
    }

    private func copy(_ id: String, _ card: String, qty: Int = 1, spot: Int? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: "", qty: qty, condition: "NM", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: t0)
        e.place = PlaceRef(placeId: "c", page: spot == nil ? nil : 0, pocket: spot)
        return e
    }

    func testGridGoesPastABinderPage() {
        XCTAssertEqual(DisplayCase.grid(rows: 1, cols: 8).cols, 8)
        XCTAssertEqual(DisplayCase.grid(rows: 1, cols: 8).rows, 1)
        XCTAssertEqual(DisplayCase.grid(rows: 0, cols: 99), DisplayCase.grid(rows: 1, cols: 10))
    }

    /// A 1.0.8 case has cards and no grid. Every one of them has to be on the screen it opens to.
    func testACaseFromBeforeKeepsAllItsCards() throws {
        let json = #"{"id":"c","name":"Shelf","kind":"display","sortOrder":0,"createdAt":0}"#
        let old = try JSONDecoder().decode(Place.self, from: Data(json.utf8))
        let cards = [copy("1", "a"), copy("2", "b", qty: 3)]
        XCTAssertEqual(BinderPages.pageCount(old, entries: cards), 1)
        XCTAssertEqual(BinderPages.pockets(old, entries: cards).count, 9)
        XCTAssertEqual(BinderPages.loose(old, entries: cards), cards)
    }

    func testOnePageHoweverMuchIsPlannedOrFiled() {
        var far = copy("1", "a", spot: 1)
        far.place?.page = 4
        let place = shelf(1, 2, ["a", "b", "x", "y", "z"])
        XCTAssertEqual(BinderPages.pockets(place, entries: [far]).count, 2)
        XCTAssertEqual(BinderPages.loose(place, entries: [far]), [far], "not on the page, so listed as without a spot")
    }

    func testPlannedMissingAndFiledSpots() {
        let pockets = BinderPages.pockets(shelf(1, 3, ["a", "b"]), entries: [copy("1", "a", spot: 0), copy("2", "z", spot: 2)])
        XCTAssertEqual(pockets.map(\.isFiled), [true, false, true])
        XCTAssertEqual(pockets.map(\.isMissing), [false, true, false])
    }

    // MARK: Resizing

    func testAddingAColumnLeavesEveryCardWhereItIs() {
        let before = shelf(2, 2, ["a", "b", nil, "d"])
        let filed = [copy("1", "a", spot: 0), copy("2", "d", spot: 3), copy("3", "loose")]
        let r = DisplayCase.resized(before, to: DisplayCase.grid(rows: 2, cols: 4), entries: filed)
        XCTAssertEqual(r.place.plan?.slots.map { $0?.cardId }, ["a", "b", nil, nil, nil, "d"])
        XCTAssertEqual(r.moved.map(\.id), ["2"])
        XCTAssertEqual(r.moved.first?.place, PlaceRef(placeId: "c", page: 0, pocket: 5))
        XCTAssertEqual(before.spot(3), r.place.spot(5), "still column 2, row 2")
        let back = DisplayCase.resized(r.place, to: before.shape!, entries: r.moved)
        XCTAssertEqual(back.place, before)
        XCTAssertEqual(back.moved, [filed[1]])
    }

    func testSmallestKeepsEveryPlannedAndFiledCard() {
        let place = shelf(4, 4, [nil, nil, "a"])                        // column 3, row 1
        XCTAssertEqual(DisplayCase.smallest(place, entries: []), DisplayCase.grid(rows: 1, cols: 3))
        XCTAssertEqual(DisplayCase.smallest(place, entries: [copy("1", "b", spot: 8)]), DisplayCase.grid(rows: 3, cols: 3))
        XCTAssertEqual(DisplayCase.smallest(shelf(4, 4), entries: [copy("1", "b")]), DisplayCase.grid(rows: 1, cols: 1))
    }

    /// The editor stops at `smallest`; a sold copy isn't counted there and must not come back into
    /// someone else's spot.
    func testACopyWhoseSpotIsGoneStaysInTheCase() {
        var sold = copy("1", "a", spot: 3)
        sold.soldAt = t0
        let r = DisplayCase.resized(shelf(2, 2), to: DisplayCase.grid(rows: 1, cols: 2), entries: [sold])
        XCTAssertEqual(r.moved.map(\.place), [PlaceRef(placeId: "c")])
    }

    // MARK: Laying out what's already there

    func testFillUsesPlannedSpotsThenEmptyOnesAndLeavesTheRest() {
        // Row 1: filed z, planned b, free. Row 2: planned y (not owned), free, free.
        let place = shelf(2, 3, [nil, "b", nil, "y"])
        let entries = [copy("z", "z", spot: 0), copy("1", "a", qty: 2), copy("2", "b"), copy("3", "c", qty: 5)]
        var n = 0
        let r = DisplayCase.fill(place, entries: entries, newId: { n += 1; return "n\(n)" })
        let after = r.applied(to: entries)
        let at = Dictionary(uniqueKeysWithValues: after.compactMap { e in e.place?.pocket.map { ($0, e.cardId) } })
        XCTAssertEqual(at, [0: "z", 1: "b", 2: "a", 4: "a", 5: "c"], "y's spot waits for y")
        XCTAssertEqual(after.reduce(0) { $0 + $1.qty }, entries.reduce(0) { $0 + $1.qty })
        XCTAssertEqual(BinderPages.loose(place, entries: after).reduce(0) { $0 + $1.qty }, 4)
        XCTAssertTrue(r.changed.allSatisfy { $0.events == nil }, "it was in this case all along")
        XCTAssertEqual(Set(r.originals.map(\.id)), ["1", "2", "3"])
    }

    func testNextFreeGoesRoundOnceAndKnowsWhenItsFull() {
        let place = shelf(1, 3, [nil, "b"])
        XCTAssertEqual(DisplayCase.nextFree(after: 0, in: place, entries: []), 2)
        XCTAssertEqual(DisplayCase.nextFree(after: 2, in: place, entries: []), 0)
        XCTAssertNil(DisplayCase.nextFree(after: 0, in: place, entries: [copy("1", "a", spot: 0), copy("2", "c", spot: 2)]))
    }

    func testCasesNeverPushCardsAlongAndNamesTheirSpots() {
        XCTAssertEqual(shelf().title(ofPocket: 3), "Column 1, row 2")
        XCTAssertEqual(shelf().spotWord, "spot")
        XCTAssertTrue([shelf()].physical.displayCases.count == 1 && [shelf()].binders.isEmpty)
    }
}

/// Saving a case through the model.
@MainActor
final class DisplayCaseModelTests: XCTestCase {
    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        store = try FixtureCatalog.make()
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "hasCards")
        try store?.close()
    }

    private func settle() async { await caughtUp(model, with: repo) }

    private func add(_ id: String, _ place: PlaceRef) async {
        var e = CollectionEntry(id: id, cardId: "swsh7-215", groupId: "", qty: 1, condition: "NM", grade: nil,
                                pricePaid: Double(id), acquiredAt: nil, acquiredFrom: nil, addedAt: Date())
        e.place = place
        await model.saveEntry(e)
        await settle()
    }

    func testResizeMovesTheRecordedSpotsWithTheGrid() async throws {
        let made = await model.createPlace(name: "Shelf", kind: .display, shape: DisplayCase.grid(rows: 2, cols: 2))
        let place = try XCTUnwrap(made)
        await settle()
        XCTAssertEqual(place.shape, DisplayCase.grid(rows: 2, cols: 2))
        await add("1", PlaceRef(placeId: place.id, page: 0, pocket: 2))
        await model.editPlan(of: place.id) { $0.place(PlannedCard(cardId: "sv1-25"), at: 3) }
        await settle()

        let ok = await model.saveCase(id: place.id, name: "Glass case", shape: DisplayCase.grid(rows: 2, cols: 6))
        await settle()
        XCTAssertTrue(ok)
        let saved = try XCTUnwrap(model.place(place.id))
        XCTAssertEqual(saved.name, "Glass case")
        XCTAssertEqual(saved.plan?[7]?.cardId, "sv1-25")
        XCTAssertEqual(model.entries.first?.place?.pocket, 6)
    }

    func testPlacingLooseCardsCanBeUndone() async throws {
        let made = await model.createPlace(name: "Shelf", kind: .display, shape: DisplayCase.grid(rows: 1, cols: 2))
        let place = try XCTUnwrap(made)
        await settle()
        for id in ["1", "2", "3"] { await add(id, PlaceRef(placeId: place.id)) }
        await model.placeLooseCards(inCase: place.id)
        await settle()
        XCTAssertEqual(model.entries.compactMap { $0.place?.pocket }.sorted(), [0, 1])
        XCTAssertEqual(model.undoable?.message, "Placed 2 cards in Shelf")
        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.entries.count, 3)
        XCTAssertTrue(model.entries.allSatisfy { $0.place == PlaceRef(placeId: place.id) })
    }
}
