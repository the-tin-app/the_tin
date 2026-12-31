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

    // MARK: Undo

    /// The reason undo exists: removing a card throws away its priority, target and notes, and a
    /// fresh heart starts blank. The restore must be the SAME entry, and must reach the repo.
    func testUndoRestoresTheWholeEntryAndPersistsIt() async {
        let repo = InMemoryWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")
        model.toggle("c1")
        model.update("c1") { $0.priority = .grail; $0.targetUsd = 25; $0.notes = "alt art" }
        let original = model.entry("c1")

        model.removeOfferingUndo("c1", named: "Charizard V")
        XCTAssertFalse(model.isWanted("c1"))
        XCTAssertEqual(model.undoable?.message, "Removed Charizard V from your wishlist")

        model.undoRemoval()
        XCTAssertEqual(model.entry("c1"), original)
        XCTAssertNil(model.undoable, "taking the undo clears the offer")
        let persisted = await eventually { repo.stored["c1"] == original }
        XCTAssertTrue(persisted, "the restore must reach the repo, not just the screen")
    }

    /// Deleting two cards in a row replaces the first offer, as the tin's deletes do — the toast
    /// only ever speaks for the latest, so Undo must only ever restore the latest.
    func testNewerRemovalReplacesTheOlderOffer() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.addMany(["c1", "c2"])
        model.removeOfferingUndo("c1", named: "One")
        model.removeOfferingUndo("c2", named: "Two")
        model.undoRemoval()
        XCTAssertTrue(model.isWanted("c2"))
        XCTAssertFalse(model.isWanted("c1"), "the older removal is no longer on offer")
    }

    /// If the card was hearted again since, that newer entry stands: overwriting it could throw
    /// away an edit made after the removal.
    func testUndoDoesNotClobberACardHeartedAgainSince() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.toggle("c1")
        model.update("c1") { $0.priority = .grail }
        model.removeOfferingUndo("c1", named: "One")
        model.toggle("c1")
        model.update("c1") { $0.priority = .low }
        model.undoRemoval()
        XCTAssertEqual(model.entry("c1")?.priority, .low)
        XCTAssertNil(model.undoable)
    }

    func testOfferLapsesAfterTheWindow() async {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1",
                               undoWindow: .milliseconds(30))
        model.toggle("c1")
        model.removeOfferingUndo("c1", named: "One")
        XCTAssertNotNil(model.undoable)
        let lapsed = await eventually { model.undoable == nil }
        XCTAssertTrue(lapsed)
        model.undoRemoval()   // nothing on offer → nothing happens
        XCTAssertFalse(model.isWanted("c1"))
    }

    /// Only the deliberate removal offers undo. A heart tapped elsewhere is one tap to redo and
    /// nothing was on screen to lose.
    func testPlainToggleOffersNoUndo() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.toggle("c1")
        model.toggle("c1")
        XCTAssertNil(model.undoable)
        model.removeOfferingUndo("ghost", named: "Nobody")   // not wanted → no offer, no crash
        XCTAssertNil(model.undoable)
    }

    /// Removing buzzes as a remove and the restore as an add (so the wishlist always feels like
    /// what just happened) — but a restore is not a new wish, so it must not raise the
    /// "On your wishlist" toast on top of the Undo the user just pressed.
    func testRestoreFeelsLikeAnAddButDoesNotAnnounceIt() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.toggle("c1")
        var flips: [Bool] = []
        var announced = 0
        model.onToggled = { flips.append($0) }
        model.onWishlistAdd = { announced += 1 }

        model.removeOfferingUndo("c1", named: "One")
        model.undoRemoval()
        XCTAssertEqual(flips, [false, true])
        XCTAssertEqual(announced, 0)
    }

    // MARK: Taken off because it went in the tin

    /// Filing a tray takes cards off one at a time. One Undo has to bring all of them back, each
    /// with the target, notes and hunt it had.
    func testRemovalsFromOneRunShareOneUndo() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.addMany(["c1", "c2", "c3"])
        model.update("c1") { $0.targetUsd = 25; $0.hunt = Hunt(minCondition: .nm) }
        let before = model.entries

        model.removeAcquired("c1", named: "One")
        XCTAssertEqual(model.undoable?.message, "Removed One from your wishlist")
        model.removeAcquired("ghost", named: "Never wished for")   // no change to the list or the offer
        model.removeAcquired("c2", named: "Two")
        XCTAssertEqual(model.wanted, ["c3"])
        XCTAssertEqual(model.undoable?.message, "Removed 2 cards from your wishlist")

        model.undoRemoval()
        XCTAssertEqual(model.entries, before)
        XCTAssertNil(model.undoable)
    }

    /// A yes to both questions on the "Just added" sheet raises two offers and one toast.
    func testARemovalMadeWithAFilingSharesItsToast() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.addMany(["c1", "c2"])
        let filing = UUID()
        model.removeAcquired("c1", named: "One", goesWith: filing)
        model.removeAcquired("c2", named: "Two", goesWith: filing)
        guard let offer = model.undoable else { return XCTFail("no offer") }
        XCTAssertEqual(offer.goesWith, filing)
        XCTAssertEqual(offer.entries.count, 2)
        XCTAssertFalse(offer.standsAlone(beside: filing), "on the filing's toast")
        XCTAssertFalse(offer.standsAlone(beside: nil), "it lapsed a moment before; no second toast for a blink")
        XCTAssertTrue(offer.standsAlone(beside: UUID()), "another delete took the filing's place")

        model.undoRemoval()
        model.removeAcquired("c1", named: "One")
        XCTAssertEqual(model.undoable?.standsAlone(beside: filing), true, "nothing to share with")
    }

    /// A card removed by hand a moment earlier was a separate decision: undoing the tray must not
    /// bring it back.
    func testAnAutomaticRemovalDoesNotAdoptAManualOne() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.addMany(["c1", "c2"])
        model.removeOfferingUndo("c1", named: "One")
        model.removeAcquired("c2", named: "Two")
        XCTAssertEqual(model.undoable?.message, "Removed Two from your wishlist")
        model.undoRemoval()
        XCTAssertEqual(model.wanted, ["c2"])
    }

    /// The add already had its haptic; a buzz per filed card would be a rattle.
    func testAnAutomaticRemovalIsSilent() {
        let model = WantsModel(repo: InMemoryWantsRepository(), uid: "u1")
        model.addMany(["c1"])
        var flips: [Bool] = []
        model.onToggled = { flips.append($0) }
        model.removeAcquired("c1", named: "One")
        XCTAssertEqual(flips, [])
    }

    /// Saves are queued and the repository echoes each one. An echo of an older save used to
    /// replace the list while newer edits were still waiting, so a card removed in a run of quick
    /// removals came back and was saved again with the next one.
    func testAnOlderSavesEchoDoesNotBringBackARemovedCard() async {
        let repo = SlowWantsRepository()
        let model = WantsModel(repo: repo, uid: "u1")
        let ids = (0..<8).map { "c\($0)" }
        model.addMany(ids)
        for id in ids.dropLast() {
            model.removeAcquired(id, named: id)
            try? await Task.sleep(for: .milliseconds(3))   // long enough for an echo to land between
        }
        let settled = await eventually { repo.saved.count == ids.count }
        XCTAssertTrue(settled)
        XCTAssertEqual(repo.saved.last.map { Set($0.keys) }, ["c7"])
        for (older, newer) in zip(repo.saved, repo.saved.dropFirst()) {
            XCTAssertTrue(Set(newer.keys).isSubset(of: older.keys), "a removed card came back")
        }
        let shown = await eventually { model.wanted == ["c7"] }
        XCTAssertTrue(shown)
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

/// Each save takes a few milliseconds and is then echoed, like a real file under load.
@MainActor
private final class SlowWantsRepository: WantsRepository {
    private(set) var saved: [[String: WantEntry]] = []
    private var continuations: [AsyncStream<[String: WantEntry]>.Continuation] = []

    nonisolated func stream(uid: String) -> AsyncStream<[String: WantEntry]> {
        AsyncStream { c in Task { @MainActor in self.continuations.append(c) } }
    }

    func save(uid: String, entries: [String: WantEntry]) async throws {
        try? await Task.sleep(for: .milliseconds(5))
        saved.append(entries)
        for c in continuations { c.yield(entries) }
    }
}
