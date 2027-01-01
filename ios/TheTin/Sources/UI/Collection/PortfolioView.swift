import SwiftUI

/// Navigation target for the tin header's total → Portfolio screen. `groupId` nil = whole tin
/// (matches `TinPagerRoute`/`GroupPagerView`'s convention); non-nil (incl. "") = one divider's
/// own trendline, tapped from that divider's landing chart (`GroupDetailView`).
struct PortfolioRoute: Hashable {
    var groupId: String? = nil
}

/// Value over time for the whole tin, or (when `groupId` is set) one divider: value + cost-basis
/// chart and stat row. The whole-tin view shows only the whole tin — per-divider performance
/// lives with each divider (2026-07-17 UX pass).
/// Casual tier ships `price_history` empty → download-size notice (same pattern as card detail).
/// Layout follows mockup variant B ("chart-hero"):
/// headline value+Δ on one line, dominant chart, stats demoted to a 3-up card row below the
/// chart, then the divider list.
struct PortfolioView: View {
    @Bindable var model: CollectionModel
    var groupId: String? = nil
    @State private var range: Range = .all

    /// nil = whole tin; "" = the ungrouped stack; anything else = that divider's own name.
    private var title: String {
        guard let groupId else { return "Portfolio" }
        return groupId.isEmpty ? "No divider" : (model.groups.first { $0.id == groupId }?.name ?? "Portfolio")
    }

    private var series: PortfolioSeries? {
        guard let groupId else { return model.portfolio.series }
        return model.portfolio.groupSeries[groupId]
    }

    /// Portfolio ranges are longer than card detail's (collections span years): 3M/6M/1Y/All.
    enum Range: String, CaseIterable, Identifiable {
        case m3 = "3M", m6 = "6M", y1 = "1Y", all = "All"
        var id: String { rawValue }
        var days: Int? {
            switch self {
            case .m3: return 90
            case .m6: return 180
            case .y1: return 365
            case .all: return nil
            }
        }
    }

    private var tier: CatalogTier { CatalogTier(rawValue: AppConfig.catalogTier) ?? .average }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding()
        }
        .supportMoment(.portfolioValue, when: (series?.cardsWithHistory ?? 0) > 0)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.entries) { await refresh() }
        // A new rate changes which euro amounts the dollar series can hold.
        .task(id: model.moneyContext.rate?.usdPerEur) { await refresh() }
    }

    private func refresh() async {
            await model.portfolio.refresh(entries: model.allEntries, prices: model.prices,
                                          variantsByCard: model.variantsByCard,
                                          conditionsByCard: model.conditionsByCard,
                                          matrixByCard: model.matrixByCard,
                                          gradedByPrintingByCard: model.gradedByPrintingByCard,
                                          usdPerEur: model.moneyContext.rate?.usdPerEur)
    }

    /// How the dollar series is drawn in the display currency.
    private func display(_ series: PortfolioSeries) -> SeriesDisplay {
        model.moneyContext.series(hasConvertedParts: series.convertedCopies > 0)
    }

    @ViewBuilder private var content: some View {
        if tier == .casual {
            historyNotice
        } else if let series {
            if series.totalCards == 0 {
                Text(groupId == nil ? "Add cards to your tin to see its value over time."
                                    : "Add cards to this divider to see its value over time.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if series.cardsWithHistory == 0 {
                // Spec edge case: every card missing history — no chart, coverage note only.
                Label("None of your \(series.totalCards) cards have price history yet — check back after the next catalog update.",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                headline(series)
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                PriceHistoryChart(series: chartSeries(series), showsRangePicker: false,
                                  currency: display(series).currency,
                                  converted: display(series).converted)
                statCardRow(series)
                paidNotes(series)
                if let note = display(series).note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                if series.leftOutForRate > 0 {
                    Text("^[\(series.leftOutForRate) copy](inflect: true) in euros left out of the chart until there is an exchange rate.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if series.cardsWithHistory < series.totalCards {
                    Text("Based on \(series.cardsWithHistory) of \(series.totalCards) cards with price history.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                // The deliberate asymmetry, stated out loud. `sealed_product` carries a market
                // price and no history table, so sealed can contribute to the total above but can
                // never appear in this chart. Excluding it from the total instead would make the
                // headline wrong in order to make two numbers agree.
                if sealed.boxes > 0 {
                    Text("The chart covers cards only — sealed products have no price history.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                SupportNote(moment: .portfolioValue)
            }
        } else {
            ProgressView("Building portfolio history…").frame(maxWidth: .infinity)
        }
    }

    // MARK: pieces

    /// Points within the selected trailing range, anchored to the newest point (data can be stale).
    private func sliced(_ points: [PortfolioPoint]) -> [PortfolioPoint] {
        guard let days = range.days, let last = points.last else { return points }
        let cutoff = last.date.addingTimeInterval(-Double(days) * 86_400)
        return points.filter { $0.date >= cutoff }
    }

    /// Value (area-filled primary) + Cost basis (gray overlay, omitted when nobody entered paid prices).
    private func chartSeries(_ series: PortfolioSeries) -> [PriceSeries] {
        let pts = sliced(series.points)
        let d = display(series)
        var out = [PriceSeries(name: "Value", points: pts.map { PricePoint(date: $0.date, value: d.value($0.value)) })]
        if (pts.last?.costBasis ?? 0) > 0 {
            out.append(PriceSeries(name: "Cost basis",
                                   points: pts.map { PricePoint(date: $0.date, value: d.value($0.costBasis)) }))
        }
        return out
    }

    /// Sealed counts toward the WHOLE tin's value only — a divider holds cards, and sealed is a
    /// section beside the dividers rather than inside one, so a per-divider portfolio has none.
    private var sealed: (total: Money, priced: Int, boxes: Int) {
        groupId == nil ? model.sealedValue : (.zero, 0, 0)
    }

    /// Variant B headline: big value + range delta on one line (stat row demoted below the chart).
    ///
    /// The headline is cards + sealed; the delta beside it is cards ONLY, because sealed has no
    /// price history to have moved over the selected range. Applying the card delta to a total
    /// that includes sealed would report a percentage against a base that never participated in
    /// it. Sealed is called out on its own line beneath, so the two numbers can't be mistaken for
    /// each other.
    private func headline(_ series: PortfolioSeries) -> some View {
        let pts = sliced(series.points)
        let d = display(series)
        let ctx = model.moneyContext
        let cardsUsd = pts.last?.value ?? 0
        let start = pts.first?.value ?? 0
        let delta = cardsUsd - start
        let sealed = self.sealed
        let cards = d.money(cardsUsd)
        let now = cards + sealed.total
        let nowFraction = MoneyFormat.compactFraction(now)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ctx.text(now, fraction: nowFraction))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .animatedNumber(now.parts.values.reduce(0, +))
                    .accessibilityLabel(ctx.spoken(now, fraction: nowFraction))
                Text(signed(d.money(delta)) + (start > 0 ? String(format: " (%+.1f%%)", delta / start * 100) : ""))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(delta >= 0 ? Color.statusPositive : Color.statusNegative)
            }
            if sealed.boxes > 0 {
                Text("\(ctx.text(cards, fraction: 0)) in cards · \(ctx.text(sealed.total, fraction: 0)) in ^[\(sealed.boxes) sealed box](inflect: true)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let asOf = model.priceAsOf { AsOfLabel(date: asOf) }
        }
    }

    /// Variant B's card row below the chart: what you paid, change vs. paid, coverage — plus what
    /// you've realised once anything has been sold.
    ///
    /// "Change vs. paid" is `(what you hold + what you got for what you sold) − what you paid`,
    /// over the cards where you typed a price (`PaidComparison`), grading fees included.
    /// All three terms are needed. Comparing only held value against total basis reports a phantom
    /// loss the size of everything you've ever sold; dropping sold cards from both sides instead —
    /// which is what happened when the entries list became sold-filtered — makes a losing sale
    /// *improve* the number, by exactly the realised loss (measured on device: paid 170, worth 163,
    /// sold 155, number went UP $7).
    private func statCardRow(_ series: PortfolioSeries) -> some View {
        let pts = sliced(series.points)
        let d = display(series)
        let ctx = model.moneyContext
        let paid = series.paid
        let basis = pts.last?.costBasis ?? 0
        let realised = pts.last?.realised ?? 0
        return HStack(spacing: 8) {
            if !paid.isEmpty {
                statCard(label: "You paid", value: ctx.text(d.money(paid.cost)), tint: .secondary)
                statCard(label: "Change vs. paid", value: signed(d.money(paid.change)),
                         tint: paid.change >= 0 ? Color.statusPositive : Color.statusNegative)
            } else if basis > 0 {
                // Prices typed in, and nothing yet to hold them against.
                statCard(label: "You paid", value: ctx.text(d.money(basis)), tint: .secondary)
            }
            // Only once something has actually gone — otherwise it's a row of zero for a thing
            // most people never do.
            if realised > 0 {
                statCard(label: "Sold for", value: ctx.text(d.money(realised)),
                         tint: .secondary)
            }
            statCard(label: "Coverage", value: "\(series.cardsWithHistory) / \(series.totalCards)", tint: .primary)
        }
    }

    /// Which cards "Change vs. paid" speaks for, when it isn't all of them, and what was spent on grading.
    @ViewBuilder private func paidNotes(_ series: PortfolioSeries) -> some View {
        if let coverage = series.paid.coverage {
            Text(coverage).font(.footnote).foregroundStyle(.secondary)
        }
        if series.paid.fees > 0 {
            Text("What you paid includes \(model.moneyContext.text(display(series).money(series.paid.fees))) in grading fees.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func signed(_ m: Money) -> String {
        let v = m.single?.value ?? 0
        // A zero change still reads "+$0.00", as it always has.
        let text = model.moneyContext.signedText(m, fraction: MoneyFormat.compactFraction(m))
        return v == 0 ? "+" + text : text
    }

    private func statCard(label: String, value: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    /// Same visual pattern as CardDetailView's history notice. Copy rule: this is a
    /// download-size fact, never an upsell — say "free" out loud (PRODUCT.md anti-reference).
    private var historyNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Price history isn't in the Small catalog", systemImage: "chart.line.uptrend.xyaxis")
                .font(.subheadline.weight(.medium))
            Text("Choose the Standard or Complete catalog in Settings to chart your tin's value over time. Every option is free.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}
