import XCTest
@testable import TheTin

/// The euro and dollar switch: one formatter, amounts kept in the currency they were typed in,
/// and euros never added to dollars without an exchange rate.
final class MoneyTests: XCTestCase {
    private let rate = ExchangeRate(usdPerEur: 1.25, date: "2026-12-24",
                                    fetchedAt: Date(timeIntervalSince1970: 1_800_000_000))
    private var usd: MoneyContext { MoneyContext(display: .usd, rate: rate) }
    private var eur: MoneyContext { MoneyContext(display: .eur, rate: rate) }
    private let eurNoRate = MoneyContext(display: .eur, rate: nil)

    private let price = PriceRecord(cardId: "swsh7-215", rawUsd: 92.5, rawEur: 85, psa3: nil,
                                    psa7: nil, psa9: nil, psa10: 505, asOf: "2026-12-20")

    private func entry(_ language: String? = nil, qty: Int = 1, paid: Double? = nil,
                       sold: Double? = nil, currency: Currency = .usd,
                       grade: String? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: UUID().uuidString, cardId: "swsh7-215", groupId: "", qty: qty,
                                condition: "NM", grade: grade, pricePaid: paid, acquiredAt: nil,
                                acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0))
        e.language = language
        e.currency = currency.stored
        if let sold { e.soldAt = Date(timeIntervalSince1970: 100); e.soldFor = sold }
        return e
    }

    // MARK: Money

    func testEurosAndDollarsAreNeverAddedWithoutARate() {
        let total = [eurNoRate.money(10, .usd), eurNoRate.money(4, .eur)].sum()
        XCTAssertEqual(total.amount(in: .usd), 10)
        XCTAssertEqual(total.amount(in: .eur), 4)
        XCTAssertFalse(total.converted)
        XCTAssertNil(total.single)
        // The display currency leads.
        XCTAssertEqual(eurNoRate.text(total, fraction: 0), "€4 + $10")
        XCTAssertTrue(eurNoRate.spoken(total).contains("not added together"))
    }

    func testAConvertedAmountIsMarkedForTheEyeAndForVoiceOver() {
        let m = eur.money(12.5, .usd)
        XCTAssertEqual(m.only(.eur), 10)
        XCTAssertTrue(m.converted)
        XCTAssertTrue(eur.text(m).hasPrefix("≈ "))
        XCTAssertTrue(eur.spoken(m).hasPrefix("about "))
        XCTAssertTrue(eur.spoken(m).contains("ECB rate"))
        // An amount already in the display currency is shown as it is.
        let native = eur.money(3, .eur)
        XCTAssertFalse(native.converted)
        XCTAssertFalse(eur.text(native).hasPrefix("≈"))
    }

    func testAMixedTotalIsConvertedWhenThereIsARate() {
        let total = usd.money(10, .usd) + usd.money(4, .eur)
        XCTAssertEqual(total.only(.usd), 15)
        XCTAssertTrue(total.converted)
    }

    func testEuroModeShowsCardmarketUnmarkedWhereTheAppWouldShowRawUsd() {
        XCTAssertEqual(eur.market(price), Money(85, .eur))
        XCTAssertEqual(usd.market(price), Money(92.5, .usd))
        // No euro price: the dollar price converted, and marked.
        let onlyUsd = eur.market(usd: 50, eur: nil)
        XCTAssertEqual(onlyUsd?.only(.eur), 40)
        XCTAssertEqual(onlyUsd?.converted, true)
    }

    func testOneFormatterForEveryAmount() {
        XCTAssertEqual(MoneyFormat.plain(1234.5, .usd, fraction: 2), 1234.5.formatted(.currency(code: "USD").precision(.fractionLength(2))))
        XCTAssertEqual(MoneyFormat.text(.zero, display: .usd), "—")
        XCTAssertEqual(usd.signedText(Money(-3, .usd), fraction: 0), "−" + MoneyFormat.plain(3, .usd, fraction: 0))
    }

    // MARK: Valuing copies

    func testEuroModeValuesARawCopyAtCardmarketAndAGradedOneConverted() {
        let raw = GroupStats.entryMoney(entry(qty: 2), price: price, ctx: eur)
        XCTAssertEqual(raw, Money(170, .eur))                      // 2 × raw_eur, unmarked
        let graded = GroupStats.entryMoney(entry(grade: "psa10"), price: price, ctx: eur)
        XCTAssertEqual(graded?.only(.eur), 404)                    // 505 / 1.25
        XCTAssertEqual(graded?.converted, true)
    }

    func testDollarModeNowCountsOtherLanguagesConvertedAndMarked() {
        let t = GroupStats.totalMoney(entries: [entry(), entry("de", qty: 2)],
                                      prices: ["swsh7-215": price], ctx: usd)
        XCTAssertEqual(t.total.only(.usd) ?? -1, 92.5 + 170 * 1.25, accuracy: 0.001)
        XCTAssertTrue(t.total.converted)
        XCTAssertEqual(t.pricedCards, 3)
    }

    func testDollarModeWithNoRateKeepsTheEurosApart() {
        let t = GroupStats.totalMoney(entries: [entry(), entry("de", qty: 2)],
                                      prices: ["swsh7-215": price], ctx: .dollars)
        XCTAssertEqual(t.total.amount(in: .usd), 92.5)
        XCTAssertEqual(t.total.amount(in: .eur), 170)
    }

    // MARK: Typed amounts

    func testAnOldRecordHasNoCurrencyAndMeansDollars() throws {
        let json = #"{"id":"a","cardId":"swsh7-215","groupId":"","qty":1,"pricePaid":12,"addedAt":0}"#
        let old = try JSONDecoder().decode(CollectionEntry.self, from: Data(json.utf8))
        XCTAssertNil(old.currency)
        XCTAssertEqual(old.currencyValue, .usd)
        // Dollars are never written, so a dollar record stays byte-identical.
        let out = try String(decoding: JSONEncoder().encode(entry(paid: 5)), as: UTF8.self)
        XCTAssertFalse(out.contains("currency"))
        let euros = try String(decoding: JSONEncoder().encode(entry(paid: 5, currency: .eur)), as: UTF8.self)
        XCTAssertTrue(euros.contains(#""currency":"EUR""#))
        let sealed = #"{"id":"s","productId":1,"qty":1,"addedAt":0}"#
        XCTAssertEqual(try JSONDecoder().decode(SealedEntry.self, from: Data(sealed.utf8)).currencyValue, .usd)
    }

    func testAnOlderBuildCarriesTheCurrencyThroughSync() throws {
        // What the server holds: written by this build, with a currency.
        let held = try String(decoding: JSONEncoder().encode(entry(paid: 5, currency: .eur)), as: UTF8.self)
        // What an older build writes back after editing the copy: the same record without the
        // field it doesn't know. Simulated by dropping the key.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(held.utf8)) as? [String: Any])
        object.removeValue(forKey: "currency")
        object["qty"] = 2
        let local = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        // The carry is generic over unknown keys; run it as the old build's own model would by
        // using a type without the field.
        let out = SyncCodec.carryingUnknownFields(OldEntry.self, local: local, held: held)
        let back = try JSONDecoder().decode(CollectionEntry.self, from: Data(out.utf8))
        XCTAssertEqual(back.currencyValue, .eur)
        XCTAssertEqual(back.qty, 2)
    }

    /// A stand-in for an older build's `CollectionEntry`: it knows nothing of `currency`.
    private struct OldEntry: Codable {
        let id: String; let cardId: String; let groupId: String; let qty: Int
        let pricePaid: Double?; let addedAt: Date
    }

    func testAlertsCompareATargetWithThePriceInItsOwnCurrency() {
        let targets: [String: PriceAlerts.Target] = [
            "a": .init(amount: 80, currency: .eur),
            "b": .init(amount: 80, currency: .usd),
        ]
        // Card a: euros fall through 80; dollars stay above. Card b: dollars fall through 80.
        let hits = PriceAlerts.crossings(oldUsd: ["a": 100, "b": 90], newUsd: ["a": 95, "b": 79],
                                         oldEur: ["a": 85, "b": 85], newEur: ["a": 79, "b": 85],
                                         targets: targets)
        XCTAssertEqual(Set(hits.map(\.cardId)), ["a", "b"])
        XCTAssertEqual(hits.first { $0.cardId == "a" }?.currency, .eur)
        XCTAssertEqual(hits.first { $0.cardId == "b" }?.currency, .usd)
        // A snapshot from before euro targets has no euro prices: no crossing, not a false one.
        let none = PriceAlerts.crossings(oldUsd: [:], newUsd: [:], oldEur: nil, newEur: ["a": 1],
                                         targets: targets)
        XCTAssertTrue(none.isEmpty)
    }

    // MARK: Portfolio

    func testThePortfolioConvertsEuroAmountsOnlyWithARate() {
        let entries = [entry(paid: 50), entry(paid: 40, currency: .eur), entry("it", paid: 10)]
        let noRate = PortfolioHistory.series(entries: entries, histories: [:],
                                             prices: ["swsh7-215": price],
                                             variantsByCard: [:], conditionsByCard: [:])
        XCTAssertEqual(noRate.points.last?.costBasis, 50)          // the euro ones left out
        XCTAssertEqual(noRate.points.last?.value, 92.5)
        XCTAssertEqual(noRate.leftOutForRate, 2)
        let withRate = PortfolioHistory.series(entries: entries, histories: [:],
                                               prices: ["swsh7-215": price],
                                               variantsByCard: [:], conditionsByCard: [:],
                                               usdPerEur: 1.25)
        XCTAssertEqual(withRate.points.last?.costBasis ?? -1, 50 + 40 * 1.25 + 10, accuracy: 0.001)
        XCTAssertEqual(withRate.points.last?.value ?? -1, 92.5 * 2 + 85 * 1.25, accuracy: 0.001)
        XCTAssertEqual(withRate.leftOutForRate, 0)
        XCTAssertEqual(withRate.convertedCopies, 1 + 1)
    }

    func testChartsUseTodaysRateForTheWholeLineAndSaySo() {
        let s = eur.series()
        XCTAssertEqual(s.currency, .eur)
        XCTAssertEqual(s.value(125), 100)
        XCTAssertTrue(s.converted)
        XCTAssertTrue(s.note?.contains("today's ECB rate") == true)
        let dollars = usd.series()
        XCTAssertEqual(dollars.value(125), 125)
        XCTAssertNil(dollars.note)
        let none = eurNoRate.series()
        XCTAssertEqual(none.currency, .usd)
        XCTAssertFalse(none.converted)
    }

    // MARK: CSV

    func testCSVPriceColumnsStayDollarsAndTheTypedAmountRoundTrips() throws {
        let store = try FixtureCatalog.make()
        let card = try XCTUnwrap(try store.card(id: "swsh7-215"))
        let set = try XCTUnwrap(try store.set(id: "swsh7"))
        func export(_ rate: Double?) -> String {
            let data = CollectionCSV.export(entries: [entry(paid: 40, sold: 60, currency: .eur)],
                                            groups: [], cards: [card.id: card], sets: [set.id: set],
                                            prices: ["swsh7-215": price], usdPerEur: rate)
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        let withRate = export(1.25)
        let rows = withRate.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        let header = rows[0].components(separatedBy: ",")
        let fields = rows[1].components(separatedBy: ",")
        XCTAssertEqual(fields[header.firstIndex(of: "price_paid")!], "50.00")
        XCTAssertEqual(fields[header.firstIndex(of: "sold_for")!], "75.00")
        XCTAssertEqual(fields[header.firstIndex(of: "amounts_currency")!], "EUR")
        XCTAssertEqual(fields[header.firstIndex(of: "price_paid_typed")!], "40.00")
        // No rate: blank, never the euro number under a dollar heading.
        let noRate = export(nil).components(separatedBy: "\r\n")[1].components(separatedBy: ",")
        XCTAssertEqual(noRate[header.firstIndex(of: "price_paid")!], "")
        // Our own file comes back exactly as typed.
        let back = try CollectionCSVImport.importCSV(withRate, matcher: CardMatcher(store: store))
        XCTAssertEqual(back.entries.first?.pricePaid, 40)
        XCTAssertEqual(back.entries.first?.soldFor, 60)
        XCTAssertEqual(back.entries.first?.currencyValue, .eur)
    }

    // MARK: The rate

    private func defaults() -> UserDefaults {
        let name = "MoneyTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @MainActor
    func testTheRateIsFetchedAtMostDailyAndSaved() async {
        let d = defaults()
        let calls = Counter()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let c = Currencies(defaults: d, fetcher: { [rate] in calls.bump(); return rate },
                           now: { clock })
        XCTAssertNil(c.rate)
        let fetched1 = await c.fetchIfDue(); XCTAssertTrue(fetched1)
        XCTAssertEqual(c.rate?.usdPerEur, 1.25)
        let fetched2 = await c.fetchIfDue(); XCTAssertFalse(fetched2)   // same day
        XCTAssertEqual(calls.value, 1)
        // Saved: a fresh launch has it without fetching.
        XCTAssertEqual(Currencies(defaults: d, fetcher: nil).rate?.usdPerEur, 1.25)
        clock += 25 * 3600
        let fetched3 = await c.fetchIfDue(); XCTAssertTrue(fetched3)
        XCTAssertEqual(calls.value, 2)
    }

    @MainActor
    func testAFailedTryIsRetriedAfterAQuarterHourNotADay() async {
        let d = defaults()
        let calls = Counter()
        let down = Flag(true)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let c = Currencies(defaults: d, fetcher: { [rate] in
            calls.bump(); if down.value { throw URLError(.badServerResponse) }; return rate
        }, now: { clock })
        let first = await c.fetchIfDue(); XCTAssertFalse(first)
        XCTAssertEqual(calls.value, 1)
        // A down server isn't asked again on every screen…
        clock += 60
        let soon = await c.fetchIfDue(); XCTAssertFalse(soon)
        clock += 10 * 60
        let stillSoon = await c.fetchIfDue(); XCTAssertFalse(stillSoon)
        XCTAssertEqual(calls.value, 1)
        // …but is asked again after about 15 minutes, not 24 hours.
        clock += 5 * 60
        let again = await c.fetchIfDue(); XCTAssertFalse(again)
        XCTAssertEqual(calls.value, 2)
        down.value = false
        clock += Currencies.retryInterval
        let ok = await c.fetchIfDue(); XCTAssertTrue(ok)
        XCTAssertEqual(calls.value, 3)
        XCTAssertEqual(c.rate?.usdPerEur, 1.25)
        XCTAssertNil(d.object(forKey: Currencies.failureKey))
    }

    @MainActor
    func testTheDailyLimitStillHoldsAfterASuccess() async {
        let d = defaults()
        let calls = Counter()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let c = Currencies(defaults: d, fetcher: { [rate] in calls.bump(); return rate }, now: { clock })
        let ok = await c.fetchIfDue(); XCTAssertTrue(ok)
        let steps: [TimeInterval] = [Currencies.retryInterval + 1, 6 * 3600, 23 * 3600]
        for step in steps {
            clock = Date(timeIntervalSince1970: 1_800_000_000 + step)
            let again = await c.fetchIfDue(); XCTAssertFalse(again)
        }
        // Picking a currency doesn't skip the daily limit either.
        c.display = .eur
        let afterPick = await c.fetchIfDue(); XCTAssertFalse(afterPick)
        XCTAssertEqual(calls.value, 1)
        clock = Date(timeIntervalSince1970: 1_800_000_000 + 24 * 3600)
        let nextDay = await c.fetchIfDue(); XCTAssertTrue(nextDay)
        XCTAssertEqual(calls.value, 2)
    }

    @MainActor
    func testPickingADifferentCurrencyRetriesAtOnceAfterAFailure() async {
        let d = defaults()
        let calls = Counter()
        let down = Flag(true)
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let c = Currencies(defaults: d, fetcher: { [rate] in
            calls.bump(); if down.value { throw URLError(.timedOut) }; return rate
        }, now: { clock })
        let first = await c.fetchIfDue(); XCTAssertFalse(first)
        // Picking the currency it already shows changes nothing.
        c.display = .usd
        let same = await c.fetchIfDue(); XCTAssertFalse(same)
        XCTAssertEqual(calls.value, 1)
        down.value = false
        c.display = .eur
        let picked = await c.fetchIfDue(); XCTAssertTrue(picked)
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(c.rate?.usdPerEur, 1.25)
    }

    @MainActor
    func testAnAttemptSavedByBuild63Or64DoesNotBlock() async {
        let d = defaults()
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        // What 63 and 64 left behind: an attempt saved a minute ago, before a fetch that failed.
        d.set(clock.addingTimeInterval(-60), forKey: Currencies.legacyAttemptKey)
        let calls = Counter()
        let c = Currencies(defaults: d, fetcher: { [rate] in calls.bump(); return rate }, now: { clock })
        XCTAssertNil(d.object(forKey: Currencies.legacyAttemptKey))
        let fetched = await c.fetchIfDue(); XCTAssertTrue(fetched)
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(c.rate?.usdPerEur, 1.25)
    }

    @MainActor
    func testOfflineKeepsTheOldRate() async {
        let d = defaults()
        let seed = Currencies(defaults: d, fetcher: nil)
        let old = ExchangeRate(usdPerEur: 1.1, date: "2026-11-01", fetchedAt: Date(timeIntervalSince1970: 0))
        seed.save(old)
        let offline = Currencies(defaults: d, fetcher: { throw URLError(.notConnectedToInternet) })
        let fetched = await offline.fetchIfDue(); XCTAssertFalse(fetched)
        XCTAssertEqual(offline.rate, old)
        XCTAssertEqual(offline.context.money(11, .usd).only(.usd), 11)
        XCTAssertEqual(MoneyContext(display: .eur, rate: offline.rate).money(11, .usd).only(.eur) ?? -1,
                       10, accuracy: 0.0001)
    }

    @MainActor
    func testTheDisplayCurrencyIsSavedAndDollarsByDefault() {
        let d = defaults()
        let c = Currencies(defaults: d, fetcher: nil)
        XCTAssertEqual(c.display, .usd)
        c.display = .eur
        XCTAssertEqual(Currencies(defaults: d, fetcher: nil).display, .eur)
    }

    func testAnInsaneRateIsRejected() {
        let ok = #"{"usdPerEur":1.17,"date":"2026-12-24","source":"Source: ECB statistics","stale":false}"#
        XCTAssertEqual(try Currencies.decode(Data(ok.utf8), fetchedAt: Date()).usdPerEur, 1.17)
        for bad in [#"{"usdPerEur":117,"date":"2026-12-24"}"#, #"{"usdPerEur":1.1,"date":"yesterday"}"#] {
            XCTAssertThrowsError(try Currencies.decode(Data(bad.utf8), fetchedAt: Date()))
        }
    }

    // MARK: Widget

    func testAnOldWidgetSnapshotReadsAsDollars() throws {
        let json = #"{"totalValue":12,"cardCount":1,"updatedAt":0}"#
        let snap = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.currencyCode, "USD")
        XCTAssertFalse(snap.totalText.hasPrefix("≈"))
        var euros = snap
        euros.currency = "EUR"; euros.converted = true
        XCTAssertTrue(euros.totalText.hasPrefix("≈ "))
        XCTAssertTrue(euros.totalText.contains("€"))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
