import Foundation

/// Price alerts on wishlist targets: "the card you said you'd pay $X for is now at or under $X".
///
/// ## Why this exists in this shape (read before changing)
///
/// The first alert system was deleted on 2026-08-01 (74207f3) for three reasons, and this is built
/// around each of them rather than around the old code:
///
/// 1. *It only ran when the app opened, so the alert arrived while you were already looking.* Now a
///    content-free silent push from the server wakes the app after the nightly catalog publish
///    (ALERTS.md), and foreground and background refreshes run the same check as a fallback.
///    Best-effort by design: iOS may delay or drop a silent push, so no copy promises timing.
/// 2. *price_history is weekly, so percentage "movers" reported movement our data can't
///    corroborate.* There are **no movers here**. The only trigger is a card crossing the target
///    YOU set; that needs two nightly prices, not a trend.
/// 3. *Our number is an aggregate market price, not something you can buy.* The copy says "market
///    price" and never "available at".
///
/// Edge-triggered: the old price must be ABOVE the target and the new one at or below it, or a
/// card that stays cheap would notify every night. The snapshot makes that edge survive restarts,
/// and it is written even while alerts are off so switching them on never announces stale news.
enum PriceAlerts {
    /// A wishlist card that has just come down to the price you said you'd pay for it.
    struct Crossing: Equatable {
        let cardId: String
        let target: Double
        let newUsd: Double
    }

    /// Cards that crossed their target between two snapshots.
    ///
    /// A card with no previous price has no crossing: it may have been under target for a year
    /// before it was added, and announcing that as news would be a lie. `changedBasis` names cards
    /// whose quoted printing changed between snapshots; their two prices are not comparable, and
    /// a "crossing" between them is arithmetic on a basis flip, not a market move. `floorUsd`
    /// drops sub-$1 targets as noise.
    static func crossings(old: [String: Double], new: [String: Double], targets: [String: Double],
                          changedBasis: Set<String> = [], floorUsd: Double = 1.0) -> [Crossing] {
        targets.compactMap { id, target -> Crossing? in
            guard target >= floorUsd, !changedBasis.contains(id),
                  let oldUsd = old[id], let newUsd = new[id],
                  oldUsd > target, newUsd <= target else { return nil }
            return Crossing(cardId: id, target: target, newUsd: newUsd)
        }
        // Furthest under target first, so the best deal leads a digest.
        .sorted { ($0.newUsd / $0.target, $0.cardId) < ($1.newUsd / $1.target, $1.cardId) }
    }

    struct Alert: Equatable {
        let title: String
        let body: String
    }

    /// 1–3 crossings: one alert each. More: a single digest naming the first three.
    static func alerts(for crossings: [Crossing], names: [String: String]) -> [Alert] {
        guard !crossings.isEmpty else { return [] }
        func name(_ c: Crossing) -> String { names[c.cardId] ?? c.cardId }
        if crossings.count <= 3 {
            return crossings.map { c in
                Alert(title: "\(name(c)) is at your price",
                      body: "Market price \(usd(c.newUsd)). Your target was \(usd(c.target)).")
            }
        }
        let top = crossings.prefix(3).map { "\(name($0)) \(usd($0.newUsd))" }
        return [Alert(title: "\(crossings.count) wishlist cards are at your price",
                      body: top.joined(separator: ", ") + ", …")]
    }

    /// "$210" for whole dollars, "$3.75" otherwise.
    static func usd(_ value: Double) -> String {
        value == value.rounded() ? "$\(Int(value))" : String(format: "$%.2f", value)
    }

    /// What the last check saw. `printings` is a true Optional (not a defaulted property) so a
    /// snapshot written before it existed still decodes; nil reads as "basis unknown", which the
    /// guard treats as unchanged rather than changed.
    struct Snapshot: Codable, Equatable {
        var catalogVersion: Int
        var asOf: String?
        var prices: [String: Double]
        var printings: [String: String]?
    }

    /// Cards whose quoted printing differs between the old and new snapshot.
    static func changedBasis(oldPrintings: [String: String]?, newPrintings: [String: String]) -> Set<String> {
        Set(newPrintings.compactMap { id, printing -> String? in
            guard let was = oldPrintings?[id] else { return nil }
            return was == printing ? nil : id
        })
    }

    /// UserDefaults key for the opt-in. Default off: nothing is registered or asked until the
    /// person turns it on.
    static let enabledKey = "priceAlertsEnabled"
}

/// Runs after every catalog install (AppModel's install funnel): snapshot wishlist prices, diff
/// against the last snapshot, and post local notifications for target crossings if opted in.
/// Opens its own read connection, so it needs no live store and works from a background wake.
final class PriceAlertsService {
    private let snapshotURL: URL
    private let wantsURL: URL
    private let notifier: LocalNotifier
    private let isEnabled: () -> Bool

    init(snapshotURL: URL = FileManager.default
             .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
             .appendingPathComponent("wishlist-price-snapshot.json"),
         wantsURL: URL = WantsPaths.default().fileURL,
         notifier: LocalNotifier = UserNotificationNotifier(),
         isEnabled: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: PriceAlerts.enabledKey) }) {
        self.snapshotURL = snapshotURL
        self.wantsURL = wantsURL
        self.notifier = notifier
        self.isEnabled = isEnabled
    }

    func loadSnapshot() -> PriceAlerts.Snapshot? {
        (try? Data(contentsOf: snapshotURL)).flatMap { try? JSONDecoder().decode(PriceAlerts.Snapshot.self, from: $0) }
    }

    private func save(_ snapshot: PriceAlerts.Snapshot) {
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: snapshotURL, options: .atomic) }
    }

    /// Returns the alerts it posted (empty when off, first run, or nothing crossed).
    @discardableResult
    func runAfterInstall(version: Int, dbPath: String) async -> [PriceAlerts.Alert] {
        // The whole entries map: `targetUsd` lives on the entry, not the id.
        let wants = LocalWantsRepository.load(from: wantsURL)
        guard let store = try? CatalogStore(path: dbPath) else { return [] }
        defer { try? store.close() }

        let records = (try? store.prices(cardIds: Array(wants.keys))) ?? [:]
        let newPrices = records.compactMapValues(\.rawUsd)
        let newPrintings = records.compactMapValues(\.rawPrinting)

        var posted: [PriceAlerts.Alert] = []
        if isEnabled(), let old = loadSnapshot(), old.catalogVersion != version {
            let crossings = PriceAlerts.crossings(
                old: old.prices, new: newPrices, targets: wants.compactMapValues(\.targetUsd),
                changedBasis: PriceAlerts.changedBasis(oldPrintings: old.printings, newPrintings: newPrintings))
            let names = ((try? store.cards(ids: crossings.map(\.cardId))) ?? [])
                .reduce(into: [String: String]()) { $0[$1.id] = $1.name }
            posted = PriceAlerts.alerts(for: crossings, names: names)
            for alert in posted { await notifier.post(title: alert.title, body: alert.body) }
        }
        save(PriceAlerts.Snapshot(catalogVersion: version, asOf: (try? store.priceAsOf()) ?? nil,
                                  prices: newPrices, printings: newPrintings))
        return posted
    }
}
