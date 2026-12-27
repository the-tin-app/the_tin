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
/// and says so — on screen and to VoiceOver — so it can't be taken for this copy's own price or
/// added to a dollar figure by eye.
struct EuroPriceLabel: View {
    let value: Double?
    var hidesNoData: Bool = false
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        if hidesPrices {
            EmptyView()
        } else if let value {
            VStack(alignment: .trailing, spacing: 0) {
                Text(value, format: .currency(code: "EUR")).font(.caption.bold()).monospacedDigit()
                Text(CardLanguage.euroSource).font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(value.formatted(.currency(code: "EUR"))), \(CardLanguage.euroSource)")
        } else if !hidesNoData {
            Text("no data").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PriceLabel: View {
    let value: Double?
    /// Show nothing instead of "no data" when there's no value.
    ///
    /// "no data" means *the catalog can't price this* — an honest and useful thing to say about a
    /// card you own. It's the wrong thing to say about a card you've sold, where there is no
    /// current value to report by definition. Absent ≠ missing.
    var hidesNoData: Bool = false
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        if hidesPrices {
            // Collecting mode: no value, and no "no data" either — that would be a claim about
            // pricing on a screen that has stopped talking about it.
            EmptyView()
        } else if let value {
            Text(value, format: .currency(code: "USD")).font(.caption.bold()).monospacedDigit()
                .animatedNumber(value)
        } else if !hidesNoData {
            Text("no data").font(.caption).foregroundStyle(.secondary)
        }
    }
}
