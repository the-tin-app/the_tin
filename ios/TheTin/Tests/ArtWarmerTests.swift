import XCTest
@testable import TheTin

/// `ArtWarmer` decides four things — whether to run, what to skip, how many at once, and where
/// to resume — and every one of them is silent when it goes wrong. A sweep that never advances
/// and a sweep that is gated off look identical from outside.
final class ArtWarmerTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        // A private suite, not `.standard`: these keys persist, and a leaked `artWarmSweep = true`
        // would outlive the process and change a LATER run of a different test. Same trap the
        // failover test cost four sessions to (see CLAUDE.md).
        suiteName = "ArtWarmerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func card(_ id: String) -> CardRecord {
        CardRecord(id: id, setId: "sv02", number: "1", name: id, hp: nil, types: [], rarity: nil,
                   artist: nil, imageBase: "https://assets.tcgdex.net/en/sv/sv02/\(id)",
                   imageUrl: nil, tcgplayerId: nil)
    }

    /// Records every fetch, and the high-water mark of how many ran at once.
    private actor Recorder {
        private(set) var fetched: [URL] = []
        private(set) var peak = 0
        private var live = 0
        func begin(_ url: URL) { fetched.append(url); live += 1; peak = max(peak, live) }
        func end() { live -= 1 }
    }

    private func makeWarmer(recorder: Recorder,
                            pages: [[CardRecord]],
                            unmetered: Bool = true,
                            cached: Set<String> = [],
                            version: Int = 42) -> ArtWarmer {
        let all = pages.flatMap { $0 }
        return ArtWarmer(
            defaults: defaults,
            isUnmetered: { unmetered },
            isCached: { cached.contains($0.absoluteString) },
            fetch: { url in
                await recorder.begin(url)
                // Long enough that a window > 1 would overlap and be caught by `peak`.
                try? await Task.sleep(nanoseconds: 2_000_000)
                await recorder.end()
            },
            catalogVersion: { version },
            page: { cursor, limit in
                let rest = cursor.map { c in all.filter { $0.id > c } } ?? all
                return Array(rest.prefix(limit))
            })
    }

    // MARK: The gates

    func testTheSweepDoesNothingUntilItIsTurnedOn() async {
        let rec = Recorder()
        let warmer = makeWarmer(recorder: rec, pages: [[card("a"), card("b")]])
        let n = await warmer.sweep(batch: 10)
        XCTAssertEqual(n, 0, "the sweep defaults OFF — 0.42 GB is an explicit choice")
        let fetched = await rec.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testOwnedWarmingIsOnByDefault() async {
        let rec = Recorder()
        let warmer = makeWarmer(recorder: rec, pages: [])
        await warmer.warmOwned([card("a"), card("b")])
        let fetched = await rec.fetched
        XCTAssertEqual(fetched.count, 2, "your own cards warm without anyone finding a setting")
    }

    /// The one that costs real money if it regresses.
    func testNothingIsFetchedOnAMeteredConnection() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let warmer = makeWarmer(recorder: rec, pages: [[card("a")]], unmetered: false)
        await warmer.warmOwned([card("b")])
        let n = await warmer.sweep(batch: 10)
        XCTAssertEqual(n, 0)
        let fetched = await rec.fetched
        XCTAssertTrue(fetched.isEmpty, "cellular and Low Data Mode both mean no bulk warming")
    }

    // MARK: Skipping and concurrency

    func testAlreadyCachedArtIsNeverRefetched() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let a = card("a"), b = card("b")
        let warmer = makeWarmer(recorder: rec, pages: [[a, b]],
                                cached: [a.imageURL(quality: "low")!.absoluteString])
        let n = await warmer.sweep(batch: 10)
        XCTAssertEqual(n, 1)
        let fetched = await rec.fetched
        XCTAssertEqual(fetched, [b.imageURL(quality: "low")!])
    }

    /// A window of 1 is load-bearing, not incidental: `ImageCache`'s gate is 4 slots on an A10
    /// iPad, so a wider warm would hold most of it while the user is scrolling.
    func testTheForegroundWarmRunsExactlyOneFetchAtATime() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let warmer = makeWarmer(recorder: rec, pages: [(0..<8).map { card("c\($0)") }])
        _ = await warmer.sweep(batch: 8)
        let peak = await rec.peak
        XCTAssertEqual(peak, 1, "a wider foreground window starves on-screen art on a 4-slot gate")
    }

    func testTheBackgroundWindowActuallyRunsInParallel() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let warmer = makeWarmer(recorder: rec, pages: [(0..<12).map { card("c\($0)") }])
        _ = await warmer.sweep(batch: 12, window: 4)
        let peak = await rec.peak
        XCTAssertGreaterThan(peak, 1, "nothing is on screen while charging — use the gate")
        XCTAssertLessThanOrEqual(peak, 4, "and never exceed the window it was given")
    }

    // MARK: The cursor

    func testTheSweepResumesWhereItStoppedInsteadOfStartingOver() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let cards = ["a", "b", "c", "d"].map(card)
        let warmer = makeWarmer(recorder: rec, pages: [cards])

        _ = await warmer.sweep(batch: 2)
        _ = await warmer.sweep(batch: 2)

        let fetched = await rec.fetched
        XCTAssertEqual(fetched, cards.map { $0.imageURL(quality: "low")! },
                       "each card visited once, in order, across two activations")
        let done = await warmer.sweepDone
        XCTAssertEqual(done, 4)
    }

    /// The cursor records *visited*, not *downloaded*. A card whose art is already cached — or
    /// one of the ~274 whose URL will never resolve — must still advance it, or the sweep wedges
    /// on that card forever and silently stops making progress.
    func testAFullyCachedPageStillAdvancesTheCursor() async {
        let rec = Recorder()
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let cards = ["a", "b", "c"].map(card)
        let allCached = Set(cards.map { $0.imageURL(quality: "low")!.absoluteString })
        let warmer = makeWarmer(recorder: rec, pages: [cards], cached: allCached)

        _ = await warmer.sweep(batch: 2)
        let done = await warmer.sweepDone
        XCTAssertEqual(done, 2, "two visited, zero downloaded — the sweep still moved")
    }

    /// Card ids do not sort chronologically, so a catalog bump can insert cards BEHIND the
    /// cursor. Without the reset they would never be visited and the sweep would look complete.
    func testACatalogVersionBumpRestartsTheSweep() async {
        defaults.set(true, forKey: ArtWarmer.sweepKey)
        let cards = ["a", "b", "c", "d"].map(card)

        let first = Recorder()
        let v42 = makeWarmer(recorder: first, pages: [cards], version: 42)
        _ = await v42.sweep(batch: 2)
        let doneAtV42 = await v42.sweepDone
        XCTAssertEqual(doneAtV42, 2)

        let second = Recorder()
        let v43 = makeWarmer(recorder: second, pages: [cards], version: 43)
        _ = await v43.sweep(batch: 2)

        let refetched = await second.fetched
        XCTAssertEqual(refetched.first, cards[0].imageURL(quality: "low")!,
                       "a new catalog restarts from the top so inserted cards are reachable")
        let doneAtV43 = await v43.sweepDone
        XCTAssertEqual(doneAtV43, 2, "and the progress count restarts with it")
    }
}
