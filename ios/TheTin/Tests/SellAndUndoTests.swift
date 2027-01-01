import XCTest
@testable import TheTin

/// Selling part of a stack, and the undo behind it and behind the bulk changes.
@MainActor
final class SellAndUndoTests: XCTestCase {
    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!
    private let day = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "hasCards")
        try store?.close()
    }

    /// Until the model has heard about the last write.
    private func settle() async {
        for _ in 0..<500 {
            await Task.yield()
            // The model shows a color for a divider that has none saved (`TinColors`).
            if model.allEntries == repo.entries, model.allSealed == repo.sealed,
               model.groups == TinColors.filled(repo.groups) { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("the model never caught up")
    }

    private func entry(_ id: String, card: String = "sv1-25", qty: Int = 1, group: String = "", condition: String = "NM",
                       paid: Double? = nil) -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: group, qty: qty, condition: condition, grade: nil,
                        pricePaid: paid, acquiredAt: nil, acquiredFrom: nil, addedAt: day)
    }

    private func seed(_ rows: [CollectionEntry]) async throws {
        try await repo.addEntries(rows)
        await settle()
    }

    private func byId(_ rows: [CollectionEntry]) -> [String: CollectionEntry] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    }

    // MARK: Sell one of three

    /// A graded stack of three with everything on it that could go to the wrong half.
    private func fullStack() -> CollectionEntry {
        var e = entry("stack", qty: 3, paid: 10)
        e.grade = "psa9"; e.grader = "cgc"; e.gradeLabel = "9.5"
        e.gradingFeeUsd = 50; e.currency = "EUR"; e.forTrade = true
        e.copyId = "TT-7K3M-Q9XD"; e.certNumber = "123"
        e.photos = EntryPhotos(front: "a.jpg")
        e.events = [CopyEvent(kind: .note, at: day, text: "Show")]
        e.tags = CardTags.make(["Old"])
        return e
    }

    func testSellingOneOfThreeLeavesTwoAndSharesTheCost() async throws {
        let stack = fullStack()
        try await seed([stack])
        await model.markSold(stack, copies: 1, on: day, for: 20, currency: .eur)
        await settle()

        let kept = try XCTUnwrap(model.entries.first), sold = try XCTUnwrap(model.soldEntries.first)
        XCTAssertEqual(model.allEntries.count, 2)
        XCTAssertEqual([kept.id, String(kept.qty)], ["stack", "2"])
        XCTAssertEqual([sold.qty, kept.qty].reduce(0, +), 3)
        XCTAssertEqual((kept.pricePaid ?? 0) + (sold.pricePaid ?? 0), 10, accuracy: 0.0001)
        XCTAssertEqual((kept.gradingFeeUsd ?? 0) + (sold.gradingFeeUsd ?? 0), 50, accuracy: 0.0001)
        XCTAssertEqual(sold.pricePaid ?? 0, 3.33, accuracy: 0.0001)
        XCTAssertEqual([sold.soldFor, kept.soldFor], [20, nil])
        XCTAssertEqual([sold.currency, kept.currency], ["EUR", "EUR"])

        // Both are still CGC 9.5s; what names one physical card stays on the row that had it.
        XCTAssertEqual([sold.grade, sold.grader, sold.gradeLabel], ["psa9", "cgc", "9.5"])
        XCTAssertEqual(sold.tagNames, ["Old"])
        XCTAssertNil(sold.copyId); XCTAssertNil(sold.certNumber); XCTAssertNil(sold.photos); XCTAssertNil(sold.events)
        XCTAssertEqual([kept.copyId, kept.certNumber, kept.photos?.front], ["TT-7K3M-Q9XD", "123", "a.jpg"])
        XCTAssertEqual(kept.events, stack.events)
        XCTAssertNil(sold.forTrade, "it's gone, so it isn't on offer")
        XCTAssertEqual(kept.forTrade, true)
        XCTAssertEqual(model.undoable?.message.hasPrefix("Marked 1 of 3 "), true)

        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.allEntries, [stack], "one row, exactly as it was")
    }

    func testSellingTheWholeStackKeepsTheRow() async throws {
        let stack = fullStack()
        try await seed([stack])
        await model.markSold(stack, copies: 3, on: day, for: nil)
        await settle()
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(model.soldEntries.map(\.id), ["stack"])
        XCTAssertEqual(model.soldEntries.first?.copyId, stack.copyId, "the record goes with the card")
        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.allEntries, [stack])
    }

    /// Undo waits six seconds, and the tin doesn't: a copy added and a note written since both stay.
    func testUndoOfASaleKeepsWhatHappenedSince() async throws {
        let stack = entry("stack", qty: 3, paid: 9)
        try await seed([stack])
        await model.markSold(stack, copies: 1, on: day, for: 20)
        await settle()
        var now = try XCTUnwrap(model.entries.first)
        now.qty += 1
        now.note = "Sleeved"
        try await repo.updateEntry(now)
        await settle()
        await model.undoLastDelete()
        await settle()
        var want = stack
        want.qty = 4
        want.note = "Sleeved"
        XCTAssertEqual(model.allEntries, [want])
    }

    // MARK: Bulk edit

    func testUndoOfABulkEditBringsBackTheRowsItFoldedTogether() async throws {
        let a = entry("a", condition: "NM"), b = entry("b", qty: 2, condition: "LP"), other = entry("other", condition: "HP")
        try await seed([a, b, other])
        await model.bulkEdit(ids: ["a", "b"], BulkEdit(condition: .mp))
        await settle()
        XCTAssertEqual(model.allEntries.count, 2, "two rows became one")
        XCTAssertEqual(model.undoable?.message, "Edited 3 cards")

        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(byId(model.allEntries), byId([a, b, other]))
        XCTAssertNil(model.undoable)
    }

    func testUndoOfABulkEditPutsEveryFieldBack() async throws {
        var a = entry("a", paid: 12)
        a.acquiredAt = day; a.acquiredFrom = "Shop"; a.acquiredVia = "pulled"; a.variant = "holo"; a.forTrade = true
        a.tags = CardTags.make(["Old"])
        let b = entry("b", card: "sv1-1", qty: 2)
        try await seed([a, b])
        await model.bulkEdit(ids: ["a", "b"], BulkEdit(
            acquiredAt: Date(timeIntervalSince1970: 5), acquiredFrom: "Show", acquiredVia: .bought, price: .lot(30), currency: .eur,
            condition: .lp, variant: .reverseHolo, forTrade: false, addTags: ["New"], removeTags: ["Old"]))
        await settle()
        XCTAssertNotEqual(byId(model.allEntries), byId([a, b]))

        // Since then: a note on one row, and a price the owner corrected. Both stay.
        var noted = try XCTUnwrap(model.allEntries.first { $0.id == "a" })
        noted.note = "From the show"
        var priced = try XCTUnwrap(model.allEntries.first { $0.id == "b" })
        priced.pricePaid = 7
        try await repo.updateEntry(noted)
        try await repo.updateEntry(priced)
        await settle()
        await model.undoLastDelete()
        await settle()
        var wantA = a
        wantA.note = "From the show"
        var wantB = b
        wantB.pricePaid = 7
        wantB.currency = "EUR"   // what the 7 was typed in
        XCTAssertEqual(byId(model.allEntries), byId([wantA, wantB]))
    }

    func testABulkEditThatChangesNothingOffersNoUndo() async throws {
        try await seed([entry("a")])
        await model.bulkEdit(ids: ["a"], BulkEdit(condition: .nm))
        XCTAssertNil(model.undoable)
    }

    // MARK: Bulk move

    func testUndoOfABulkMoveUnfoldsAndRefiles() async throws {
        let box = await model.createGroup(name: "Trades"), from = await model.createGroup(name: "Box")
        let there = entry("there", qty: 2, group: box), joins = entry("joins", group: from), plain = entry("plain", card: "sv1-1")
        var sold = entry("sold", group: from)
        sold.soldAt = day
        try await seed([there, joins, plain, sold])
        await model.moveEntries(ids: ["joins", "plain"], toGroup: box)
        await settle()
        XCTAssertEqual(model.entries.count, 2, "one joined the copies already there")
        XCTAssertEqual(model.undoable?.message, "Moved 2 cards to Trades")

        // A third one scanned into the same row while Undo stood.
        var grown = try XCTUnwrap(model.entries.first { $0.id == "there" })
        grown.qty += 1
        try await repo.updateEntry(grown)
        await settle()
        await model.undoLastDelete()
        await settle()
        var want = there
        want.qty = 3
        XCTAssertEqual(byId(model.allEntries), byId([want, joins, plain, sold]))
        XCTAssertEqual(model.groups.map(\.name), ["Trades", "Box"])
    }

    /// Another device removed a moved card before Undo was pressed: it isn't brought back.
    func testUndoDoesNotReviveARowRemovedSince() {
        let was = entry("a"), moved = entry("a", group: "g")
        XCTAssertEqual(UndoRestore.entries([], before: [was], written: [moved]), [])
        XCTAssertEqual(UndoRestore.entries([], before: [was]), [was], "one this change removed is")
    }

    // MARK: Sealed

    private var boxes: [SealedEntry] {
        [SealedEntry(id: "opened", productId: 2, qty: 1, pricePaid: 120, addedAt: day, openedAt: day),
         SealedEntry(id: "first", productId: 1, qty: 3, pricePaid: 300, acquiredFrom: "Shop", addedAt: day),
         SealedEntry(id: "sold", productId: 3, qty: 1, pricePaid: 90, addedAt: day, soldAt: day, soldFor: 140),
         SealedEntry(id: "last", productId: 4, qty: 1, addedAt: day)]
    }

    private func seedBoxes() async throws {
        for b in boxes { try await repo.addSealed(b) }
        try await seed([entry("card")])
    }

    func testUndoBringsASealedBoxBackToItsPlace() async throws {
        try await seedBoxes()
        await model.deleteSealed(id: "first")
        await settle()
        XCTAssertEqual(model.allSealed.map(\.id), ["opened", "sold", "last"])
        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.allSealed, boxes, "same box, same place, and the opened and sold ones untouched")
        XCTAssertEqual(model.allEntries.map(\.id), ["card"])
    }

    func testEditingBoxesAwayCanBeUndone() async throws {
        try await seedBoxes()
        var one = boxes[1]
        one.qty = 1
        one.pricePaid = 100
        let saved = await model.editSealed(one)
        XCTAssertTrue(saved)
        await settle()
        XCTAssertEqual(model.undoable?.message.hasSuffix(" from 3 to 1"), true)
        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(model.allSealed, boxes)

        // Any other edit is an edit, as on a card.
        one = boxes[1]
        one.acquiredFrom = "Show"
        _ = await model.editSealed(one)
        XCTAssertNil(model.undoable)
    }

    func testUndoLeavesABoxOpenedSinceAlone() {
        let was = SealedEntry(id: "b", productId: 1, qty: 2, addedAt: day), one = SealedEntry(id: "b", productId: 1, qty: 1, addedAt: day)
        var opened = one
        opened.openedAt = day
        XCTAssertEqual(UndoRestore.sealed([opened], before: [was], written: [one]), [opened])
    }

    /// Opening a box takes one off the stack too, and has never offered an undo that would leave its pulls behind.
    func testOpeningABoxOffersNoSealedUndo() async throws {
        try await seedBoxes()
        let pull = ScanDraft(id: "d", cardId: "sv1-1", variant: .regular, condition: .nm, qty: 1, addedAt: day, priceUsdSnapshot: nil)
        _ = await model.logOpening(of: boxes[1], pulls: [pull], at: day)
        await settle()
        XCTAssertEqual(model.sealed.first { $0.id == "first" }?.qty, 2)
        XCTAssertNil(model.undoable)
    }
}
