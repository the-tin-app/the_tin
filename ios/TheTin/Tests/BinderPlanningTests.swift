import XCTest
@testable import TheTin

final class BinderPlanningTests: XCTestCase {
    private func card(_ id: String, _ variant: String? = nil) -> PlannedCard { PlannedCard(cardId: id, variant: variant) }

    private func binder(_ slots: [PlannedCard?], shape: BinderShape = BinderShape(rows: 2, cols: 2)) -> Place {
        Place(id: "b1", name: "Base", kind: .binder, shape: shape, sortOrder: 0,
              createdAt: Date(timeIntervalSince1970: 0), plan: PocketPlan(slots))
    }

    private func copy(_ id: String, _ cardId: String, qty: Int = 1, variant: String? = nil, at place: PlaceRef? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: cardId, groupId: "", qty: qty, condition: "NM", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0))
        e.variant = variant
        e.place = place
        return e
    }

    // MARK: The plan

    func testInsertPushesOnlyUpToTheNextGap() {
        var plan = PocketPlan([card("a"), card("b"), nil, card("d")])
        XCTAssertEqual(plan.pushed(at: 0), 0..<2)
        plan.insert(card("x"), at: 0)
        XCTAssertEqual(plan.slots, [card("x"), card("a"), card("b"), card("d")], "d stays where it was")
        plan.insert(card("y"), at: 1)
        XCTAssertEqual(plan.slots, [card("x"), card("y"), card("a"), card("b"), card("d")], "no gap left, so it grows")
    }

    func testPlaceClearAndCloseGap() {
        var plan = PocketPlan()
        plan.place(card("a"), at: 3)
        XCTAssertEqual(plan.slots, [nil, nil, nil, card("a")])
        XCTAssertEqual(plan.cardCount, 1)
        plan.closeGap(at: 0)
        XCTAssertEqual(plan.slots, [nil, nil, card("a")])
        plan.place(nil, at: 2)
        XCTAssertTrue(plan.isEmpty, "trailing empties aren't kept")
        plan.place(card("a"), at: PocketPlan.maxPockets)
        plan.place(card("a"), at: -1)
        XCTAssertTrue(plan.isEmpty, "outside any binder")
        plan.insert(card("a"), at: 2)
        XCTAssertEqual(plan.slots, [nil, nil, card("a")], "inserting into an empty pocket moves nothing")
    }

    func testAppendOnANewPage() {
        var plan = PocketPlan([card("a")])
        plan.append([card("b")], onNewPageOf: 4)
        XCTAssertEqual(plan.slots, [card("a"), nil, nil, nil, card("b")])
        plan.append([card("c")])
        XCTAssertEqual(plan[5], card("c"))
        plan.append(Array(repeating: card("z"), count: PocketPlan.maxPockets))
        XCTAssertEqual(plan.slots.count, PocketPlan.maxPockets)
    }

    func testMoveSummary() {
        let plan = PocketPlan([card("a"), card("b"), card("c"), card("d"), nil])
        XCTAssertEqual(BinderPages.moveSummary(plan, at: 3, perPage: 4), "1 card moves along, pages 1–2")
        XCTAssertEqual(BinderPages.moveSummary(plan, at: 1, perPage: 9), "3 cards move along, page 1")
        XCTAssertNil(BinderPages.moveSummary(plan, at: 4, perPage: 4))
    }

    // MARK: Pages

    func testOneCopyFillsAPocketInEveryBinderButOnlyOneInEach() {
        let first = binder([card("char"), card("char")])
        var second = binder([card("char")]); second.id = "b2"
        let tin = [copy("e1", "char")]
        XCTAssertEqual(BinderPages.pockets(first, entries: tin).filter { $0.copy != nil }.map(\.index), [0])
        XCTAssertEqual(BinderPages.pockets(second, entries: tin).filter { $0.copy != nil }.map(\.index), [0])
        XCTAssertEqual(BinderPages.progress(BinderPages.pockets(first, entries: tin))?.have, 1)
        XCTAssertEqual(BinderPages.progress(BinderPages.pockets(first, entries: [copy("e1", "char", qty: 2)]))?.have, 2)
    }

    func testPocketsNamingAPrintingChooseFirst() {
        let b = binder([card("togepi"), card("togepi", "reverseHolo")])
        let onlyReverse = BinderPages.pockets(b, entries: [copy("e1", "togepi", variant: "Reverse Holofoil")])
        XCTAssertTrue(onlyReverse[0].isMissing)
        XCTAssertEqual(onlyReverse[1].copy?.id, "e1")
        let both = BinderPages.pockets(b, entries: [copy("r", "togepi", variant: "reverseHolo"), copy("n", "togepi")])
        XCTAssertEqual(both.map { $0.copy?.id }.prefix(2), ["n", "r"])
    }

    func testFiledCopies() {
        let b = binder([card("a"), card("b")])
        let here = { (pocket: Int) in PlaceRef(placeId: "b1", page: 0, pocket: pocket) }
        let pockets = BinderPages.pockets(b, entries: [copy("1", "a", at: here(1)), copy("2", "z", at: here(3))])
        XCTAssertEqual(pockets[1].cardId, "a", "what's really in the pocket wins")
        XCTAssertTrue(pockets[1].holdsAnotherCard)
        XCTAssertEqual(pockets[0].copy?.id, "1", "you do have a, though it's in the wrong pocket")
        XCTAssertTrue(pockets[3].isFiled)
        XCTAssertFalse(pockets[3].holdsAnotherCard, "nothing was planned there")
        let p = BinderPages.progress(pockets)
        XCTAssertEqual(p?.have, 1); XCTAssertEqual(p?.planned, 2)
    }

    func testSoldCopiesDontCount() {
        var sold = copy("1", "a"); sold.soldAt = Date()
        XCTAssertTrue(BinderPages.pockets(binder([card("a")]), entries: [sold])[0].isMissing)
    }

    func testPageCountAndSmallerPagesKeepEveryCard() {
        var b = binder((0..<9).map { card("c\($0)") }, shape: BinderShape(rows: 3, cols: 3))
        XCTAssertEqual(BinderPages.pageCount(b, entries: []), 1)
        b.shape = BinderShape(rows: 2, cols: 2)
        XCTAssertEqual(BinderPages.pageCount(b, entries: []), 3)
        XCTAssertEqual(BinderPages.pockets(b, entries: []).filter { $0.planned != nil }.count, 9)
        b.pages = 5
        XCTAssertEqual(BinderPages.pageCount(b, entries: []), 5)
        // A copy filed in pocket 8 of a 3×3 page has no pocket on a 2×2 one: listed, not lost.
        let filed = copy("1", "c8", at: PlaceRef(placeId: "b1", page: 0, pocket: 8))
        XCTAssertEqual(BinderPages.loose(b, entries: [filed]).map(\.id), ["1"])
        let silly = copy("2", "c1", at: PlaceRef(placeId: "b1", page: Int.max - 1, pocket: 0))
        XCTAssertLessThanOrEqual(BinderPages.pockets(b, entries: [silly]).count, PocketPlan.maxPockets, "doesn't trap")
    }

    func testStarters() {
        let cards = ["a", "b"].map { CardRecord(id: $0, setId: "s", number: "1", name: $0, hp: nil, types: [], rarity: nil,
                                                artist: nil, imageBase: nil, imageUrl: nil, tcgplayerId: nil) }
        XCTAssertEqual(BinderStarter.cards(cards, reverseHolo: ["a"]), [card("a"), card("a", "reverseHolo"), card("b")])
        XCTAssertEqual(BinderStarter.reverseHoloEligible(["a": [VariantPrice(printing: "Reverse Holofoil", usd: 1)],
                                                          "b": [VariantPrice(printing: "Normal", usd: 1)]]), ["a"])
        XCTAssertEqual(BinderStarter.copies([copy("1", "a"), copy("2", "a"), copy("3", "a", variant: "holo")]),
                       [card("a"), card("a", "holo")])
    }

    // MARK: Storage

    /// A place written by 1.0.8 reads as it did, and 1.0.8's fields are all it writes back.
    func testPlaceFromBeforeBinderPlansIsUnchanged() throws {
        let old = #"{"createdAt":0,"id":"p1","kind":"binder","name":"Binder 1","shape":{"cols":3,"rows":3},"sortOrder":2}"#
        let place = try XCTUnwrap(SyncCodec.value(Place.self, old))
        XCTAssertNil(place.plan); XCTAssertNil(place.cover)
        XCTAssertFalse(place.isDigitalOnly)
        XCTAssertEqual(SyncCodec.string(place), old, "no new keys, so sync sees no change")
    }

    func testRoundTrip() throws {
        var b = binder([card("a"), nil, card("b", "reverseHolo")])
        b.cover = BinderCover(color: 3, cardId: "a"); b.pages = 4; b.digital = true
        XCTAssertEqual(SyncCodec.value(Place.self, try XCTUnwrap(SyncCodec.string(b))), b)
    }

    /// Places decode with the whole tin, so nonsense in a plan must cost that pocket, not the tin.
    func testABadPlanNeverFailsThePlace() throws {
        let bad = #"{"createdAt":0,"id":"p1","kind":"binder","name":"B","sortOrder":0,"plan":[{"cardId":"a"},{"cardId":7},null,"x",{"cardId":"b"}],"cover":{"color":"blue","cardId":"a"}}"#
        let place = try XCTUnwrap(SyncCodec.value(Place.self, bad))
        XCTAssertEqual(place.plan?.slots, [card("a"), nil, nil, nil, card("b")])
        XCTAssertEqual(place.cover, BinderCover(cardId: "a"))
        let worse = #"{"createdAt":0,"id":"p1","kind":"binder","name":"B","sortOrder":0,"plan":"nope","cover":12}"#
        XCTAssertEqual(SyncCodec.value(Place.self, worse)?.plan, PocketPlan())
    }

    /// The protection 1.0.8 already has: an edit there sends this build's fields back untouched.
    func testAnOlderBuildCarriesThePlanThroughSync() throws {
        struct OldPlace: Codable { var id: String, name: String, kind: String, shape: BinderShape?, sortOrder: Int, createdAt: Date }
        var b = binder([card("a")]); b.digital = true
        let held = try XCTUnwrap(SyncCodec.string(b))
        var old = try XCTUnwrap(SyncCodec.value(OldPlace.self, held))
        old.name = "Renamed"
        let sent = SyncCodec.carryingUnknownFields(OldPlace.self, local: try XCTUnwrap(SyncCodec.string(old)), held: held)
        let back = try XCTUnwrap(SyncCodec.value(Place.self, sent))
        XCTAssertEqual(back.name, "Renamed")
        XCTAssertEqual(back.plan, b.plan)
        XCTAssertTrue(back.isDigitalOnly)
    }

    func testPhysicalPlacesLeaveOutDigitalBinders() {
        var digital = binder([]); digital.digital = true
        let real = binder([])
        XCTAssertEqual([digital, real].physical.count, 1)
        XCTAssertEqual([digital, real].binders.count, 2)
    }
}
