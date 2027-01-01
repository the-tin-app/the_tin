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
            if model.allEntries == repo.entries, model.allSealed == repo.sealed, model.groups == repo.groups { return }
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
}
