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
        /// The new price, in `currency` — the target's own. Named for the dollar case it began as.
        let newUsd: Double
        var currency: Currency = .usd
    }

    /// A wishlist target and the currency it was typed in.
    struct Target: Equatable {
        let amount: Double
        let currency: Currency
    }

    /// Targets split by currency, each compared only with the price in its own currency: a euro
    /// target against Cardmarket's `raw_eur`, a dollar target against `raw_usd`. Nothing is
    /// converted, so an alert can't fire on an exchange-rate move.
    static func crossings(oldUsd: [String: Double], newUsd: [String: Double],
                          oldEur: [String: Double]?, newEur: [String: Double],
                          targets: [String: Target], changedBasis: Set<String> = []) -> [Crossing] {
        let usd = crossings(old: oldUsd, new: newUsd,
                            targets: targets.filter { $0.value.currency == .usd }.mapValues(\.amount),
                            changedBasis: changedBasis)
        // Euro prices have no printing basis to flip, and a snapshot from before euro targets has
        // no euro prices — no previous price, no crossing, as for a newly added card.
        let eur = crossings(old: oldEur ?? [:], new: newEur,
                            targets: targets.filter { $0.value.currency == .eur }.mapValues(\.amount))
            .map { Crossing(cardId: $0.cardId, target: $0.target, newUsd: $0.newUsd, currency: .eur) }
        return (usd + eur).sorted { ($0.newUsd / $0.target, $0.cardId) < ($1.newUsd / $1.target, $1.cardId) }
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
                      body: "Market price \(amount(c.newUsd, c.currency)). Your target was \(amount(c.target, c.currency)).")
            }
        }
        let top = crossings.prefix(3).map { "\(name($0)) \(amount($0.newUsd, $0.currency))" }
        return [Alert(title: "\(crossings.count) wishlist cards are at your price",
                      body: top.joined(separator: ", ") + ", …")]
    }

    /// "$210" for whole dollars, "$3.75" otherwise.
    static func usd(_ value: Double) -> String { amount(value, .usd) }

    /// "$210" / "€3.75" — whole amounts without cents. The symbol leads in both, as elsewhere in
    /// the app, so an alert reads the same in either currency.
    static func amount(_ value: Double, _ currency: Currency) -> String {
        value == value.rounded() ? "\(currency.symbol)\(Int(value))" : String(format: "\(currency.symbol)%.2f", value)
    }

    /// What the last check saw. `printings` is a true Optional (not a defaulted property) so a
    /// snapshot written before it existed still decodes; nil reads as "basis unknown", which the
    /// guard treats as unchanged rather than changed.
    struct Snapshot: Codable, Equatable {
        var catalogVersion: Int
        var asOf: String?
        var prices: [String: Double]
        var printings: [String: String]?
        /// Cardmarket euro prices, for euro targets. Optional: a snapshot written before euro
        /// targets existed decodes, and its euro side reads as "no previous price".
        var eurPrices: [String: Double]?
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

/// What to say beside a target when reaching it would go unannounced. nil while alerts are on.
enum PriceAlertHint: Equatable {
    /// The app's own switch is off.
    case turnOn
    /// iOS won't let the app notify, whatever its switch says, and only iOS Settings changes that.
    case openSettings

    static func of(isEnabled: Bool, authorization: NotificationStatus) -> PriceAlertHint? {
        if authorization == .denied { return .openSettings }
        return isEnabled ? nil : .turnOn
    }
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
        let newEur = records.compactMapValues(\.rawEur)
        let newPrintings = records.compactMapValues(\.rawPrinting)

        var posted: [PriceAlerts.Alert] = []
        if isEnabled(), let old = loadSnapshot(), old.catalogVersion != version {
            let targets = wants.compactMapValues { w in
                w.targetUsd.map { PriceAlerts.Target(amount: $0, currency: w.currencyValue) }
            }
            let crossings = PriceAlerts.crossings(
                oldUsd: old.prices, newUsd: newPrices, oldEur: old.eurPrices, newEur: newEur, targets: targets,
                changedBasis: PriceAlerts.changedBasis(oldPrintings: old.printings, newPrintings: newPrintings))
            let names = ((try? store.cards(ids: crossings.map(\.cardId))) ?? [])
                .reduce(into: [String: String]()) { $0[$1.id] = $1.name }
            posted = PriceAlerts.alerts(for: crossings, names: names)
            for alert in posted { await notifier.post(title: alert.title, body: alert.body) }
        }
        save(PriceAlerts.Snapshot(catalogVersion: version, asOf: (try? store.priceAsOf()) ?? nil,
                                  prices: newPrices, printings: newPrintings, eurPrices: newEur))
        return posted
    }
}
