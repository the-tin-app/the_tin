import XCTest
@testable import TheTin

/// A tin saved by TestFlight 1.0.8 (56) must open in this build exactly as it was.
/// `Fixtures/collection-1.0.8-56.json` was written by build 56's OWN code (bf023d9, in a temporary
/// worktree): two places, a card in a binder pocket with a condition change, a TAG slab with a copy
/// ID, publish link, cert, note and grading history, a stack opened from a box, a sold card, a
/// smart divider, a divider with a home binder, and opened and unopened sealed product.
@MainActor
final class Collection56CompatTests: XCTestCase {
    private func first<T>(_ s: AsyncStream<T>) async -> T? { for await v in s { return v }; return nil }

    private func fixtureCopy() throws -> URL {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/collection-1.0.8-56.json")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("collection.json")
        try FileManager.default.copyItem(at: src, to: dst)
        return dst
    }

    func testABuild56TinOpensUnchanged() async throws {
        let url = try fixtureCopy()
        let before = try Data(contentsOf: url)
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))

        let entries = await first(repo.entriesStream()) ?? []
        let groups = await first(repo.groupsStream()) ?? []
        let sealed = await first(repo.sealedStream()) ?? []
        let places = await first(repo.placesStream()) ?? []
        XCTAssertEqual(entries.count, 4, "no card lost")
        XCTAssertEqual(places.map(\.name), ["Base set binder", "Graded box"])
        XCTAssertEqual(places.first?.shape, BinderShape(rows: 3, cols: 3))
        XCTAssertEqual(groups.first { $0.id == "g-base" }?.defaultPlaceId, "p-binder")
        XCTAssertEqual(groups.first { $0.id == "g-tag" }?.rule?.grader, "tag")
        XCTAssertEqual(sealed.count, 2)
        XCTAssertNotNil(sealed.first { $0.id == "s-box" }?.openedAt)

        let pocketed = try XCTUnwrap(entries.first { $0.id == "e-pocket" })
        XCTAssertEqual(pocketed.place, PlaceRef(placeId: "p-binder", page: 0, pocket: 4))
        XCTAssertEqual(pocketed.events?.first?.kind, .conditionChanged)

        let slab = try XCTUnwrap(entries.first { $0.id == "e-slab" })
        XCTAssertEqual(slab.grader, "tag")
        XCTAssertEqual(slab.gradeLabel, "9.5")
        XCTAssertEqual(slab.certNumber, "C0000000")
        XCTAssertEqual(slab.copyId, "TT-TEST-0001")
        XCTAssertEqual(slab.copyLink?.id, "fixture-id-not-real")
        XCTAssertEqual(slab.events?.map(\.kind), [.sentForGrading, .returnedFromGrading])
        XCTAssertEqual(slab.events?.last?.result, "psa9")
        XCTAssertEqual(entries.first { $0.id == "e-stack" }?.openedFrom, "s-box")
        XCTAssertTrue(entries.first { $0.id == "e-sold" }!.isSold)

        XCTAssertEqual(try Data(contentsOf: url), before, "opening the tin doesn't rewrite the file")
    }

    func testSavingKeepsEveryBuild56FieldAsItWas() async throws {
        let url = try fixtureCopy()
        let old = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))
        let entries = await first(repo.entriesStream()) ?? []
        try await repo.updateEntry(try XCTUnwrap(entries.first { $0.id == "e-slab" }))   // an unchanged save

        let new = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        XCTAssertEqual(Set(old.keys), Set(new.keys))
        for key in ["groups", "entries", "sealed", "places"] {
            let a = old[key] as! [[String: Any]], b = new[key] as! [[String: Any]]
            XCTAssertEqual(a.count, b.count, key)
            for (x, y) in zip(a, b) {
                XCTAssertEqual(NSDictionary(dictionary: x), NSDictionary(dictionary: y), "\(key) changed on save")
            }
        }
    }
}
