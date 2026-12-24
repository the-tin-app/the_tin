import XCTest
@testable import TheTin

/// Sync and the physical-copies records (COPIES.md): places travel, a card's history travels, and
/// a build that doesn't know a newer build's kinds or fields passes them on instead of erasing them.
@MainActor
final class SyncCopiesTests: XCTestCase {
    let keys = SyncCrypto.derive(root: Data(repeating: 9, count: 32))

    func entry(_ id: String, card: String) -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: "", qty: 1, condition: "nm", grade: nil, pricePaid: 4,
                        acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 10))
    }

    func tin(_ server: FakeSyncServer) -> (InMemoryCollectionRepository, SyncEngine) {
        let repo = InMemoryCollectionRepository()
        let engine = SyncEngine(state: SyncState.fresh(), keys: keys, transport: FakeSyncTransport(server: server),
                                local: RepositorySyncLocal(collection: repo, wants: InMemoryWantsRepository(),
                                                           setGoals: nil, uid: "u"))
        return (repo, engine)
    }

    func testPlacesPocketsAndHistoryReachTheOtherDevice() async throws {
        let server = FakeSyncServer()
        let (repoA, a) = tin(server), (repoB, b) = tin(server)
        let binder = Place(id: "p1", name: "Base binder", kind: .binder, shape: BinderShape(rows: 3, cols: 3),
                           sortOrder: 0, createdAt: Date(timeIntervalSince1970: 1))
        try await repoA.savePlace(binder)
        var card = entry("e1", card: "base1-4")
        card.place = PlaceRef(placeId: "p1", page: 0, pocket: 4)
        card.copyId = "TT-ABCD-EFGH"
        card.events = [CopyEvent(kind: .sentForGrading, at: Date(timeIntervalSince1970: 100), grader: "psa", feeUsd: 25),
                       CopyEvent(kind: .returnedFromGrading, at: Date(timeIntervalSince1970: 200), grader: "psa", result: "psa9")]
        try await repoA.addEntry(card)

        try await a.run(); try await b.run()
        XCTAssertEqual(repoB.places, [binder])
        XCTAssertEqual(repoB.entries.first?.place, card.place)
        XCTAssertEqual(repoB.entries.first?.copyId, "TT-ABCD-EFGH")
        XCTAssertEqual(repoB.entries.first?.events, card.events)

        // Deleting the binder on B clears the pocket from its card; both changes reach A.
        try await repoB.deletePlace(id: "p1")
        try await b.run(); try await a.run()
        XCTAssertTrue(repoA.places.isEmpty)
        XCTAssertNil(repoA.entries.first?.place)
        XCTAssertEqual(repoA.entries.first?.events?.count, 2, "history is untouched by the move")
    }

    func testAKindThisBuildDoesNotKnowIsKeptAndPassedOnButNotApplied() async throws {
        // A newer build's segment: one card and one record of a kind invented later.
        let server = FakeSyncServer()
        let future = "seg/\(String(repeating: "N", count: 22))/0000000001"
        let card = SyncCodec.string(entry("e1", card: "base1-4"))!
        let json = """
        {"dev":"\(String(repeating: "N", count: 22))","kind":"seg","seq":1,"v":1,"recs":[
         {"k":"entry","id":"e1","clk":{"t":5,"c":0,"d":"N"},"v":\(String(data: try JSONEncoder().encode(card), encoding: .utf8)!)},
         {"k":"deck","id":"d1","clk":{"t":6,"c":0,"d":"N"},"v":"{\\"name\\":\\"Charizard deck\\"}"}]}
        """
        try server.put(future, SyncCrypto.seal(Data(json.utf8), name: future, keys: keys))

        let (repo, older) = tin(server)
        try await older.run()
        XCTAssertEqual(repo.entries.map(\.id), ["e1"], "the segment still decodes and the card arrives")
        XCTAssertEqual(older.state.records["deck/d1"]?.v, "{\"name\":\"Charizard deck\"}", "kept in the merged state")

        // Its snapshot carries the unknown record, so a device that joins later still gets it.
        let compacting = SyncEngine(state: older.state, keys: keys, transport: FakeSyncTransport(server: server),
                                    local: RepositorySyncLocal(collection: repo, wants: InMemoryWantsRepository(),
                                                               setGoals: nil, uid: "u"),
                                    compactAfter: 0)
        try await repo.updateEntry({ var e = repo.entries[0]; e.qty = 2; return e }())
        try await compacting.run()
        let snap = "snap/\(older.state.device)"
        let doc = try SyncDocument.decode(SyncCrypto.open(server.objects[snap]!.blob, name: snap, keys: keys))
        XCTAssertTrue(doc.recs.contains { $0.key == "deck/d1" })
    }

    func testAFieldThisBuildDoesNotKnowSurvivesALocalEdit() async throws {
        let server = FakeSyncServer()
        let (repoNew, newer) = tin(server), (repoOld, older) = tin(server)
        try await repoNew.addEntry(entry("e1", card: "base1-4"))
        try await newer.run()
        // Rewrite what the newer device sent as if a later build had added a field to the card.
        let key = "entry/e1"
        var rec = newer.state.records[key]!
        var object = try JSONSerialization.jsonObject(with: Data(rec.v!.utf8)) as! [String: Any]
        object["sleeveColour"] = "red"
        rec.v = String(data: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), encoding: .utf8)
        rec.clk.t += 1
        let name = "seg/\(newer.state.device)/0000000099"
        let doc = SyncDocument(kind: "seg", dev: newer.state.device, seq: 99, recs: [rec])
        try server.put(name, SyncCrypto.seal(try doc.encoded(), name: name, keys: keys))

        try await older.run()
        XCTAssertEqual(repoOld.entries.map(\.id), ["e1"])
        // The older device edits the card. What it uploads must still say "red".
        var e = repoOld.entries[0]; e.qty = 5
        try await repoOld.updateEntry(e)
        try await older.run()
        let sent = older.state.records[key]!.v!
        let sentObject = try JSONSerialization.jsonObject(with: Data(sent.utf8)) as! [String: Any]
        XCTAssertEqual(sentObject["sleeveColour"] as? String, "red")
        XCTAssertEqual(sentObject["qty"] as? Int, 5)
        // And clearing a field this build DOES know is a real edit, not something to put back.
        e.pricePaid = nil
        try await repoOld.updateEntry(e)
        try await older.run()
        let cleared = try JSONSerialization.jsonObject(with: Data(older.state.records[key]!.v!.utf8)) as! [String: Any]
        XCTAssertNil(cleared["pricePaid"])
        XCTAssertEqual(cleared["sleeveColour"] as? String, "red")
    }
}
