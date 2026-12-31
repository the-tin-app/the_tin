import XCTest
@testable import TheTin

/// Tags, deck boxes and digital binders were built separately. One backup has to carry all three,
/// on the same card, and give them all back.
@MainActor
final class Release109BackupTests: XCTestCase {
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

    private func first<T>(_ s: AsyncStream<T>) async -> T? { for await v in s { return v }; return nil }

    func testOneBackupHoldsTagsDecksAndBinders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func device(_ name: String) -> (LocalCollectionRepository, BackupService) {
            let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: dir.appendingPathComponent("\(name).json")))
            let wants = LocalWantsRepository(paths: WantsPaths(fileURL: dir.appendingPathComponent("\(name)-wants.json")))
            return (repo, BackupService(store: TempStore(dir: dir.appendingPathComponent("icloud", isDirectory: true)),
                                        collection: repo, wants: wants, uid: "local",
                                        photos: PhotoStore(root: dir.appendingPathComponent("photos")),
                                        defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!))
        }

        let made = Date(timeIntervalSince1970: 1_800_000_000)
        var deck = CardGroup(id: "deck", name: "Zard", sortOrder: 0, createdAt: made)
        deck.deck = DeckBox(cover: "sv3-125", color: 2, list: [DeckLine(cardId: "sv3-125", qty: 3)])
        var smart = CardGroup(id: "smart", name: "Old collection", sortOrder: 1, createdAt: made)
        smart.rule = DividerRule()
        smart.ruleTag = "OG collection"
        // One copy that is in a deck box, in a binder's pocket and tagged, all at once.
        var copy = CollectionEntry(id: "e1", cardId: "sv3-125", groupId: "deck", qty: 1, addedAt: made)
        copy.tags = CardTags.make(["OG collection", "Gift"])
        copy.place = PlaceRef(placeId: "b", page: 0, pocket: 1)
        let binder = Place(id: "b", name: "Shelf", kind: .binder, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0, createdAt: made,
                           plan: PocketPlan([nil, PlannedCard(cardId: "sv3-125")]), cover: BinderCover(color: 1), pages: 4)

        // A display case lays cards out with the same fields, at sizes no binder page has.
        let shelf = Place(id: "c", name: "Glass case", kind: .display, shape: DisplayCase.grid(rows: 1, cols: 8), sortOrder: 1,
                          createdAt: made, plan: PocketPlan([PlannedCard(cardId: "sv3-125")]))

        let (a, backupA) = device("a")
        try await a.replaceAll(groups: [deck, smart], entries: [copy], sealed: [])
        try await a.savePlace(binder)
        try await a.savePlace(shelf)
        await backupA.backUpNow()

        let (b, backupB) = device("b")
        try await backupB.performRestore(snapshot: try await backupB.loadBackup())
        let groups = await first(b.groupsStream())
        let entries = await first(b.entriesStream())
        let places = await first(b.placesStream())
        XCTAssertEqual(groups, [deck, smart])
        XCTAssertEqual(entries, [copy])
        XCTAssertEqual(places, [binder, shelf])
    }
}
