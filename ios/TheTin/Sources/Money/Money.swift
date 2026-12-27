import Foundation
import Observation
import SwiftUI

/// The two currencies The Tin shows. Every catalog price is one of these: `raw_eur` is Cardmarket's
/// euro price, everything else (`raw_usd`, printings, conditions, grades, sealed, history) is
/// dollars. A typed amount (paid, fees, sold for, a wishlist target) is whichever the person typed.
enum Currency: String, Codable, CaseIterable, Identifiable {
    case usd = "USD"
    case eur = "EUR"

    var id: String { rawValue }
    var code: String { rawValue }
    var label: String { self == .usd ? "US dollars" : "Euros" }
    var symbol: String { self == .usd ? "$" : "€" }
    /// Spoken name for VoiceOver ("12 dollars", "12 euros").
    var spoken: String { self == .usd ? "dollars" : "euros" }

    /// A stored currency field: nil or anything unknown means dollars, which is what every amount
    /// typed before this field existed is.
    init(stored: String?) { self = stored.flatMap(Currency.init(rawValue:)) ?? .usd }
    /// What to write: nil for dollars, so a record typed in dollars stays byte-identical.
    var stored: String? { self == .usd ? nil : rawValue }
}

/// The European Central Bank's daily reference rate, as `/rates` on the backup Worker serves it.
struct ExchangeRate: Codable, Equatable {
    /// Dollars for one euro (the bank's own quote).
    let usdPerEur: Double
    /// The bank's reference date, "YYYY-MM-DD".
    let date: String
    /// When this phone fetched it — the at-most-daily guard reads this, not `date` (the bank
    /// publishes no rate at weekends, so `date` can be three days old on a Monday morning).
    let fetchedAt: Date

    static let source = "Source: ECB statistics"

    /// "24 Dec 2026" for the bank's date; the raw string if it doesn't parse.
    var dateText: String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: date) else { return date }
        return d.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale.current))
    }
}

/// An amount ready to show in the display currency, which may not be one number.
///
/// With an exchange rate everything is converted into the display currency and `converted` says
/// whether any part of it was. WITHOUT one, an amount that would need converting stays in its own
/// currency as a separate part — so a total can be "$1,200 + €40", and euros are never added to
/// dollars by pretending the rate is 1. Every sum in the app goes through `+` here, which is what
/// makes that a guarantee rather than a convention.
struct Money: Equatable {
    private(set) var parts: [Currency: Double] = [:]
    /// True when any part was converted at the exchange rate. Shown as "≈" and said to VoiceOver.
    private(set) var converted = false

    static let zero = Money()

    init() {}
    init(_ amount: Double, _ currency: Currency, converted: Bool = false) {
        parts = [currency: amount]
        self.converted = converted
    }

    var isEmpty: Bool { parts.isEmpty }
    func amount(in currency: Currency) -> Double? { parts[currency] }
    /// The one amount, when there is exactly one currency in it.
    var single: (value: Double, currency: Currency)? {
        parts.count == 1 ? parts.first.map { ($0.value, $0.key) } : nil
    }
    /// The one amount when it is in `currency`; nil when it is in the other or in both.
    func only(_ currency: Currency) -> Double? { parts.count == 1 ? parts[currency] : nil }

    static func + (a: Money, b: Money) -> Money {
        var out = a
        for (c, v) in b.parts { out.parts[c, default: 0] += v }
        out.converted = a.converted || b.converted
        return out
    }
    static func += (a: inout Money, b: Money) { a = a + b }
    static func - (a: Money, b: Money) -> Money { a + b.scaled(by: -1) }
    func scaled(by k: Double) -> Money {
        var out = self
        out.parts = parts.mapValues { $0 * k }
        return out
    }
}

extension Sequence where Element == Money {
    func sum() -> Money { reduce(.zero, +) }
}

/// What a price means right now: the display currency and the saved rate. A value type, so pure
/// code (valuation, reports, tests) takes it as an argument; views read `MoneyContext.current`.
struct MoneyContext: Equatable {
    var display: Currency
    var rate: ExchangeRate?

    /// Dollars, no rate: exactly what the app showed before the switch existed.
    static let dollars = MoneyContext(display: .usd, rate: nil)

    /// The live context the views draw with.
    @MainActor static var current: MoneyContext { Currencies.shared.context }

    /// `amount` in `currency` as it should be shown: as is when it is already the display currency,
    /// converted (and marked) when there's a rate, otherwise left in its own currency, apart.
    func money(_ amount: Double, _ currency: Currency) -> Money {
        guard currency != display else { return Money(amount, currency) }
        Currencies.noteRateNeeded()
        guard let rate, rate.usdPerEur > 0 else { return Money(amount, currency) }
        let value = currency == .usd ? amount / rate.usdPerEur : amount * rate.usdPerEur
        return Money(value, display, converted: true)
    }

    func usd(_ amount: Double?) -> Money? { amount.map { money($0, .usd) } }
    func eur(_ amount: Double?) -> Money? { amount.map { money($0, .eur) } }
    func typed(_ amount: Double?, _ currency: Currency) -> Money? { amount.map { money($0, currency) } }

    /// The card's market price — the number the app used to read from `raw_usd`. In euros that is
    /// Cardmarket's own `raw_eur`, shown unmarked because nothing was converted; only a card with
    /// no euro price falls back to its dollar price, converted.
    func market(_ price: PriceRecord?) -> Money? { market(usd: price?.rawUsd, eur: price?.rawEur) }

    /// `market(_:)` from the two raw prices.
    func market(usd rawUsd: Double?, eur rawEur: Double?) -> Money? {
        if display == .eur, let rawEur { return Money(rawEur, .eur) }
        return usd(rawUsd)
    }

    /// Today's rate applied to a dollar series (charts): factor and whether it applies. nil when
    /// the display is dollars, or euros with no rate yet (the chart then stays in dollars and says so).
    var seriesFactor: Double? {
        guard display == .eur, let rate, rate.usdPerEur > 0 else { return nil }
        return 1 / rate.usdPerEur
    }
}

/// The one formatter every price in the app goes through.
enum MoneyFormat {
    /// "$12.34", "≈ €11.80", "$1,200 + €40". `fraction` fixes the decimals (0 for headline totals);
    /// nil uses the currency's own.
    static func text(_ money: Money, display: Currency, fraction: Int? = nil) -> String {
        guard !money.isEmpty else { return "—" }
        let body = ordered(money, display: display)
            .map { plain($0.value, $0.currency, fraction: fraction) }
            .joined(separator: " + ")
        return money.converted ? "≈ " + body : body
    }

    /// What VoiceOver says. "about 11.80 euros, converted at the ECB rate of 24 Dec 2026";
    /// "1,200 dollars and 40 euros, not added together: no exchange rate yet".
    static func spoken(_ money: Money, display: Currency, rate: ExchangeRate?, fraction: Int? = nil) -> String {
        guard !money.isEmpty else { return "no price" }
        let parts = ordered(money, display: display)
        let words = parts.map { plain($0.value, $0.currency, fraction: fraction) }
        if parts.count > 1 {
            return words.joined(separator: " and ") + ", not added together: no exchange rate yet"
        }
        guard money.converted else { return words[0] }
        let when = rate.map { " at the ECB rate of \($0.dateText)" } ?? ""
        return "about \(words[0]), converted\(when)"
    }

    /// A bare amount in one currency, no marker — for a number that is known not to be converted
    /// (a typed amount shown in its own currency, an input field's placeholder).
    static func plain(_ value: Double, _ currency: Currency, fraction: Int? = nil) -> String {
        if let fraction {
            return value.formatted(.currency(code: currency.code).precision(.fractionLength(fraction)))
        }
        return value.formatted(.currency(code: currency.code))
    }

    /// Two decimals under 1,000, none above — the compact style charts and headers used.
    static func compactFraction(_ value: Double) -> Int { abs(value) < 1000 ? 2 : 0 }
    /// The same, for the biggest part of an amount.
    static func compactFraction(_ money: Money) -> Int {
        compactFraction(money.parts.values.map(abs).max() ?? 0)
    }

    private static func ordered(_ money: Money, display: Currency) -> [(value: Double, currency: Currency)] {
        money.parts.map { ($0.value, $0.key) }
            .sorted { ($0.currency == display ? 0 : 1, $0.currency.rawValue) < ($1.currency == display ? 0 : 1, $1.currency.rawValue) }
    }
}

extension MoneyContext {
    func text(_ money: Money?, fraction: Int? = nil) -> String {
        money.map { MoneyFormat.text($0, display: display, fraction: fraction) } ?? "—"
    }
    func spoken(_ money: Money?, fraction: Int? = nil) -> String {
        money.map { MoneyFormat.spoken($0, display: display, rate: rate, fraction: fraction) } ?? "no price"
    }
    /// A catalog dollar price as text, converted when the display is euros.
    func usdText(_ amount: Double?, fraction: Int? = nil) -> String { text(usd(amount), fraction: fraction) }
    /// Sign-aware text for a change ("+$12", "−≈ €3").
    func signedText(_ money: Money, fraction: Int? = nil) -> String {
        guard let s = money.single else { return text(money, fraction: fraction) }
        let mark = money.converted ? "≈ " : ""
        let sign = s.value > 0 ? "+" : (s.value < 0 ? "−" : "")
        return sign + mark + MoneyFormat.plain(abs(s.value), s.currency, fraction: fraction)
    }
}

/// How a dollar history series (portfolio, card history, sparklines) is drawn in the display
/// currency. The catalog's history is dollars, so in euros the WHOLE line is drawn at today's rate
/// and says so; percent changes are the same either way. With no rate the line stays in dollars.
struct SeriesDisplay: Hashable {
    let factor: Double
    let currency: Currency
    let converted: Bool
    /// The line under the chart, when there is something to say.
    let note: String?

    func money(_ usd: Double) -> Money { Money(usd * factor, currency, converted: converted) }
    func value(_ usd: Double) -> Double { usd * factor }
}

extension MoneyContext {
    /// `hasConvertedParts`: the dollar series already holds amounts converted from euros (copies
    /// in other languages, amounts typed in euros).
    func series(hasConvertedParts: Bool = false) -> SeriesDisplay {
        let when = rate.map { " of \($0.dateText)" } ?? ""
        switch display {
        case .eur:
            guard let rate, rate.usdPerEur > 0 else {
                Currencies.noteRateNeeded()
                return SeriesDisplay(factor: 1, currency: .usd, converted: false,
                                     note: "Shown in dollars — no exchange rate yet.")
            }
            return SeriesDisplay(factor: 1 / rate.usdPerEur, currency: .eur, converted: true,
                                 note: "≈ Price history is in dollars, so the whole line is drawn at today's ECB rate\(when). Percent changes are unaffected.")
        case .usd:
            return SeriesDisplay(factor: 1, currency: .usd, converted: hasConvertedParts,
                                 note: hasConvertedParts ? "≈ Includes euro amounts converted at the ECB rate\(when)." : nil)
        }
    }
}

/// The display currency and the saved exchange rate, and the at-most-daily fetch.
///
/// The rate is fetched only when something on screen needs converting (`noteRateNeeded`, called
/// from `MoneyContext.money` whenever an amount isn't already in the display currency), at most
/// once a day after a success, from the backup Worker's `/rates` behind App Check. After a
/// failure it tries again after `retryInterval`, or as soon as a different currency is picked. It is saved with its date; an
/// offline phone keeps using the saved one, and a phone that has never had one shows each amount
/// in its own currency instead of adding the two.
@MainActor @Observable
final class Currencies {
    /// Never fetches under XCTest: a unit test must not reach the network, and tests that need a
    /// rate build their own `Currencies` with a fake fetcher.
    static let shared = Currencies(fetcher: BackgroundRefresh.isTesting ? nil : Currencies.liveFetch)

    static let displayKey = "displayCurrency"
    static let rateKey = "exchangeRate"
    static let failureKey = "exchangeRateLastFailure"
    /// Builds 63 and 64 saved every attempt here, before the fetch, so one failure blocked the
    /// next for a day. Read by nothing now; removed at launch so it can't block anything.
    static let legacyAttemptKey = "exchangeRateLastAttempt"
    /// After a success.
    static let minimumInterval: TimeInterval = 24 * 60 * 60
    /// After a failure: soon, but not on every screen while the server is down.
    static let retryInterval: TimeInterval = 15 * 60

    private let defaults: UserDefaults
    private let fetcher: (@Sendable () async throws -> ExchangeRate)?
    private let now: () -> Date

    var display: Currency {
        didSet {
            defaults.set(display.rawValue, forKey: Self.displayKey)
            // A different currency picked in Settings: the next need tries again at once.
            if display != oldValue { defaults.removeObject(forKey: Self.failureKey) }
        }
    }
    private(set) var rate: ExchangeRate?

    var context: MoneyContext { MoneyContext(display: display, rate: rate) }

    init(defaults: UserDefaults = .standard,
         fetcher: (@Sendable () async throws -> ExchangeRate)? = Currencies.liveFetch,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.fetcher = fetcher
        self.now = now
        display = Currency(rawValue: defaults.string(forKey: Self.displayKey) ?? "") ?? .usd
        rate = defaults.data(forKey: Self.rateKey).flatMap { try? JSONDecoder().decode(ExchangeRate.self, from: $0) }
        defaults.removeObject(forKey: Self.legacyAttemptKey)
    }

    /// Something needs converting. Cheap and callable from anywhere, any number of times a frame:
    /// it only schedules `fetchIfDue` once per run loop.
    nonisolated static func noteRateNeeded() {
        guard NeedFlag.shared.raise() else { return }
        Task { @MainActor in
            NeedFlag.shared.lower()
            await Currencies.shared.fetchIfDue()
        }
    }

    private var inFlight = false

    /// Fetches the rate unless one was fetched within the last day, or a try failed within the
    /// last `retryInterval`. Returns whether a new rate was saved. A failure keeps whatever rate
    /// is saved and is remembered only after it happened, so it holds off the next try briefly.
    @discardableResult
    func fetchIfDue() async -> Bool {
        guard let fetcher, !inFlight else { return false }
        let t = now()
        if let rate, t.timeIntervalSince(rate.fetchedAt) < Self.minimumInterval { return false }
        if let failed = defaults.object(forKey: Self.failureKey) as? Date,
           t.timeIntervalSince(failed) >= 0, t.timeIntervalSince(failed) < Self.retryInterval { return false }
        inFlight = true
        defer { inFlight = false }
        guard let fresh = try? await fetcher() else {
            defaults.set(now(), forKey: Self.failureKey)
            return false
        }
        defaults.removeObject(forKey: Self.failureKey)
        save(fresh)
        return true
    }

    func save(_ rate: ExchangeRate) {
        self.rate = rate
        if let data = try? JSONEncoder().encode(rate) { defaults.set(data, forKey: Self.rateKey) }
    }

    /// What `/rates` answers: `{usdPerEur, date, source, stale}`. Checked again here — a number
    /// outside 0.5–2.5 dollars a euro is not a rate, whatever sent it.
    struct Wire: Decodable {
        let usdPerEur: Double
        let date: String
    }

    nonisolated static func decode(_ data: Data, fetchedAt: Date) throws -> ExchangeRate {
        let wire = try JSONDecoder().decode(Wire.self, from: data)
        guard wire.usdPerEur.isFinite, (0.5...2.5).contains(wire.usdPerEur),
              wire.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
        else { throw CatalogError.badResponse }
        return ExchangeRate(usdPerEur: wire.usdPerEur, date: wire.date, fetchedAt: fetchedAt)
    }

    /// GET /rates on the backup Worker with an App Check token. Sends nothing about the phone or
    /// its collection — the request is the same for everyone.
    nonisolated static let liveFetch: @Sendable () async throws -> ExchangeRate = {
        var req = URLRequest(url: AppConfig.backupBaseURL.appendingPathComponent("rates"))
        req.timeoutInterval = 20
        try await Authorizers.appCheck()(&req, false)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw CatalogError.badResponse }
        return try decode(data, fetchedAt: Date())
    }
}

/// One pending "fetch the rate" hop at a time.
private final class NeedFlag: @unchecked Sendable {
    static let shared = NeedFlag()
    private let lock = NSLock()
    private var raised = false
    func raise() -> Bool { lock.withLock { if raised { return false }; raised = true; return true } }
    func lower() { lock.withLock { raised = false } }
}

/// A price in the display currency. Draws "≈" on a converted amount and tells VoiceOver it was
/// converted and at which day's rate. Honors Collecting mode like `PriceLabel`.
struct MoneyText: View {
    let money: Money?
    var fraction: Int? = nil
    var noData: String? = "no data"
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        let ctx = MoneyContext.current
        if hidesPrices {
            EmptyView()
        } else if let money, !money.isEmpty {
            Text(ctx.text(money, fraction: fraction))
                .monospacedDigit()
                .accessibilityLabel(ctx.spoken(money, fraction: fraction))
        } else if let noData {
            Text(noData).foregroundStyle(.secondary)
        }
    }
}

enum MoneyMath {
    /// Fractional change from `old` to `new` (0.44 = +44%), when both are one amount in the same
    /// currency. nil when either is in two currencies or they are in different ones — with no
    /// rate there is no honest percentage between dollars and euros.
    static func change(from old: Money, to new: Money) -> Double? {
        guard let o = old.single, let n = new.single, o.currency == n.currency, o.value != 0 else { return nil }
        return (n.value - o.value) / abs(o.value)
    }
}

extension CatalogStore {
    /// Cardmarket's raw euro price per card — what a preview tile shows in euros
    /// (`MoneyContext.market(usd:eur:)` with `previewPrices` as the dollar side).
    func previewEur(cardIds: [String]) throws -> [String: Double] {
        guard !cardIds.isEmpty else { return [:] }
        return try prices(cardIds: cardIds).compactMapValues(\.rawEur)
    }
}
