import XCTest
@testable import TheTin

/// Tomas, 2026-12-24, "Build both": the binder check files cards you already have (instead of
/// adding a second copy), and a divider's cards can be put into a binder's pockets in one go —
/// never two cards in one pocket, never a duplicate, and one undo puts everything back.
final class BinderFilingTests: XCTestCase {
    private let binder = Place(id: "b1", name: "Binder 1", kind: .binder, shape: BinderShape(rows: 3, cols: 3),
                               sortOrder: 0, createdAt: .distantPast)

    private func card(_ id: String, _ cardId: String, qty: Int = 1, paid: Double? = nil, condition: String = "NM",
                      place: PlaceRef? = nil, group: String = "g") -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: cardId, groupId: group, qty: qty, condition: condition, grade: nil,
                                pricePaid: paid, acquiredAt: nil, acquiredFrom: nil, addedAt: .distantPast)
        e.place = place
        return e
    }

    private var ids: () -> String {
        var n = 0
        return { n += 1; return "new\(n)" }
    }

    private func apply(_ r: FilingResult, to entries: [CollectionEntry]) -> [CollectionEntry] {
        var out = entries
        for row in r.changed {
            if let i = out.firstIndex(where: { $0.id == row.id }) { out[i] = row } else { out.append(row) }
        }
        return out
    }

    private func copies(_ entries: [CollectionEntry]) -> [String: Int] {
        entries.reduce(into: [:]) { $0[$1.cardId, default: 0] += $1.qty }
    }

    private func pockets(_ entries: [CollectionEntry], in placeId: String = "b1") -> [String] {
        entries.compactMap { e in
            guard e.place?.placeId == placeId, let p = e.place?.page, let k = e.place?.pocket else { return nil }
            return "\(p).\(k)"
        }
    }

    // MARK: Splitting

    func testTakingOneFromAStackKeepsTheTotals() {
        let (rest, one) = CopySplit.takeOne(from: card("s", "x", qty: 3, paid: 10), newId: "n")
        XCTAssertEqual(rest?.qty, 2)
        XCTAssertEqual(one.qty, 1)
        XCTAssertEqual(one.id, "n")
        XCTAssertEqual(rest?.id, "s")
        XCTAssertEqual((rest?.pricePaid ?? 0) + (one.pricePaid ?? 0), 10, accuracy: 0.001)
        let single = CopySplit.takeOne(from: card("a", "x"), newId: "n")
        XCTAssertNil(single.rest)
        XCTAssertEqual(single.one.id, "a", "a single is moved, never copied")
    }

    // MARK: Put these cards in a binder

    private func divider() -> (cards: [CollectionEntry], all: [CollectionEntry]) {
        let cards = [
            card("a", "base1-1"),
            card("stack", "base1-2", qty: 3, paid: 9),
            card("here", "base1-3", place: PlaceRef(placeId: "b1", page: 0, pocket: 0)),
            card("loose", "base1-4", place: PlaceRef(placeId: "b1")),
            card("other", "base1-5", place: PlaceRef(placeId: "b2", page: 0, pocket: 0)),
            card("case", "base1-6", place: PlaceRef(placeId: "display")),
        ]
        // A card from another divider already sits in pocket 2 of page 1.
        let all = cards + [card("stranger", "base1-9", place: PlaceRef(placeId: "b1", page: 0, pocket: 1), group: "h")]
        return (cards, all)
    }

    func testFillSkipsTakenPocketsSplitsStacksAndLeavesOtherPlacesAlone() {
        let (cards, all) = divider()
        let plan = BinderFill.plan(cards, into: binder, all: all, options: .init(), newId: ids)
        let after = apply(plan.result, to: all)

        XCTAssertEqual(plan.placements.map { "\($0.page).\($0.pocket)" }, ["0.2", "0.3", "0.4", "0.5", "0.6"],
                       "fills from the first free pocket, in order, skipping the two taken")
        XCTAssertEqual(Set(pockets(after)).count, pockets(after).count, "no pocket holds two cards")
        XCTAssertEqual(copies(after), copies(all), "no copy added or lost")
        XCTAssertEqual(after.filter { $0.cardId == "base1-2" }.map(\.qty), [1, 1, 1], "a ×3 becomes three pockets")
        XCTAssertEqual(after.filter { $0.cardId == "base1-2" }.compactMap(\.pricePaid).reduce(0, +), 9, accuracy: 0.001)
        XCTAssertEqual(plan.result.minted.count, 2)
        XCTAssertEqual(plan.alreadyHere.map(\.id), ["here"])
        XCTAssertEqual(Set(plan.keptElsewhere.map(\.id)), ["other", "case"])
        XCTAssertEqual(after.first { $0.id == "other" }?.place, cards.first { $0.id == "other" }?.place)
        XCTAssertEqual(after.first { $0.id == "loose" }?.place?.pocket, 6, "in the binder without a pocket → gets one")
        XCTAssertEqual(Set(plan.result.originals.map(\.id)), ["a", "stack", "loose"])
    }

    func testFillOptions() {
        let (cards, all) = divider()
        var o = BinderFill.Options()
        o.splitStacks = false
        o.moveFiledElsewhere = true
        o.startPage = 2
        let plan = BinderFill.plan(cards, into: binder, all: all, options: o, newId: ids)
        let after = apply(plan.result, to: all)
        XCTAssertEqual(plan.stacksUnpocketed.map(\.id), ["stack"])
        XCTAssertEqual(after.first { $0.id == "stack" }?.place, PlaceRef(placeId: "b1"), "in the binder, no pocket")
        XCTAssertTrue(plan.placements.allSatisfy { $0.page == 2 }, "starts on page 3")
        XCTAssertEqual(after.first { $0.id == "other" }?.place?.placeId, "b1", "moved when asked")
        XCTAssertTrue(plan.result.minted.isEmpty)
        XCTAssertEqual(copies(after), copies(all))
    }

    func testAFullPageRollsOver() {
        let cards = (0..<11).map { card("c\($0)", "x\($0)") }
        let plan = BinderFill.plan(cards, into: binder, all: cards, options: .init(), newId: ids)
        XCTAssertEqual(plan.placements.last.map { "\($0.page).\($0.pocket)" }, "1.1")
    }

    // MARK: The binder check files the copy you have

    func testCheckFilesOwnedCopiesAndNeverDuplicates() {
        let all = [
            card("a", "A"),                                     // one copy, no place
            card("bb", "B", qty: 2, paid: 4),                   // a ×2, both in the binder photo
            card("c1", "C", condition: "NM"), card("c2", "C", condition: "LP"),   // which one?
            card("e", "E", place: PlaceRef(placeId: "b1", page: 3, pocket: 0)),  // already pocketed elsewhere
        ]
        func row(_ pocket: Int, _ seen: String) -> BinderCheckRow {
            BinderCheckRow(page: 0, pocket: pocket, seen: seen, expected: nil, result: .notLogged)
        }
        let rows = [row(0, "A"), row(1, "B"), row(2, "B"), row(3, "C"), row(4, "D"), row(5, "E")]
        let out = BinderCheck.fileOwned(rows, binder: "b1", entries: all, newId: ids)
        let after = apply(out.result, to: all)

        XCTAssertEqual(out.filed, ["0.0", "0.1", "0.2"])
        XCTAssertEqual(out.needsChoice, ["0.3"], "two different copies: the owner chooses")
        XCTAssertEqual(copies(after), copies(all), "filing never adds a card")
        XCTAssertEqual(after.first { $0.id == "a" }?.place, PlaceRef(placeId: "b1", page: 0, pocket: 0))
        XCTAssertEqual(Set(after.filter { $0.cardId == "B" }.compactMap { $0.place?.pocket }), [1, 2])
        XCTAssertEqual(after.filter { $0.cardId == "B" }.compactMap(\.pricePaid).reduce(0, +), 4, accuracy: 0.001)
        XCTAssertEqual(after.first { $0.id == "e" }?.place?.page, 3, "a copy already in a pocket isn't taken")
        XCTAssertNil(after.first { $0.cardId == "D" }, "a card that isn't in the tin isn't conjured")
        XCTAssertEqual(Set(out.result.originals.map(\.id)), ["a", "bb"])
    }

    func testCandidatesPreferThisBinderThenNowhereThenElsewhere() {
        let all = [card("x", "A", place: PlaceRef(placeId: "box")), card("y", "A"), card("z", "A", place: PlaceRef(placeId: "b1"))]
        XCTAssertEqual(BinderCheck.unpocketedCopies(of: "A", binder: "b1", entries: all).map(\.id), ["z", "y", "x"])
        XCTAssertFalse(BinderCheck.interchangeable(all), "kept in different places: ask")
    }

    // MARK: Undo, through the model

    @MainActor
    func testUndoPutsEverythingBack() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        defer { UserDefaults.standard.removeObject(forKey: "hasCards") }
        let store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        defer { try? store.close() }
        let model = CollectionModel(repository: InMemoryCollectionRepository(), store: store)
        await model.start()
        // The model hears about a write over an `AsyncStream`, whose reader comes back by way of
        // another thread. Counting turns raced it on a busy Mac, so this waits for the news itself.
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        }

        let gid = await model.createGroup(name: "Binder cards")
        let saved = await model.savePlace(binder)
        XCTAssertTrue(saved)
        for e in [card("a", "base1-1", group: gid), card("stack", "base1-2", qty: 3, paid: 9, group: gid)] {
            await model.saveEntry(e)
        }
        try await settle { model.allEntries.count == 2 && model.groups.contains { $0.id == gid } }
        let before = model.allEntries.sorted { $0.id < $1.id }
        let group = try XCTUnwrap(model.groups.first { $0.id == gid })

        let plan = model.binderFillPlan(divider: gid, binder: binder, options: .init())
        XCTAssertEqual(plan.placements.count, 4)
        await model.fillBinder(plan, binder: binder, divider: group, makeHome: true)
        try await settle { model.allEntries.count == 4 && model.groups.first { $0.id == gid }?.defaultPlaceId == "b1" }
        XCTAssertEqual(model.allEntries.count, 4)
        XCTAssertEqual(model.groups.first { $0.id == gid }?.defaultPlaceId, "b1")
        XCTAssertEqual(model.entries(atPlace: "b1").count, 4)

        await model.undoLastDelete()
        try await settle { model.allEntries.count == 2 && model.groups.first { $0.id == gid }?.defaultPlaceId == nil }
        XCTAssertEqual(model.allEntries.sorted { $0.id < $1.id }, before, "every card as it was, split copies gone")
        XCTAssertNil(model.groups.first { $0.id == gid }?.defaultPlaceId, "the divider's home is put back too")
    }
}
