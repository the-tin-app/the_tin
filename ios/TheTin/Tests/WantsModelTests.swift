import XCTest
@testable import TheTin

@MainActor
final class WantsModelTests: XCTestCase {
    func testToggleAddsAndRemovesLocally() async {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        XCTAssertFalse(model.isWanted("c1"))
        model.toggle("c1")
        XCTAssertTrue(model.isWanted("c1"))
        XCTAssertEqual(model.wanted, ["c1"])
        model.toggle("c1")
        XCTAssertFalse(model.isWanted("c1"))
    }

    func testTogglePersistsThroughRepo() async throws {
        let repo = InMemoryWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")
        model.toggle("c1")
        let persisted = await eventually { repo.stored.keys.contains("c1") }
        XCTAssertTrue(persisted, "toggle must reach the repo")
    }

    func testUpdateMutatesEntryAndIsNoOpWhenNotWanted() async throws {
        let repo = InMemoryWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")
        model.update("ghost") { $0.priority = .high }   // not wanted → no-op
        XCTAssertNil(model.entry("ghost"))
        model.toggle("c1")
        model.update("c1") { $0.priority = .high; $0.targetUsd = 25 }
        XCTAssertEqual(model.entry("c1")?.priority, .high)
        XCTAssertEqual(model.entry("c1")?.targetUsd, 25)
        let persisted = await eventually { repo.stored["c1"]?.targetUsd == 25 }
        XCTAssertTrue(persisted, "the edit must reach the repo, got \(String(describing: repo.stored["c1"]?.targetUsd))")
    }

    /// Regression guard for a lost update. `persist` saves the WHOLE map, so back-to-back edits
    /// race: unstructured `Task`s carry no ordering guarantee, and when the older snapshot landed
    /// last it silently discarded the newer edit. In the app that's hearting a card, immediately
    /// setting a target, and watching the target vanish. Surfaced as an intermittent failure in
    /// `testUpdateMutatesEntryAndIsNoOpWhenNotWanted`; this asserts the ordering directly.
    func testRapidEditsPersistInOrderAndKeepTheLastWrite() async throws {
        let repo = InMemoryWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")

        model.toggle("c1")
        for target in 1...12 { model.update("c1") { $0.targetUsd = Double(target) } }

        let settled = await eventually { repo.stored["c1"]?.targetUsd == 12 }
        XCTAssertTrue(settled,
                      "the newest edit must win; got \(String(describing: repo.stored["c1"]?.targetUsd))")
        XCTAssertEqual(model.entry("c1")?.targetUsd, 12)
    }

    /// Bulk add ("everything I'm missing from this set") lands as ONE write, and must not reset
    /// the priority/target/notes on a card that's already on the list.
    func testAddManyAddsMissingAndPreservesExistingEntries() async throws {
        let repo = InMemoryWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")
        model.toggle("kept")
        model.update("kept") { $0.priority = .high; $0.targetUsd = 25 }

        model.addMany(["kept", "new1", "new2"])

        XCTAssertEqual(model.wanted, ["kept", "new1", "new2"])
        XCTAssertEqual(model.entry("kept")?.priority, .high, "an existing wish must not be reset")
        XCTAssertEqual(model.entry("kept")?.targetUsd, 25)
        XCTAssertEqual(model.entry("new1")?.priority, .normal)

        let persisted = await eventually { repo.stored.keys.contains("new2") }
        XCTAssertTrue(persisted, "the bulk add must reach the repo")
    }

    /// Adding nothing new must not queue a write at all — the set screen offers the button
    /// whenever the filter is on, and a no-op save would still rewrite the whole map.
    func testAddManyIsANoOpWhenEverythingIsAlreadyWanted() async {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.toggle("c1")
        model.addMany(["c1"])
        XCTAssertEqual(model.wanted, ["c1"])
        model.addMany([])
        XCTAssertEqual(model.wanted, ["c1"])
    }

    /// The heart is the only "I want this" gesture in the app and it had no feedback at all.
    /// The hook lives in `toggle` rather than at the seven call sites, so Discover, the card
    /// detail screen and the quick actions cannot drift apart.
    func testHeartingACardAnnouncesItOnce() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        var announced = 0
        model.onWishlistAdd = { announced += 1 }

        model.toggle("sv1-25")
        XCTAssertEqual(announced, 1)

        // Un-hearting is not an add — it must stay silent.
        model.toggle("sv1-25")
        XCTAssertEqual(announced, 1, "un-hearting should not announce")
    }

    /// The wishlist haptic is driven from `toggle`, once, for every path — tile heart, stream
    /// double-tap, long-press menu, wishlist-grid remove. It must report BOTH directions, and stay
    /// silent for bulk operations (a buzz per card would be a rattle).
    func testToggleReportsBothDirectionsAndBulkStaysSilent() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        var flips: [Bool] = []
        model.onToggled = { flips.append($0) }

        model.toggle("sv1-25")
        model.toggle("sv1-25")
        XCTAssertEqual(flips, [true, false])

        model.addMany(["sv1-26", "sv1-27"])
        model.removeMany(["sv1-26"])
        XCTAssertEqual(flips, [true, false], "bulk adds and removes must not buzz per card")
    }

    /// Bulk add ("everything I'm missing from this set") deliberately does NOT announce: the
    /// screen that offers it already reports what it did, and one toast after 60 cards is noise.
    func testBulkAddStaysSilent() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        var announced = 0
        model.onWishlistAdd = { announced += 1 }
        model.addMany(["sv1-25", "sv1-26", "sv1-27"])
        XCTAssertEqual(announced, 0)
    }

    /// `WantsModel.persist` writes through an unstructured `Task`, so the repo lands on its own
    /// schedule. These tests used to sleep a fixed 20 ms and assert — which loses the race under
    /// load and made the suite intermittently red (one failure per few full runs, previously
    /// written off as a harness flake). Poll for the expected state instead: fast when the write
    /// is quick, tolerant when the machine is busy, and it still fails in bounded time if the
    /// write never happens.
    private func eventually(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return condition()
    }
}
