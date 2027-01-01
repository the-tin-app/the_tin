import XCTest
@testable import TheTin

/// Tags on a copy: "mark which cards were a part of my OG collection without having to stick them
/// in their own separate tin" (App Store review, December 2026).
@MainActor
final class CardTagsTests: XCTestCase {
    private func entry(_ id: String, card: String = "swsh7-215", qty: Int = 1, tags: [String] = [],
                       soldAt: Date? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: "", qty: qty, condition: "NM", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                addedAt: Date(timeIntervalSince1970: 0), soldAt: soldAt)
        e.tags = CardTags.make(tags)
        return e
    }

    // MARK: The words

    func testMakeTidiesDeduplicatesAndSorts() {
        XCTAssertEqual(CardTags.make(["  Sell   first ", "og collection", "OG Collection", "\n"])?.names,
                       ["og collection", "Sell first"])
        XCTAssertNil(CardTags.make(["", "  "]), "an untagged copy stores nothing")
        XCTAssertEqual(CardTags.make([String(repeating: "x", count: 90)])?.names.first?.count, CardTags.maxLength)
    }

    /// Typed again in another case, it joins the tag already there.
    func testMakeUsesTheSpellingAlreadyInTheTin() {
        XCTAssertEqual(CardTags.make(["og collection", "New"], known: ["OG collection"])?.names,
                       ["New", "OG collection"])
    }

    func testUsedListsEachTagOnceInItsCommonestSpelling() {
        let entries = [entry("a", tags: ["OG"]), entry("b", tags: ["og", "Grail hunt"]), entry("c", tags: ["OG"])]
        XCTAssertEqual(CardTags.used(in: entries), ["Grail hunt", "OG"])
        XCTAssertTrue(entries[1].hasTag("OG"))
        XCTAssertFalse(entry("d").hasTag("OG"))
    }

    // MARK: Files

    func testAnEntryWithoutTagsReadsAndWritesAsBefore() throws {
        let old = #"{"id":"e","cardId":"c","groupId":"","qty":1,"addedAt":0}"#
        let e = try JSONDecoder().decode(CollectionEntry.self, from: Data(old.utf8))
        XCTAssertNil(e.tags)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(e), as: UTF8.self).contains("tags"))
    }

    func testTagsAreAPlainArrayOnDisk() throws {
        let data = try JSONEncoder().encode(entry("e", tags: ["OG collection"]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tags"] as? [String], ["OG collection"])
        XCTAssertEqual(try JSONDecoder().decode(CollectionEntry.self, from: data).tagNames, ["OG collection"])
    }

    /// A file this build can't decode is treated as an empty tin, so a tag in a shape nobody has
    /// invented yet must cost that tag and nothing else.
    func testUnreadableTagsDoNotCostTheCard() throws {
        for shape in [#"[{"name":"OG","colour":"red"}]"#, #""OG""#, "7", "null"] {
            let json = #"{"id":"e","cardId":"c","groupId":"","qty":3,"addedAt":0,"tags":\#(shape)}"#
            let e = try JSONDecoder().decode(CollectionEntry.self, from: Data(json.utf8))
            XCTAssertEqual(e.qty, 3, shape)
            XCTAssertEqual(e.tagNames, [], shape)
        }
    }

    func testTagsSurviveARelaunch() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try await LocalCollectionRepository(paths: CollectionPaths(fileURL: url)).addEntry(entry("e", tags: ["OG"]))
        for await entries in LocalCollectionRepository(paths: CollectionPaths(fileURL: url)).entriesStream() {
            XCTAssertEqual(entries.first?.tagNames, ["OG"]); break
        }
    }

    func testTagsSurviveABackupFile() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601; decoder.dateDecodingStrategy = .iso8601
        var group = CardGroup(id: "g", name: "OG", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 0),
                              rule: DividerRule())
        group.ruleTag = "OG"
        let snapshot = BackupSnapshot(exportedAt: Date(timeIntervalSince1970: 0), groups: [group],
                                      entries: [entry("e", tags: ["OG"])], wanted: [])
        XCTAssertEqual(try decoder.decode(BackupSnapshot.self, from: encoder.encode(snapshot)), snapshot)
    }

    // MARK: Sync

    /// What 1.0.8 does to a card from 1.0.9: it can't read the tag, someone changes the quantity on
    /// it, and what it sends back must still carry the tag. The stand-in is a type that knows the
    /// quantity and not the tag.
    func testATagSurvivesAnEditOnAnOlderBuild() throws {
        struct OlderEntry: Codable { var id: String; var qty: Int }
        let held = try XCTUnwrap(SyncCodec.string(entry("e", tags: ["OG"])))
        var older = try XCTUnwrap(SyncCodec.value(OlderEntry.self, held))
        older.qty = 4
        let sent = SyncCodec.carryingUnknownFields(OlderEntry.self, local: try XCTUnwrap(SyncCodec.string(older)), held: held)
        let back = try XCTUnwrap(SyncCodec.value(CollectionEntry.self, sent))
        XCTAssertEqual(back.qty, 4)
        XCTAssertEqual(back.tagNames, ["OG"])
    }

    /// And on this build, taking the last tag off is an edit, not a field to put back.
    func testTakingTheLastTagOffIsSent() throws {
        let held = try XCTUnwrap(SyncCodec.string(entry("e", tags: ["OG"])))
        let sent = SyncCodec.carryingUnknownFields(CollectionEntry.self,
                                                   local: try XCTUnwrap(SyncCodec.string(entry("e"))), held: held)
        XCTAssertNil(try XCTUnwrap(SyncCodec.value(CollectionEntry.self, sent)).tags)
    }

    /// Why `ruleTag` sits on the divider and not inside its rule: renaming it on 1.0.8 keeps it.
    func testASmartDividersTagSurvivesARenameOnAnOlderBuild() throws {
        struct OlderGroup: Codable { var id: String; var name: String; var sortOrder: Int; var createdAt: Date; var rule: DividerRule? }
        var group = CardGroup(id: "g", name: "OG", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 0),
                              rule: DividerRule())
        group.ruleTag = "OG"
        let held = try XCTUnwrap(SyncCodec.string(group))
        var older = try XCTUnwrap(SyncCodec.value(OlderGroup.self, held))
        older.name = "From the attic"
        let sent = SyncCodec.carryingUnknownFields(OlderGroup.self, local: try XCTUnwrap(SyncCodec.string(older)), held: held)
        let back = try XCTUnwrap(SyncCodec.value(CardGroup.self, sent))
        XCTAssertEqual(back.name, "From the attic")
        XCTAssertEqual(back.ruleTag, "OG")
    }

    // MARK: CSV

    func testCSVRoundTripsTags() throws {
        let store = try FixtureCatalog.make()
        defer { try? store.close() }
        let tagged = entry("a", tags: ["Dad, 1999", #"The "good" ones"#, "a;b"])
        let csv = CollectionCSV.export(entries: [tagged, entry("b", card: "sv1-25")], groups: [], cards: [:],
                                       sets: [:], prices: [:])
        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: CardMatcher(store: store))
        XCTAssertEqual(result.entries.map(\.tagNames), [["a,b", "Dad, 1999", #"The "good" ones"#], []])
        XCTAssertNil(result.entries.last?.tags)
    }

    func testAnExportFromBeforeTagsImportsWithNone() throws {
        let store = try FixtureCatalog.make()
        defer { try? store.close() }
        let result = try CollectionCSVImport.importCSV("card_id,qty\nswsh7-215,2\n", matcher: CardMatcher(store: store))
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertNil(result.entries.first?.tags)
    }

    // MARK: Stacks

    func testOnlyCopiesWithTheSameTagsStack() {
        XCTAssertFalse(entry("a", tags: ["OG"]).isSameCopy(as: entry("b")))
        XCTAssertTrue(entry("a", tags: ["OG"]).isSameCopy(as: entry("b", tags: ["og"])))
        XCTAssertTrue(entry("a").isSameCopy(as: entry("b")))
    }

    func testACopySplitOffAStackKeepsItsTags() {
        let split = CopySplit.takeOne(from: entry("a", qty: 3, tags: ["OG"]), newId: "new")
        XCTAssertEqual(split.one.tagNames, ["OG"])
        XCTAssertEqual(split.rest?.tagNames, ["OG"])
    }

    // MARK: Many at once

    func testBulkAddKeepsTheTagsAlreadyThere() {
        let edit = BulkEdit(addTags: ["OG"])
        XCTAssertFalse(edit.isEmpty)
        let rows = [entry("a", tags: ["Sell first"]), entry("b", card: "sv1-25"),
                    entry("c", card: "ex6-58", soldAt: Date())]
        let (updated, deleted) = edit.apply(to: rows)
        XCTAssertEqual(updated.map(\.tagNames), [["OG", "Sell first"], ["OG"]])
        XCTAssertEqual(deleted, [])
        XCTAssertEqual(edit.overwrites(in: rows), 0, "adding a tag replaces nothing")
        XCTAssertEqual(edit.untags(in: rows), 0)
    }

    func testBulkRemoveTakesOffOnlyTheNamedTag() {
        let edit = BulkEdit(removeTags: ["OG"])
        let rows = [entry("a", tags: ["OG", "Sell first"]), entry("b", card: "sv1-25", tags: ["Sell first"]),
                    entry("c", card: "ex6-58", tags: ["og"])]
        XCTAssertEqual(edit.untags(in: rows), 2)
        let (updated, _) = edit.apply(to: rows)
        XCTAssertEqual(updated.map(\.tagNames), [["Sell first"], ["Sell first"], []])
        XCTAssertNil(updated[2].tags)
    }

    // MARK: Finding them again

    func testFilterByTagIsAboutTheCopyNotTheCard() {
        var f = TinFilter()
        f.tag = "OG"
        XCTAssertTrue(f.isActive)
        XCTAssertEqual(f.summary, "Tagged OG")
        XCTAssertTrue(f.admits(entry("a", tags: ["og"]), card: nil), "a card missing from the catalog still has its tag")
        XCTAssertFalse(f.admits(entry("b"), card: nil))
        f.type = "Fire"
        XCTAssertFalse(f.admits(entry("a", tags: ["OG"]), card: nil), "the printed facets still apply")
        XCTAssertEqual(TinFilter.options(for: [], entries: [entry("a", tags: ["OG"])]).tags, ["OG"])
    }

    func testSmartDividerByTag() {
        var byTag = CardGroup(id: "t", name: "OG", sortOrder: 0, createdAt: .distantPast, rule: DividerRule())
        byTag.ruleTag = "OG"
        var both = CardGroup(id: "b", name: "OG over $50", sortOrder: 1, createdAt: .distantPast,
                             rule: DividerRule(minValueUsd: 50))
        both.ruleTag = "OG"
        let entries = [entry("cheap", tags: ["OG"]), entry("dear", tags: ["og"]), entry("other")]
        let values = ["cheap": 2.0, "dear": 80, "other": 90]
        let m = SmartDividers.members(groups: [byTag, both], entries: entries, cards: [:], value: { values[$0.id] })
        XCTAssertEqual(m["t"]?.map(\.id), ["cheap", "dear"])
        XCTAssertEqual(m["b"]?.map(\.id), ["dear"])
    }

    func testSearchFindsATagOnTheCopyThatHasIt() throws {
        let store = try FixtureCatalog.make()
        defer { try? store.close() }
        let index = CardSearchIndex()
        XCTAssertFalse(index.matches(entry("b"), query: "attic", store: store))
        XCTAssertTrue(index.matches(entry("a", tags: ["From the attic"]), query: "attic", store: store))
        XCTAssertFalse(index.matches(entry("b"), query: "attic", store: store), "not remembered for the card")
    }

    // MARK: Private

    func testTagsNeverReachAPublishedRecordOrASharedList() async throws {
        let secret = "Insured at work"
        let e = CopyPublishing.issueID(entry("a", tags: [secret]))
        let record = try CopyPublishing.record(for: e, cardName: "Rayquaza VMAX", setName: nil, pulledFrom: nil)
        XCTAssertFalse(String(decoding: try record.encoded().gunzipped(), as: UTF8.self).contains(secret))

        let store = try FixtureCatalog.make()
        defer { try? store.close(); UserDefaults.standard.removeObject(forKey: "hasCards") }
        let repo = InMemoryCollectionRepository()
        let model = CollectionModel(repository: repo, store: store)
        await model.start()
        var up = entry("a", tags: [secret]); up.forTrade = true
        await model.saveEntry(up)
        await caughtUp(model, with: repo)
        XCTAssertEqual(model.usedTags, [secret])
        let shared = ShareItems.collection(model, store: store) + ShareItems.trades(model, store: store)
        XCTAssertEqual(shared.count, 2)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(shared), as: UTF8.self).contains(secret))
    }
}

/// Which writes count as getting a card: the wishlist's switch and the questions both hang off it.
@MainActor
final class AcquiredHookTests: XCTestCase {
    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!
    private var got: [String] = []
    private var copies: [AcquiredCopy] = []

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        store = try FixtureCatalog.make()
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        await model.start()
        got = []
        copies = []
        model.onAcquired = { [unowned self] in self.got.append($0.cardId); self.copies.append($0) }
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "hasCards")
        try store?.close()
    }

    private func entry(_ id: String, card: String = "swsh7-215", qty: Int = 1) -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: "", qty: qty, condition: "NM", grade: nil,
                        pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date())
    }

    private func draft(_ card: String) -> ScanDraft {
        ScanDraft(id: UUID().uuidString, cardId: card, variant: .holo, condition: .nm, qty: 1,
                  addedAt: Date(), priceUsdSnapshot: nil)
    }

    private func settle() async { await caughtUp(model, with: repo) }

    func testEveryWayOfAddingACardCounts() async throws {
        await model.saveEntry(entry("new"))
        await settle()
        await model.saveEntry(entry("folds"))                     // folds into the row above
        await settle()
        XCTAssertEqual(model.entries.count, 1)
        await model.addCopy(try XCTUnwrap(model.entries.first))   // "Add another copy"
        XCTAssertEqual(got, ["swsh7-215", "swsh7-215", "swsh7-215"])
        XCTAssertEqual(copies.map(\.entryId), ["new", "new", "new"], "the row it joined, not the one that never was")
        XCTAssertEqual(copies.map(\.count), [1, 1, 1])

        got = []
        let filed = await model.commitScans([draft("sv1-25"), draft("ex6-58")], to: .tin)
        XCTAssertEqual(filed.count, 2)
        XCTAssertEqual(got.sorted(), ["ex6-58", "sv1-25"])
    }

    func testEditsImportsSalesAndUndoDoNotCount() async throws {
        await model.saveEntry(entry("a", qty: 2))
        await settle()
        got = []

        var e = try XCTUnwrap(model.entries.first)
        e.condition = "LP"; e.tags = CardTags.make(["OG"]); e.qty = 1
        await model.saveEntry(e)
        await model.addEntries([entry("csv", card: "sv1-25")])
        await settle()
        await model.markSold(e, on: Date(), for: 5)
        await settle()
        await model.markUnsold(try XCTUnwrap(model.soldEntries.first))
        await settle()
        await model.deleteEntry(id: "a")
        await settle()
        await model.undoLastDelete()
        await settle()
        XCTAssertEqual(Set(model.entries.map(\.id)), ["a", "csv"])
        XCTAssertEqual(got, [], "none of these is a card you just got")
    }
}
