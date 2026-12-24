import XCTest
@testable import TheTin

/// The physical-copy record (COPIES.md): new fields on CollectionEntry, places in collection.json,
/// and the compatibility rules that keep every existing tin and backup loading.
@MainActor
final class PhysicalCopyTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func entry(_ id: String = "e1", group: String = "", qty: Int = 1) -> CollectionEntry {
        CollectionEntry(id: id, cardId: "swsh7-215", groupId: group, qty: qty, condition: "NM", grade: nil,
                        pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0))
    }

    private func place(_ id: String = "p1", kind: PlaceKind = .binder) -> Place {
        Place(id: id, name: "Binder 1", kind: kind, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0,
              createdAt: Date(timeIntervalSince1970: 0))
    }

    private func first<T>(_ stream: AsyncStream<T>) async -> T? { for await v in stream { return v }; return nil }

    // MARK: Compatibility

    /// A collection.json exactly as the shipping app writes it today must load unchanged.
    func testAPreCopiesCollectionFileStillLoads() async throws {
        let url = dir.appendingPathComponent("collection.json")
        let legacy = #"{"groups":[{"id":"g","name":"Binder","sortOrder":0,"createdAt":0}],"entries":[{"id":"e1","cardId":"swsh7-215","groupId":"g","qty":2,"condition":"NM","grade":"psa9","addedAt":0,"forTrade":true}]}"#
        try Data(legacy.utf8).write(to: url)
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))
        let entries = await first(repo.entriesStream()) ?? []
        XCTAssertEqual(entries.count, 1)
        XCTAssertNil(entries[0].place)
        XCTAssertEqual(entries[0].graderValue, .psa, "a legacy graded row is PSA")
        let places = await first(repo.placesStream())
        XCTAssertEqual(places, [])
        // And writing something unrelated adds no places key.
        try await repo.renameGroup(id: "g", name: "Binder A")
        XCTAssertFalse(String(data: try Data(contentsOf: url), encoding: .utf8)!.contains("places"))
    }

    func testNewFieldsRoundTripThroughTheFile() async throws {
        let url = dir.appendingPathComponent("collection.json")
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))
        try await repo.savePlace(place())
        var e = entry()
        e.place = PlaceRef(placeId: "p1", page: 2, pocket: 4)
        e.grade = "psa10"; e.grader = "tag"; e.gradeLabel = "Pristine 10 · 994"; e.certNumber = "A1234"
        e.note = "From my nephew, Christmas 2026"; e.copyId = "TT-7K3M-Q9XD"; e.openedFrom = "box1"
        e.events = [CopyEvent(kind: .sentForGrading, at: Date(timeIntervalSince1970: 10), grader: "tag",
                              feeUsd: 25, predicted: "psa9")]
        try await repo.addEntry(e)
        let reopened = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))
        let back = await first(reopened.entriesStream())?.first
        XCTAssertEqual(back, e)
        XCTAssertEqual(back?.graderValue, .tag)
        XCTAssertTrue(back?.isAwayForGrading == true)
        let reopenedPlaces = await first(reopened.placesStream())
        XCTAssertEqual(reopenedPlaces, [place()])
    }

    func testUnknownValuesFromANewerBuildDecodeSafely() throws {
        let json = #"{"id":"p","name":"Vault","kind":"vault","sortOrder":0,"createdAt":0}"#
        XCTAssertEqual(try JSONDecoder().decode(Place.self, from: Data(json.utf8)).kind, .other)
        let ev = #"{"kind":"insured","at":0}"#
        XCTAssertEqual(try JSONDecoder().decode(CopyEvent.self, from: Data(ev.utf8)).kind, .note)
        XCTAssertEqual(try JSONDecoder().decode(GradingCompany.self, from: Data(#""ags""#.utf8)), .other)
    }

    // MARK: Stacks and copies

    func testPerCopyFactsSplitAStackButAShelfDoesNot() {
        var a = entry("a"), b = entry("b")
        XCTAssertTrue(a.isSameCopy(as: b))
        a.place = PlaceRef(placeId: "box"); b.place = PlaceRef(placeId: "box")
        XCTAssertTrue(a.isSameCopy(as: b), "two energies in the same storage box are still a stack")
        b.place = PlaceRef(placeId: "other box")
        XCTAssertFalse(a.isSameCopy(as: b), "different places are different stacks")
        for setFact in [{ (e: inout CollectionEntry) in e.place = PlaceRef(placeId: "box", page: 0, pocket: 3) },
                        { $0.note = "story" }, { $0.certNumber = "123" }, { $0.copyId = CopyID.make() },
                        { $0.openedFrom = "box1" },
                        { $0.events = [CopyEvent(kind: .moved, at: Date())] }] {
            var c = entry("c"); c.place = PlaceRef(placeId: "box")
            setFact(&c)
            XCTAssertTrue(c.hasAcquisitionDetail)
            XCTAssertFalse(c.isSameCopy(as: a))
        }
        var psa = entry("p"), tag = entry("t")
        psa.grade = "psa9"; tag.grade = "psa9"; tag.grader = "tag"
        XCTAssertFalse(psa.isSameCopy(as: tag), "a PSA 9 and a TAG 9 are not the same thing")
        XCTAssertTrue(a.note == nil && (entry().note ?? "").isEmpty, "an empty note doesn't split")
    }

    // MARK: Places in the repository

    func testUndoAndRestoreKeepPlacesAndDeletingAPlaceClearsItsCards() async throws {
        for repo in [LocalCollectionRepository(paths: CollectionPaths(fileURL: dir.appendingPathComponent(UUID().uuidString)))
                     as CollectionRepository, InMemoryCollectionRepository()] {
            try await repo.savePlace(place("p1"))
            try await repo.savePlace(place("p2", kind: .display))
            var e = entry(); e.place = PlaceRef(placeId: "p1", page: 0, pocket: 0)
            var f = entry("f"); f.place = PlaceRef(placeId: "p2")
            try await repo.replaceAll(groups: [], entries: [e, f], sealed: [])
            let afterReplace = await first(repo.placesStream())
            XCTAssertEqual(afterReplace?.map(\.id), ["p1", "p2"], "replaceAll must not delete places")
            try await repo.deletePlace(id: "p1")
            let entries = await first(repo.entriesStream()) ?? []
            XCTAssertNil(entries.first { $0.id == "e1" }?.place)
            XCTAssertEqual(entries.first { $0.id == "f" }?.place?.placeId, "p2")
            let places = await first(repo.placesStream())
            XCTAssertEqual(places?.map(\.id), ["p2"])
        }
    }

    func testBackupCarriesPlacesAndAnOlderBackupLeavesThemAlone() async throws {
        let repo = InMemoryCollectionRepository()
        try await repo.savePlace(place())
        let service = BackupService(store: NoStore(), collection: repo, wants: InMemoryWantsRepository(), uid: "u",
                                    defaults: UserDefaults(suiteName: "t-\(UUID().uuidString)")!)
        var v4 = BackupSnapshot(exportedAt: Date(), groups: [], entries: [entry()], wanted: [])
        v4.places = nil
        try await service.performRestore(snapshot: v4)
        XCTAssertEqual(repo.places.map(\.id), ["p1"], "a v4 backup says nothing about places")
        var v5 = v4; v5.places = [place("p9", kind: .storage)]
        try await service.performRestore(snapshot: v5)
        XCTAssertEqual(repo.places.map(\.id), ["p9"])
        // Encode/decode keeps them.
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(BackupSnapshot.self, from: enc.encode(v5)).places?.first?.kind, .storage)
        XCTAssertEqual(BackupSnapshot(exportedAt: Date(), groups: [], entries: [], wanted: []).schemaVersion, 5)
    }

    // MARK: Copy IDs

    func testCopyIDsAreReadableAndForgiving() {
        XCTAssertEqual(CopyID.format([0, 0, 0, 0, 0]), "TT-0000-0000")
        XCTAssertEqual(CopyID.format([0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), "TT-ZZZZ-ZZZZ")
        let id = CopyID.make()
        XCTAssertNotNil(id.range(of: #"^TT-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$"#, options: .regularExpression))
        XCTAssertEqual(CopyID.normalize(id.lowercased()), id)
        XCTAssertEqual(CopyID.normalize("tt 7k3m q9xd"), "TT-7K3M-Q9XD")
        XCTAssertEqual(CopyID.normalize("TT-7K3M-Q9XO"), "TT-7K3M-Q9X0", "O reads as zero")
        XCTAssertNil(CopyID.normalize("TT-7K3M-Q9X"))
        XCTAssertNil(CopyID.normalize("TT-7K3M-Q9XU"), "U is not in the alphabet")
        XCTAssertEqual(Set((0..<200).map { _ in CopyID.make() }).count, 200)
    }

    func testAwayForGradingFollowsTheLastGradingEvent() {
        var e = entry()
        XCTAssertFalse(e.isAwayForGrading)
        e.events = [CopyEvent(kind: .sentForGrading, at: Date(timeIntervalSince1970: 1)),
                    CopyEvent(kind: .moved, at: Date(timeIntervalSince1970: 2))]
        XCTAssertTrue(e.isAwayForGrading)
        e.events?.append(CopyEvent(kind: .returnedFromGrading, at: Date(timeIntervalSince1970: 3), result: "psa10"))
        XCTAssertFalse(e.isAwayForGrading)
    }
}

private struct NoStore: BackupStore {
    func containerURL() -> URL? { nil }
    func read(_ url: URL) throws -> Data { throw BackupError.missing }
    func write(_ data: Data, to url: URL) throws {}
    func rotate(_ url: URL, to prev: URL) {}
    func requestDownload(_ url: URL) {}
}
