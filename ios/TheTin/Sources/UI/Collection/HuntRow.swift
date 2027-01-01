import SwiftUI

/// One hunted card, rendered identically wherever hunting appears — the Watching screen's
/// leading section and Wanted → Hunting. Extracted so the two surfaces cannot drift: they are
/// two entry points to one list, not two lists.
///
/// No "save this search" coaching caption. Verified against live eBay on 2026-08-01: opening
/// this link launches the eBay app with the category, Buy It Now and price band intact, and
/// eBay itself offers to save the search at exactly that moment. Saying it ourselves is noise.
///
/// ⚠️ The button says "Find one on eBay" and nothing here implies speed. eBay's saved-search
/// alert is a DAILY email — there is no faster free route, and no copy may suggest otherwise.
/// See `docs/superpowers/specs/2026-08-01-price-alert-delivery-design.md` §8.3.
struct HuntRow: View {
    let card: CardRecord
    let entry: WantEntry?
    let setName: String?
    let printedTotal: Int?
    let marketUsd: Double?
    /// Cardmarket's price — the market for a euro target, and the one shown in euros.
    var marketEur: Double? = nil
    /// 7-day change. `nil` on the casual tier, where `price_delta` ships with zero rows.
    var delta7d: Double? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The price, with the budget after it, or under it when the type is too large for both.
    private var priceLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                     : AnyLayout(HStackLayout(spacing: 4))
    }

    var body: some View {
        let target = entry?.targetUsd
        let ctx = MoneyContext.current
        // Shown in the display currency; the green "at your price" test compares the target with
        // the market in the target's own currency, so a rate move never turns it green.
        let market: Money? = ctx.display == .eur && marketEur != nil ? Money(marketEur!, .eur) : ctx.usd(marketUsd)
        let comparable = entry?.marketForTarget(usd: marketUsd, eur: marketEur)
        HStack(alignment: .top, spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.name).font(.headline).rowName(lines: 2)
                if let market, let target, let budget = ctx.typed(target, entry?.currencyValue ?? .usd) {
                    priceLayout {
                        Text(ctx.text(market))
                            .foregroundStyle((comparable ?? .infinity) <= target ? Color.statusPositive : .primary)
                            .wholeAmount()
                            .accessibilityLabel(ctx.spoken(market))
                        Text(Self.budget(ctx.text(budget), largeType: typeSize.isAccessibilitySize))
                            .foregroundStyle(.secondary)
                            .wholeAmount()
                            .accessibilityLabel("budget \(ctx.spoken(budget))")
                    }
                    .font(.subheadline)
                }
                if let hunt = entry?.hunt {
                    HStack(spacing: 6) {
                        Text(hunt.minCondition.floorLabel)
                        if let delta7d {
                            let d = Self.delta(delta7d)
                            Text(d.text)
                                .foregroundStyle(d.isFlat ? AnyShapeStyle(.secondary)
                                                 : AnyShapeStyle(delta7d < 0 ? Color.statusPositive
                                                                             : Color.statusNegative))
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if let url = Self.huntURL(card: card, entry: entry, setName: setName,
                                          printedTotal: printedTotal, marketUsd: marketUsd,
                                          rate: ctx.rate) {
                    Link(destination: url) {
                        Label("Find one on eBay", systemImage: "magnifyingglass")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// The dot joins the budget to the price before it. On a line of its own there is nothing to join.
    static func budget(_ amount: String, largeType: Bool) -> String {
        largeType ? "Budget \(amount)" : "· budget \(amount)"
    }

    /// A weekly move, and whether it rounds to nothing.
    ///
    /// ⚠️ **The flat threshold must match the DISPLAY precision.** This renders whole percent,
    /// so anything under 0.5% shows as "0%" — and an arrow plus a colour beside "0%" claims a
    /// direction the number itself denies. Shipped that way for a few hours on 2026-08-01 and
    /// read as broken on a card that had barely moved. `DeltaBadge` has the same rule with a
    /// tighter bound (0.0005) because it shows one decimal; the bound follows the format, not
    /// the other way round.
    struct Delta {
        let text: String
        /// True when the move rounds to zero at this precision — render it neutral, not green.
        let isFlat: Bool
    }

    /// "↓14% this week" / "↑3% this week" / "unchanged this week".
    static func delta(_ pct: Double) -> Delta {
        let whole = Int((abs(pct) * 100).rounded())
        guard whole > 0 else { return Delta(text: "unchanged this week", isFlat: true) }
        return Delta(text: "\(pct < 0 ? "↓" : "↑")\(whole)% this week", isFlat: false)
    }

    /// The eBay hunt URL for one row. Static and value-only — no store, no view state — so the
    /// wiring is testable without a view host. The denominator is the highest-value token in
    /// the query and reached production as `nil` once already; it needs a test that can fail.
    static func huntURL(card: CardRecord, entry: WantEntry?, setName: String?,
                        printedTotal: Int?, marketUsd: Double? = nil,
                        rate: ExchangeRate? = nil) -> URL? {
        guard entry?.hunt != nil else { return nil }
        // eBay.com bands prices in dollars: a euro budget is converted at the saved rate, or
        // left off (no band) when there is none — never passed through as if it were dollars.
        return MarketplaceLinks.ebayHunt(
            name: card.name,
            setName: setName,
            number: card.number,
            total: MarketplaceLinks.denominator(number: card.number, printedTotal: printedTotal),
            maxUsd: entry?.targetInDollars(rate: rate),
            marketUsd: marketUsd)
    }
}
