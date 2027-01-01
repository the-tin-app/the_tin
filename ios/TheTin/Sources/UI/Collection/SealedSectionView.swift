import SwiftUI

/// The Sealed section of the tin: one row per sealed product you own, under a heading carrying the
/// section's own count and value.
///
/// A section rather than a divider tray. Dividers are for filing cards, and a booster box is not a
/// card you can file — mixing it into a riffle row would have meant either a card-shaped tile with
/// no card in it, or a divider whose count meant two different things.
///
/// The caller renders these directly into the tin's stack, one row per product. A tap edits; a long
/// press offers Edit and Remove.
struct SealedSectionHeader: View {
    /// In the display currency: sealed prices are dollars, converted and marked in euros.
    let value: (total: Money, priced: Int, boxes: Int)
    @Environment(\.hidesPrices) private var hidesPrices

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sealed")
                    .font(.system(.caption, design: .serif).italic().weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !hidesPrices {
                    MoneyText(money: value.total, fraction: 0)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .animatedNumber(value.total.single?.value ?? 0)
                }
            }
            // Coverage stated whenever it's partial, for the same reason the card total states
            // it: a number that silently covers less than it appears to is worse than a gap.
            Text(value.priced == value.boxes || hidesPrices
                 ? "^[\(value.boxes) box](inflect: true)"
                 : "^[\(value.boxes) box](inflect: true) · \(value.priced) priced")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }
}

/// One owned sealed product: photo, name, quantity, and what it's worth today.
struct SealedRow: View {
    let entry: SealedEntry
    /// nil when this catalog doesn't carry the product — an older artifact, or a product that has
    /// left the feed. The row still renders: you still own the box.
    let product: SealedProduct?
    @Environment(\.hidesPrices) private var hidesPrices

    private var value: Double? {
        product?.marketUsd.map { $0 * Double(entry.qty) }
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: product?.imageURL)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            RowWithTrailing(minGap: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(product?.name ?? "Sealed product \(entry.productId)")
                        .font(.subheadline).rowName(lines: 2)
                    if entry.qty > 1 {
                        Text("×\(entry.qty)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } trailing: {
                // "—", never $0: a box this catalog can't price is unknown, not worthless.
                if !hidesPrices {
                    Text(MoneyContext.current.usdText(value, fraction: 0))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(value == nil ? .secondary : .primary)
                        .accessibilityLabel(value == nil ? "no price" : MoneyContext.current.spoken(MoneyContext.current.usd(value), fraction: 0))
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
