import XCTest
@testable import TheTin

/// A published record over the card's whole life (Tomas, 2026-12-23, on selling: "Leave it up").
/// It stays up after a sale, keeps being refreshed before the server's 400-day expiry, can still
/// be taken down from the Gone list, and never outlives the row that holds its write secret.
@MainActor
final class PublishedLifecycleTests: XCTestCase {
    private final class Server: CopyPublishTransport, @unchecked Sendable {
        var objects: [String: Data] = [:]
        var uploads = 0
        var fail = false
        func upload(_ blob: Data, link: CopyLink) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            uploads += 1; objects[link.id] = blob
        }
        func remove(_ link: CopyLink) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            objects[link.id] = nil
        }
    }

    private var store: CatalogStore!
    private var repo: InMemoryCollectionRepository!
    private var model: CollectionModel!
    private let server = Server()
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        UserDefaults.standard.set(false, forKey: "hasCards")
        store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        repo = InMemoryCollectionRepository()
        model = CollectionModel(repository: repo, store: store)
        model.copyPublisher = CopyPublisher(transport: server, now: { [unowned self] in self.clock })
        await model.start()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "hasCards")
        try? store.close()
    }

    private func settle() async { await caughtUp(model, with: repo) }

    /// A sold card, published 301 days ago.
    private func publishedSoldCard() async throws -> CollectionEntry {
        var e = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "", qty: 1, condition: "NM", grade: "psa10",
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil, addedAt: clock)
        await model.saveEntry(e)
        await settle()
        let ok = await model.publishCopy(model.allEntries.first { $0.id == "e1" }!)
        XCTAssertTrue(ok)
        await settle()
        e = model.allEntries.first { $0.id == "e1" }!
        e.soldAt = clock
        await model.saveEntry(e)
        await settle()
        clock += CopyPublishing.refreshAfter + 86_400
        return model.allEntries.first { $0.id == "e1" }!
    }

    func testASoldCardStaysUpAndIsRefreshedBeforeItExpires() async throws {
        let sold = try await publishedSoldCard()
        XCTAssertTrue(sold.isSold)
        XCTAssertTrue(sold.copyLink!.isPublished, "selling doesn't take the record down")
        let before = server.uploads
        await model.refreshDuePublishedCopies(now: clock)
        await settle()
        XCTAssertEqual(server.uploads, before + 1, "an old record is re-uploaded, sold or not")
        XCTAssertEqual(model.allEntries.first { $0.id == "e1" }?.copyLink?.publishedAt, clock)

        await model.refreshDuePublishedCopies(now: clock)
        XCTAssertEqual(server.uploads, before + 1, "a fresh one isn't")
    }

    func testASoldCardCanStillBeUnpublished() async throws {
        let sold = try await publishedSoldCard()
        _ = await model.takeDownRecords([sold])
        await settle()
        XCTAssertTrue(server.objects.isEmpty)
        XCTAssertEqual(model.allEntries.first { $0.id == "e1" }?.copyLink?.isPublished, false)
    }

    func testDeletingAPublishedCardTakesItsRecordDownFirst() async throws {
        _ = try await publishedSoldCard()
        await model.deleteEntry(id: "e1")
        await settle()
        XCTAssertTrue(server.objects.isEmpty, "no record outlives the row holding its write secret")
        XCTAssertNil(model.allEntries.first { $0.id == "e1" })
    }

    func testIfTheTakeDownFailsTheCardIsKept() async throws {
        _ = try await publishedSoldCard()
        server.fail = true
        await model.deleteEntry(id: "e1")
        await settle()
        XCTAssertNotNil(model.allEntries.first { $0.id == "e1" }, "kept, so it can still be unpublished")
        XCTAssertNotNil(model.writeError)
        XCTAssertEqual(server.objects.count, 1)
    }
}
