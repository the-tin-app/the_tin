import XCTest
@testable import TheTin

/// Digital binders ride in the backup and the tin's own file as fields of a place (COPIES.md).
@MainActor
final class BinderBackupTests: XCTestCase {
    private struct TempStore: BackupStore {
        let dir: URL
        func containerURL() -> URL? { dir }
        func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }
        func write(_ data: Data, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        func rotate(_ url: URL, to prev: URL) {}
        func requestDownload(_ url: URL) {}
    }

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func repos(_ sub: String) throws -> (LocalCollectionRepository, LocalWantsRepository) {
        let base = dir.appendingPathComponent(sub, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return (LocalCollectionRepository(paths: CollectionPaths(fileURL: base.appendingPathComponent("collection.json"))),
                LocalWantsRepository(paths: WantsPaths(fileURL: base.appendingPathComponent("wants.json"))))
    }

    private func service(_ col: LocalCollectionRepository, _ wants: LocalWantsRepository) -> BackupService {
        BackupService(store: TempStore(dir: dir.appendingPathComponent("icloud", isDirectory: true)),
                      collection: col, wants: wants, uid: "local",
                      photos: PhotoStore(root: dir.appendingPathComponent("photos")),
                      defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
    }

    private func places(_ repo: LocalCollectionRepository) async -> [Place] {
        for await v in repo.placesStream() { return v }
        return []
    }

    private let binder = Place(id: "b", name: "Eeveelutions", kind: .binder, shape: BinderShape(rows: 2, cols: 2), sortOrder: 0,
                               createdAt: Date(timeIntervalSince1970: 0),
                               plan: PocketPlan([PlannedCard(cardId: "swsh7-94"), nil, PlannedCard(cardId: "sv1-1", variant: "reverseHolo")]),
                               cover: BinderCover(color: 2, cardId: "swsh7-94"), pages: 3, digital: true)

    func testABinderSurvivesBackupAndRestore() async throws {
        let (colA, wantsA) = try repos("a")
        try await colA.savePlace(binder)
        await service(colA, wantsA).backUpNow()

        let (colB, wantsB) = try repos("b")
        let b = service(colB, wantsB)
        try await b.performRestore(snapshot: try await b.loadBackup())
        let restored = await places(colB)
        XCTAssertEqual(restored, [binder])
    }

    func testABinderSurvivesARelaunch() async throws {
        let (col, _) = try repos("a")
        try await col.savePlace(binder)
        let (again, _) = try repos("a")
        let reloaded = await places(again)
        XCTAssertEqual(reloaded, [binder])
    }

    /// A backup as 1.0.8 (build 65) writes it.
    func testABackupFromTheLiveAppStillRestores() async throws {
        let json = """
        {"schemaVersion":5,"exportedAt":"2026-12-30T12:00:00Z","groups":[],"wanted":["sv1-25"],
         "entries":[{"id":"e1","cardId":"sv1-1","groupId":"","qty":1,"condition":"NM","addedAt":"2026-12-01T00:00:00Z",
                     "place":{"placeId":"p1","page":0,"pocket":4}}],
         "places":[{"id":"p1","name":"Binder 1","kind":"binder","shape":{"rows":3,"cols":3},"sortOrder":0,
                    "createdAt":"2026-12-01T00:00:00Z"}]}
        """
        let icloud = dir.appendingPathComponent("icloud", isDirectory: true)
        try FileManager.default.createDirectory(at: icloud, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: icloud.appendingPathComponent(BackupService.fileName))

        let (col, wants) = try repos("a")
        let s = service(col, wants)
        try await s.performRestore(snapshot: try await s.loadBackup())
        let restored = await places(col)
        let place = try XCTUnwrap(restored.first)
        XCTAssertFalse(place.isDigitalOnly, "a binder made before 1.0.9 is a real one")
        var entries: [CollectionEntry] = []
        for await v in col.entriesStream() { entries = v; break }
        let pockets = BinderPages.pockets(place, entries: entries)
        XCTAssertEqual(pockets[4].copy?.id, "e1")
        XCTAssertTrue(pockets[4].isFiled)
    }

    /// Launch deletes photo folders nothing refers to, and a restore fetches the ones something does.
    func testCoverPhotosAreKeptWithTheCardPhotos() {
        var withPhoto = binder; withPhoto.cover?.photo = "cover.jpg"
        XCTAssertEqual(PhotoStore.needed(from: [], places: [withPhoto]), ["b": ["cover.jpg"]])
        XCTAssertTrue(PhotoStore.needed(from: [], places: [binder]).isEmpty)
    }

    func testEditingAPlanTwiceKeepsBothCards() async throws {
        let (col, _) = try repos("a")
        try await col.savePlace(Place(id: "b", name: "B", kind: .binder, shape: .default, sortOrder: 0, createdAt: Date(), digital: true))
        let model = CollectionModel(repository: col, store: try FixtureCatalog.make())
        await model.start()
        try await waitUntil { model.place("b") != nil }
        await model.editPlan(of: "b") { $0.place(PlannedCard(cardId: "sv1-1"), at: 0) }
        try await waitUntil { model.place("b")?.plan?[0] != nil }
        await model.editPlan(of: "b") { $0.place(PlannedCard(cardId: "sv1-25"), at: 1) }
        try await waitUntil { model.place("b")?.plan?[1] != nil }
        XCTAssertEqual(model.place("b")?.plan?.cardCount, 2)
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }
}
