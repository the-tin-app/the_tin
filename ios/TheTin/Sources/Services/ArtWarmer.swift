import Foundation

/// Fills `ImageCache` with card art the user has NOT looked at yet, so the app works with no
/// signal. Two jobs, one type because they share a Wi-Fi gate and a concurrency budget:
///
/// - **Owned** — every card in the collection and wishlist, at `low` (~19 KB each, measured
///   2026-08-22 over 120 live URLs). A 1,000-card tin is 19 MB and finishes in a session or two.
///   Default ON: this is the difference between "my tin works in a shop with no signal" and a
///   grid of placeholders.
/// - **Sweep** — the whole catalog, at `low`, paced to finish in roughly two weeks of ordinary
///   use. Default OFF, because it is ~0.42 GB and puts the app's on-disk footprint near 1.2 GB
///   next to the catalog and the fingerprint pack — and Settings › General › iPhone Storage is
///   precisely the screen people open when they are hunting for something to delete.
///
/// ⚠️ **This is CACHING, not redistribution** — the same posture `ImageCache`'s header states.
/// Every byte is fetched by the user's own device from the origin that already serves it
/// publicly, and nothing is ever re-served by us. That distinction is load-bearing and was
/// researched at length on 2026-08-21: under the Ninth Circuit's server test the current design
/// has a real defence, and hosting a pack ourselves would trade it for 21,709 unambiguous
/// reproductions. Volume is not what changes the answer; becoming the distributor is.
/// **Do not "optimise" this into a downloadable pack.**
actor ArtWarmer {

    // MARK: Settings keys (read by SettingsView; see `AppConfig` for the same pattern)

    /// Default TRUE. Your own cards, and nobody has to find a setting for that to work.
    static let ownedKey = "artWarmOwned"
    /// Default FALSE. The whole catalog is an explicit, sized choice.
    static let sweepKey = "artWarmSweep"
    private static let cursorKey = "artSweepCursor"
    private static let versionKey = "artSweepCatalogVersion"
    private static let doneKey = "artSweepDone"

    /// Cards per foreground activation. 500 × ~2 activations/day ≈ three weeks on its own; the
    /// background task is what actually makes the two-week figure hold, since one grant on power
    /// moves thousands. Deliberately a count and not a duration: a count is reproducible in a
    /// test and a duration is a flake.
    static let foregroundBatch = 500

    /// Concurrent fetches while the app is on screen. **One, and that is not laziness.**
    /// `ImageCache`'s download gate is only four slots on an A10 iPad, so a window of three would
    /// hold 75% of it while the user is scrolling a grid — and the gate hands slots to the
    /// NEWEST waiter precisely so on-screen art wins. Serial still moves ~15 images/s on Wi-Fi,
    /// far more than a two-week pace asks for.
    static let foregroundWindow = 1

    private let defaults: UserDefaults
    private let isUnmetered: @Sendable () -> Bool
    private let isCached: @Sendable (URL) -> Bool
    private let fetch: @Sendable (URL) async -> Void
    /// `(cursor, limit) -> cards`. Injected rather than holding a `CatalogStore` so the decision
    /// logic is testable without a database, matching `ImageCache`'s own injected `download`.
    private let page: @Sendable (String?, Int) -> [CardRecord]
    /// Installed catalog version. A bump replaces the artifact wholesale, so the cursor is stale.
    private let catalogVersion: @Sendable () -> Int

    /// Guards against a second run stacking on the first — `.active` fires more often than people
    /// expect (control centre, notification banners), and each one would otherwise start a sweep.
    private var running = false

    init(defaults: UserDefaults = .standard,
         isUnmetered: @escaping @Sendable () -> Bool = { ImageCache.Reachability.shared.isUnmetered },
         isCached: @escaping @Sendable (URL) -> Bool = { ImageCache.shared.isCached($0) },
         fetch: @escaping @Sendable (URL) async -> Void = { _ = await ImageCache.shared.image(for: $0) },
         catalogVersion: @escaping @Sendable () -> Int,
         page: @escaping @Sendable (String?, Int) -> [CardRecord]) {
        self.defaults = defaults
        self.isUnmetered = isUnmetered
        self.isCached = isCached
        self.fetch = fetch
        self.catalogVersion = catalogVersion
        self.page = page
        defaults.register(defaults: [Self.ownedKey: true, Self.sweepKey: false])
    }

    // MARK: - Entry points

    /// Warm the user's own cards. Cheap, and the only part that runs by default.
    ///
    /// `cards` rather than ids so the caller resolves them once through `CatalogStore.cards(ids:)`
    /// — this actor never touches the database directly.
    func warmOwned(_ cards: [CardRecord]) async {
        guard defaults.bool(forKey: Self.ownedKey), isUnmetered() else { return }
        await warm(urls(for: cards), window: Self.foregroundWindow)
    }

    /// Advance the whole-catalog sweep by one batch. Returns how many images it actually fetched,
    /// which is 0 on every no-op path — gated off, metered, or already complete.
    @discardableResult
    func sweep(batch: Int = ArtWarmer.foregroundBatch,
               window: Int = ArtWarmer.foregroundWindow) async -> Int {
        guard defaults.bool(forKey: Self.sweepKey), isUnmetered(), !running else { return 0 }
        running = true
        defer { running = false }

        resetCursorIfCatalogChanged()
        let cards = page(cursor, batch)
        guard !cards.isEmpty else { return 0 }

        let targets = urls(for: cards)
        await warm(targets, window: window)

        // Advance PAST the whole page, including cards whose art was already cached or whose URL
        // is one of the ~274 that will never resolve. The cursor records "visited", not
        // "downloaded" — otherwise a permanently-404ing card wedges the sweep forever.
        cursor = cards.last?.id
        defaults.set(sweepDone + cards.count, forKey: Self.doneKey)
        return targets.count
    }

    // MARK: - Progress (for Settings)

    var sweepDone: Int { defaults.integer(forKey: Self.doneKey) }

    /// The same number, readable from a view model without awaiting the actor — which would mean
    /// awaiting a live sweep. Counts cards VISITED, so it reaches the total even though a few
    /// hundred of them never had art to fetch.
    nonisolated static func sweepProgress(_ defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: doneKey)
    }

    // MARK: - Internals

    private var cursor: String? {
        get { defaults.string(forKey: Self.cursorKey) }
        set { defaults.set(newValue, forKey: Self.cursorKey) }
    }

    /// ⚠️ Card ids do NOT sort chronologically — `sv09-001` sorts before `swsh4-100` — so cards
    /// added by a catalog bump can land BEHIND the cursor and would otherwise never be visited.
    /// A version change therefore restarts the sweep from the top; the `isCached` stat check
    /// makes re-walking the already-warm majority nearly free.
    private func resetCursorIfCatalogChanged() {
        let installed = catalogVersion()
        guard installed != 0, defaults.integer(forKey: Self.versionKey) != installed else { return }
        defaults.set(installed, forKey: Self.versionKey)
        cursor = nil
        defaults.set(0, forKey: Self.doneKey)
    }

    /// `low` is the whole point: it is what every list and grid view of your own cards asks for
    /// (`CollectionView`, `GroupDetailView`, `WantedCardsView`, `HuntRow`, search). `high` is
    /// only the full-art pager and the Discover deck — one card at a time, and 4× the bytes.
    private func urls(for cards: [CardRecord]) -> [URL] {
        cards.compactMap { $0.imageURL(quality: "low") }.filter { !isCached($0) }
    }

    /// Fetch with at most `window` in flight. A sliding `TaskGroup` rather than firing everything
    /// at `ImageCache`: its waiter queue is unbounded, so 500 detached fetches would park 500
    /// continuations behind the gate and starve nothing but would grow without limit.
    private func warm(_ urls: [URL], window: Int) async {
        guard !urls.isEmpty else { return }
        let width = max(1, window)
        await withTaskGroup(of: Void.self) { group in
            var next = urls.startIndex
            for _ in 0..<min(width, urls.count) {
                let url = urls[next]; next += 1
                group.addTask { await self.fetch(url) }
            }
            while await group.next() != nil {
                guard !Task.isCancelled else { break }
                guard next < urls.endIndex else { continue }
                let url = urls[next]; next += 1
                group.addTask { await self.fetch(url) }
            }
        }
    }
}
