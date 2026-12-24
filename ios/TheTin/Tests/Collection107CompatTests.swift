import XCTest
@testable import TheTin

/// A collection written by the App Store build (1.0.7, build 55) must open in this one exactly as
/// it was. `Fixtures/collection-1.0.7.json` was written by 1.0.7's OWN code (main 9f89a6b, in a
/// worktree), not by hand: cards with photos, centering, a grading fee, for-trade and sold copies,
/// two dividers and sealed product.
///
/// This matters more than it looks: `LocalCollectionRepository` falls back to an EMPTY tin if the
/// file fails to decode, so one non-optional new field would make a real collection vanish.
@MainActor
final class Collection107CompatTests: XCTestCase {
    private func first<T>(_ s: AsyncStream<T>) async -> T? { for await v in s { return v }; return nil }

    private func fixtureCopy() throws -> URL {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/collection-1.0.7.json")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("collection.json")
        try FileManager.default.copyItem(at: src, to: dst)
        return dst
    }

    func testA107CollectionOpensUnchanged() async throws {
        let url = try fixtureCopy()
        let before = try Data(contentsOf: url)
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))

        let entries = await first(repo.entriesStream()) ?? []
        let groups = await first(repo.groupsStream()) ?? []
        let sealed = await first(repo.sealedStream()) ?? []
        XCTAssertEqual(entries.count, 2, "no card lost")
        XCTAssertEqual(groups.map(\.name), ["Binder 1", "Trades"])
        XCTAssertEqual(sealed.count, 1)

        let kept = try XCTUnwrap(entries.first { $0.id == "e1" })
        XCTAssertEqual(kept.grade, "psa10")
        XCTAssertEqual(kept.gradingFeeUsd, 25)
        XCTAssertEqual(kept.photos?.front, "f.jpg")
        XCTAssertNotNil(kept.centering)
        XCTAssertTrue(kept.isForTrade)
        XCTAssertNil(kept.grader)
        XCTAssertEqual(kept.graderValue, .psa, "an old slab with no grader is read as PSA, as 1.0.7 did")
        XCTAssertNil(kept.copyId, "opening never issues an ID")
        XCTAssertNil(kept.events, "opening never writes history")
        XCTAssertTrue(entries.first { $0.id == "e2" }!.isSold)
        XCTAssertFalse(sealed[0].isSold, "unopened sealed is still owned")
        XCTAssertTrue(groups.allSatisfy { $0.rule == nil }, "every old divider is an ordinary one")

        XCTAssertEqual(try Data(contentsOf: url), before, "opening the tin doesn't rewrite the file")
    }

    func testSavingKeepsEvery107FieldAsItWas() async throws {
        let url = try fixtureCopy()
        let old = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let repo = LocalCollectionRepository(paths: CollectionPaths(fileURL: url))
        let entries = await first(repo.entriesStream()) ?? []
        try await repo.updateEntry(try XCTUnwrap(entries.first { $0.id == "e2" }))   // an unchanged save

        let new = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        for key in ["groups", "entries", "sealed"] {
            let a = old[key] as! [[String: Any]], b = new[key] as! [[String: Any]]
            XCTAssertEqual(a.count, b.count, key)
            for (x, y) in zip(a, b) {
                XCTAssertEqual(NSDictionary(dictionary: x), NSDictionary(dictionary: y), "\(key) changed on save")
            }
        }
        XCTAssertNil(new["places"], "no places key appears until a place is made")
    }
}
