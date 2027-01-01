import SwiftUI

/// Prices always carry their as-of date (user preference on record).
struct AsOfLabel: View {
    let date: String

    var body: some View {
        Text("as of \(date)")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

/// A non-English copy's price: Cardmarket's euro price, which covers every language of the card,
/// and says so — on screen and to VoiceOver — so it can't be taken for this copy's own price.
/// In euros it is shown as is; in dollars it is converted at the saved rate and marked "≈", or,
/// with no rate yet, left in euros.
struct EuroPriceLabel: View {
    let value: Double?
    var hidesNoData: Bool = false
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        let ctx = MoneyContext.current
        if hidesPrices {
            EmptyView()
        } else if let money = ctx.eur(value) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(ctx.text(money)).font(.caption.bold()).monospacedDigit()
                Text(CardLanguage.euroSource).font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(ctx.spoken(money)), \(CardLanguage.euroSource)")
        } else if !hidesNoData {
            Text("no data").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A price in the display currency. `value` is a catalog DOLLAR price (every catalog price but
/// `raw_eur` is); pass `money` for anything already worked out in the display currency, such as a
/// market price from `MoneyContext.market` or a total.
struct PriceLabel: View {
    private let usd: Double?
    private let money: Money?
    /// Show nothing instead of "no data" when there's no value.
    ///
    /// "no data" means *the catalog can't price this* — an honest and useful thing to say about a
    /// card you own. It's the wrong thing to say about a card you've sold, where there is no
    /// current value to report by definition. Absent ≠ missing.
    var hidesNoData: Bool = false
    @Environment(\.hidesPrices) private var hidesPrices

    init(value: Double?, hidesNoData: Bool = false) {
        self.usd = value
        self.money = nil
        self.hidesNoData = hidesNoData
    }

    init(money: Money?, hidesNoData: Bool = false) {
        self.usd = nil
        self.money = money
        self.hidesNoData = hidesNoData
    }

    var body: some View {
        let ctx = MoneyContext.current
        let money = self.money ?? ctx.usd(usd)
        if hidesPrices {
            // Collecting mode: no value, and no "no data" either — that would be a claim about
            // pricing on a screen that has stopped talking about it.
            EmptyView()
        } else if let money, !money.isEmpty {
            Text(ctx.text(money)).font(.caption.bold()).monospacedDigit().wholeAmount()
                .animatedNumber(money.single?.value ?? 0)
                .accessibilityLabel(ctx.spoken(money))
        } else if !hidesNoData {
            Text("no data").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One copy's price in its row: the display-currency value, and — for a copy in another language,
/// priced at Cardmarket's all-languages euro figure — the caption saying so.
struct CopyPriceLabel: View {
    let language: CardLanguage
    let value: Money?
    var hidesNoData: Bool = false
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        if language == .en || hidesPrices {
            PriceLabel(money: value, hidesNoData: hidesNoData)
        } else if let value, !value.isEmpty {
            let ctx = MoneyContext.current
            TrailingColumn(spacing: 0) {
                Text(ctx.text(value)).font(.caption.bold()).monospacedDigit().wholeAmount()
                // Words, not a number: where the price stands on one line, these may still wrap.
                Text(CardLanguage.euroSource).font(.caption2).foregroundStyle(.secondary).lineLimit(nil)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(ctx.spoken(value)), \(CardLanguage.euroSource)")
        } else if !hidesNoData {
            Text("no data").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The footnote under a total: whether any of it was converted and at which day's rate, or —
/// with no rate yet — that its dollars and euros are shown apart. Nothing for a total that is
/// all in one currency, unconverted.
struct ConversionNote: View {
    let money: Money?
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        if !hidesPrices, let text = Self.text(money, rate: MoneyContext.current.rate) {
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }

    static func text(_ money: Money?, rate: ExchangeRate?) -> String? {
        guard let money else { return nil }
        if money.parts.count > 1 {
            return "Dollars and euros shown apart — no exchange rate yet."
        }
        guard money.converted, let rate else { return nil }
        return "≈ Includes amounts converted at the ECB rate of \(rate.dateText)."
    }
}
