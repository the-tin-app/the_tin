import GRDB
import XCTest
@testable import TheTin

/// Wishlist target alerts (ALERTS.md). There are deliberately NO "mover" tests: percentage movers
/// were deleted with the first alert system (74207f3) and must not come back through this door.
final class PriceAlertsTests: XCTestCase {

    // MARK: crossings (pure)

    /// The wishlist sheet says alerts are off only while they are, and sends you to iOS Settings when
    /// that is where they are off.
    func testTheTargetFieldSpeaksUpOnlyWhileAlertsAreOff() {
        XCTAssertNil(PriceAlertHint.of(isEnabled: true, authorization: .authorized))
        XCTAssertNil(PriceAlertHint.of(isEnabled: true, authorization: .notDetermined), "not read yet")
        XCTAssertEqual(PriceAlertHint.of(isEnabled: false, authorization: .notDetermined), .turnOn)
        XCTAssertEqual(PriceAlertHint.of(isEnabled: false, authorization: .authorized), .turnOn)
        XCTAssertEqual(PriceAlertHint.of(isEnabled: false, authorization: .denied), .openSettings)
        XCTAssertEqual(PriceAlertHint.of(isEnabled: true, authorization: .denied), .openSettings)
    }

    func testCrossingFiresOnlyOnTheEdge() {
        let targets = ["a": 10.0]
        XCTAssertEqual(PriceAlerts.crossings(old: ["a": 12], new: ["a": 9], targets: targets).map(\.cardId), ["a"])
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 9], new: ["a": 8], targets: targets).isEmpty,
                      "already under target last time: that is state, not news")
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 12], new: ["a": 11], targets: targets).isEmpty)
    }

    func testLandingExactlyOnTheTargetCounts() {
        XCTAssertEqual(PriceAlerts.crossings(old: ["a": 12], new: ["a": 10], targets: ["a": 10]).count, 1)
    }

    func testNoTargetOrNoBaselineNeverCrosses() {
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 12], new: ["a": 1], targets: [:]).isEmpty)
        XCTAssertTrue(PriceAlerts.crossings(old: [:], new: ["a": 1], targets: ["a": 10]).isEmpty,
                      "no previous price: it may have been cheap for a year before it was added")
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 12], new: [:], targets: ["a": 10]).isEmpty)
    }

    func testSubDollarTargetsAreNoise() {
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 0.9], new: ["a": 0.4], targets: ["a": 0.5]).isEmpty)
    }

    func testChangedPrintingBasisSuppressesTheCrossing() {
        XCTAssertTrue(PriceAlerts.crossings(old: ["a": 12], new: ["a": 9], targets: ["a": 10],
                                            changedBasis: ["a"]).isEmpty)
        XCTAssertEqual(PriceAlerts.changedBasis(oldPrintings: ["a": "holo", "b": "holo"],
                                                newPrintings: ["a": "reverse", "b": "holo", "c": "x"]), ["a"])
        XCTAssertTrue(PriceAlerts.changedBasis(oldPrintings: nil, newPrintings: ["a": "holo"]).isEmpty,
                      "unknown before is not a change")
    }

    func testCrossingsLeadWithTheBestDeal() {
        let c = PriceAlerts.crossings(old: ["a": 20, "b": 20], new: ["a": 9, "b": 5],
                                      targets: ["a": 10, "b": 10])
        XCTAssertEqual(c.map(\.cardId), ["b", "a"])
    }

    // MARK: copy

    func testUpToThreeGetOneAlertEachAndMoreBecomeADigest() {
        let names = ["a": "Pikachu", "b": "Mew", "c": "Eevee", "d": "Ditto"]
        func crossing(_ id: String) -> PriceAlerts.Crossing { .init(cardId: id, target: 10, newUsd: 8) }
        let three = PriceAlerts.alerts(for: ["a", "b", "c"].map(crossing), names: names)
        XCTAssertEqual(three.count, 3)
        XCTAssertEqual(three[0].title, "Pikachu is at your price")
        XCTAssertEqual(three[0].body, "Market price $8. Your target was $10.")
        let four = PriceAlerts.alerts(for: ["a", "b", "c", "d"].map(crossing), names: names)
        XCTAssertEqual(four.count, 1)
        XCTAssertEqual(four[0].title, "4 wishlist cards are at your price")
        XCTAssertTrue(four[0].body.hasSuffix(", …"))
    }

    func testCopyNeverPromisesSpeedOrAvailability() {
        let all = PriceAlerts.alerts(for: [.init(cardId: "a", target: 10, newUsd: 8)], names: ["a": "Pikachu"])
        let text = all.map { $0.title + " " + $0.body }.joined().lowercased()
        for word in ["now", "instant", "hurry", "available", "in stock", "just"] {
            XCTAssertFalse(text.contains(word), "alert copy must not say “\(word)” (DESIGN.md: nothing may promise speed)")
        }
    }

    func testUsdFormatting() {
        XCTAssertEqual(PriceAlerts.usd(210), "$210")
        XCTAssertEqual(PriceAlerts.usd(3.5), "$3.50")
    }

    func testSnapshotWithoutPrintingsStillDecodes() throws {
        let json = #"{"catalogVersion":3,"asOf":"2026-07-25","prices":{"a":10}}"#
        let snapshot = try JSONDecoder().decode(PriceAlerts.Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.prices["a"], 10)
        XCTAssertNil(snapshot.printings)
    }

    // MARK: service (reads a real catalog file and a real wants.json)

    private final class SpyNotifier: LocalNotifier {
        var posted: [(String, String)] = []
        func requestAuthorization() async -> Bool { true }
        func authorizationStatus() async -> NotificationStatus { .authorized }
        func post(title: String, body: String) async { posted.append((title, body)) }
    }

    private struct Rig {
        let dir: URL, wantsURL: URL, snapshotURL: URL, db: String
        let notifier = SpyNotifier()
        func service(enabled: Bool) -> PriceAlertsService {
            PriceAlertsService(snapshotURL: snapshotURL, wantsURL: wantsURL, notifier: notifier, isEnabled: { enabled })
        }
        func setPrice(_ usd: Double) throws {
            try DatabaseQueue(path: db).write { try $0.execute(sql: "UPDATE price_latest SET raw_usd = ? WHERE card_id = ?",
                                                               arguments: [usd, FixtureCatalog.knownCardId]) }
        }
    }

    private func rig(target: Double?, startPrice: Double) throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wants = dir.appendingPathComponent("wants.json")
        var entry = WantEntry(); entry.targetUsd = target
        try JSONEncoder().encode([FixtureCatalog.knownCardId: entry]).write(to: wants)
        let r = Rig(dir: dir, wantsURL: wants, snapshotURL: dir.appendingPathComponent("snapshot.json"),
                    db: try FixtureCatalog.copyToTemp())
        try r.setPrice(startPrice)
        return r
    }

    func testFirstRunOnlyRecordsABaseline() async throws {
        let r = try rig(target: 10, startPrice: 8) // already under target: not news on the first run
        let posted = await r.service(enabled: true).runAfterInstall(version: 1, dbPath: r.db)
        XCTAssertTrue(posted.isEmpty)
        let snap = try JSONDecoder().decode(PriceAlerts.Snapshot.self, from: Data(contentsOf: r.snapshotURL))
        XCTAssertEqual(snap.prices[FixtureCatalog.knownCardId], 8, "the wished card's price is captured")
    }

    func testCrossingBetweenTwoInstallsPostsOneLocalAlertThenStaysQuiet() async throws {
        let r = try rig(target: 10, startPrice: 20)
        let service = r.service(enabled: true)
        _ = await service.runAfterInstall(version: 1, dbPath: r.db)
        try r.setPrice(9)
        let first = await service.runAfterInstall(version: 2, dbPath: r.db)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(r.notifier.posted.count, 1)
        // The same catalog again (silent push AND foreground check both ran): no second alert.
        _ = await service.runAfterInstall(version: 2, dbPath: r.db)
        // And a further night still under target is state, not news.
        try r.setPrice(8)
        _ = await service.runAfterInstall(version: 3, dbPath: r.db)
        XCTAssertEqual(r.notifier.posted.count, 1)
    }

    func testOffPostsNothingButStillAdvancesTheBaseline() async throws {
        let r = try rig(target: 10, startPrice: 20)
        let off = r.service(enabled: false)
        _ = await off.runAfterInstall(version: 1, dbPath: r.db)
        try r.setPrice(9)
        _ = await off.runAfterInstall(version: 2, dbPath: r.db)
        XCTAssertTrue(r.notifier.posted.isEmpty)
        // Switching alerts on must not announce the crossing that happened while they were off.
        _ = await r.service(enabled: true).runAfterInstall(version: 3, dbPath: r.db)
        XCTAssertTrue(r.notifier.posted.isEmpty)
    }

    func testACardWithoutATargetNeverAlerts() async throws {
        let r = try rig(target: nil, startPrice: 20)
        let service = r.service(enabled: true)
        _ = await service.runAfterInstall(version: 1, dbPath: r.db)
        try r.setPrice(1.5)
        let posted = await service.runAfterInstall(version: 2, dbPath: r.db)
        XCTAssertTrue(posted.isEmpty)
    }
}
