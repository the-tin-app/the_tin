import XCTest
@testable import TheTin

/// What gets asked after cards go in the tin, and what a yes does.
final class AddedCardQuestionsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 0)

    private func binder(_ id: String = "a", _ slots: [PlannedCard?], digital: Bool? = nil, order: Int = 0) -> Place {
        Place(id: id, name: "Binder \(id.uppercased())", kind: .binder, shape: BinderShape(rows: 2, cols: 2), sortOrder: order,
              createdAt: t0, plan: PocketPlan(slots), digital: digital)
    }

    private func copy(_ id: String, _ card: String, qty: Int = 1, variant: String? = nil, at place: PlaceRef? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: "", qty: qty, condition: "NM", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: t0)
        e.variant = variant
        e.place = place
        return e
    }

    private func added(_ e: CollectionEntry, _ count: Int = 1) -> AcquiredCopy {
        AcquiredCopy(entryId: e.id, cardId: e.cardId, count: count)
    }

    private func plan(_ card: String, _ variant: CardVariant? = nil) -> PlannedCard {
        PlannedCard(cardId: card, variant: variant?.rawValue)
    }

    private func ask(_ added: [AcquiredCopy], wanted: Set<String> = [], _ places: [Place], _ entries: [CollectionEntry]) -> AddedCardQuestions {
        AddedCardQuestions.make(added, wanted: wanted, places: places, entries: entries)
    }

    func testOneCardCanRaiseBothQuestions() {
        let pika = copy("1", "pika")
        let q = ask([added(pika)], wanted: ["pika", "other"], [binder("a", [nil, nil, nil, nil, nil, nil, plan("pika")])], [pika])
        XCTAssertEqual(q.wishlist, ["pika"])
        XCTAssertEqual(q.pockets.map(\.options), [[.init(placeId: "a", index: 6)]])
        XCTAssertEqual(binder("a", []).spot(6), "page 2, column 1, row 2")
    }

    func testNothingToAskIsNoQuestion() {
        let pika = copy("1", "pika")
        XCTAssertTrue(ask([added(pika)], wanted: ["mew"], [binder("a", [plan("mew")])], [pika]).isEmpty)
        XCTAssertTrue(ask([added(pika)], [binder("a", [])], [pika]).isEmpty)
    }

    func testAWishlistCardAddedTwiceIsAskedAboutOnce() {
        let a = copy("1", "pika"), b = copy("2", "pika", variant: "holo"), c = copy("3", "mew")
        XCTAssertEqual(ask([added(c), added(a), added(b)], wanted: ["pika", "mew"], [], [a, b, c]).wishlist, ["mew", "pika"])
    }

    /// Nothing is put in a binder that's only in the app; a filled pocket and a card the owner has
    /// said is somewhere else leave nothing to ask either.
    func testPocketsThatArentAskedAbout() {
        let pika = copy("1", "pika")
        XCTAssertTrue(ask([added(pika)], [binder("a", [plan("pika")], digital: true)], [pika]).isEmpty)
        let there = copy("2", "pika", at: PlaceRef(placeId: "a", page: 0, pocket: 0))
        XCTAssertTrue(ask([added(pika)], [binder("a", [plan("pika")])], [pika, there]).isEmpty)
        XCTAssertTrue(ask([added(there)], [binder("a", [nil, plan("pika")])], [there]).isEmpty, "the form already said which pocket")
        let boxed = copy("3", "pika", at: PlaceRef(placeId: "box"))
        XCTAssertTrue(ask([added(boxed)], [binder("a", [plan("pika")])], [boxed]).isEmpty)
        let inBinder = copy("4", "pika", at: PlaceRef(placeId: "a"))
        XCTAssertEqual(ask([added(inBinder)], [binder("a", [plan("pika")]), binder("b", [plan("pika")])], [inBinder])
            .pockets.map(\.options), [[.init(placeId: "a", index: 0)]], "kept in A, so only A's pockets")
        XCTAssertTrue(ask([added(pika)], [binder("a", [plan("pika")])], []).isEmpty, "deleted again before the question")
    }

    func testAPocketNamingThePrintingIsSuggestedFirstAndTheWrongOneNever() {
        let reverse = copy("1", "pika", variant: CardVariant.reverseHolo.rawValue)
        let places = [binder("a", [plan("pika"), plan("pika", .holo)]), binder("b", [plan("pika", .reverseHolo)], order: 1)]
        XCTAssertEqual(ask([added(reverse)], places, [reverse]).pockets.map(\.options),
                       [[.init(placeId: "b", index: 0), .init(placeId: "a", index: 0)]])
    }

    /// Two copies planned in two pockets are two questions with two different answers, and a stack
    /// is never asked about more often than it has copies or pockets.
    func testEveryCopyGetsItsOwnPocket() {
        let stack = copy("1", "pika", qty: 3)
        let places = [binder("a", [plan("pika"), plan("pika")])]
        let q = ask([added(stack, 2), added(stack, 1)], places, [stack])
        XCTAssertEqual(q.pockets.map { $0.options[0].index }, [0, 1])
        XCTAssertEqual(q.pockets.map(\.id), [0, 1])
        XCTAssertEqual(ask([added(stack, 1)], places, [stack]).pockets.count, 1, "one was added; the other two were there before")
    }

    func testDisplayCaseSpotsAreAskedAboutToo() {
        let pika = copy("1", "pika")
        var shelf = Place(id: "c", name: "Shelf", kind: .display, shape: DisplayCase.grid(rows: 1, cols: 8), sortOrder: 0, createdAt: t0)
        shelf.plan = PocketPlan([nil, nil, plan("pika")])
        let q = ask([added(pika)], [shelf], [pika])
        XCTAssertEqual(q.pockets.first?.options, [.init(placeId: "c", index: 2)])
        XCTAssertEqual(shelf.spot(2), "column 3, row 1")
    }

    // MARK: Saying yes

    func testFilingPutsTheCopyInThePocketWithoutAHistoryLine() {
        let pika = copy("1", "pika")
        let r = AddedCardQuestions.file([("1", .init(placeId: "a", index: 6))], places: [binder("a", [])], entries: [pika])
        XCTAssertEqual(r.changed.map(\.place), [PlaceRef(placeId: "a", page: 1, pocket: 2)])
        XCTAssertNil(r.changed[0].events, "arriving isn't a move")
        XCTAssertEqual(r.originals, [pika], "undo has the row as it was")
    }

    func testFilingTwoOfAStackSplitsItAndKeepsTheMoney() {
        var stack = copy("1", "pika", qty: 3)
        stack.pricePaid = 10
        var n = 0
        let r = AddedCardQuestions.file([("1", .init(placeId: "a", index: 0)), ("1", .init(placeId: "a", index: 1))],
                                        places: [binder("a", [])], entries: [stack], newId: { n += 1; return "new\(n)" })
        let after = r.applied(to: [stack])
        XCTAssertEqual(after.reduce(0) { $0 + $1.qty }, 3)
        XCTAssertEqual(after.compactMap(\.pricePaid).reduce(0, +), 10, accuracy: 0.001)
        XCTAssertEqual(Set(after.compactMap { $0.place?.pocket }), [0, 1])
        XCTAssertEqual(after.first { $0.id == "1" }?.qty, 1)
        XCTAssertNil(after.first { $0.id == "1" }?.place)
        XCTAssertEqual(r.originals, [stack])
        XCTAssertEqual(Set(r.minted), ["new1", "new2"])
    }

    func testAPocketNeverTakesTwoCards() {
        let a = copy("1", "pika"), b = copy("2", "pika", variant: "holo")
        let spot = AddedCardQuestions.Spot(placeId: "a", index: 0)
        let r = AddedCardQuestions.file([("1", spot), ("2", spot), ("gone", spot)], places: [binder("a", [])], entries: [a, b])
        XCTAssertEqual(r.changed.map(\.id), ["1"])
        XCTAssertTrue(AddedCardQuestions.file([("1", spot)], places: [], entries: [a]).isEmpty)
    }
}
