import SwiftUI

/// The Movers tab: what your tin did over the selected window, biggest dollar mover first.
///
/// Deliberately money-first rather than chart-first (`PRODUCT.md` anti-reference: finance-app
/// coldness) — the cards still carry the screen, the number just says why you're looking.
struct MoversView: View {
    @Bindable var model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    /// The same app-wide key `DeltaBadge`/`DeltaPeriodPicker` read, so changing the window here
    /// changes every change badge in the app — one period, one meaning.
    @AppStorage("deltaPeriod") private var periodRaw: String = DeltaPeriod.d1.rawValue
    /// Your holdings, or the whole catalog. Persisted: which question you're asking tends to hold
    /// for a session ("what did my tin do" vs "what should I be chasing").
    ///
    /// Empty means never chosen, which is NOT the same as choosing "My Cards" — and the difference
    /// is the whole first run. Defaulted to `.mine`, this tab opened on "Nothing in your tin yet"
    /// while the Market segment beside it was full of exactly the price data the app exists to
    /// show. Three of five tabs were empty or blocked on day one and this was the cheapest of them
    /// to fix. Touching the picker writes a real value and the fallback stops applying forever.
    @AppStorage("moversScope") private var scopeRaw: String = ""
    /// A 3–12 month window, when one is picked here. Stored apart from `deltaPeriod` on purpose:
    /// the long windows are Movers' own (Tomas: "more options, not replacing them"), so picking
    /// one leaves every change badge in the app on its short window. "" = a short window is in use.
    @AppStorage("moversLongWindow") private var longRaw: String = ""
    /// Catalog movers for the current period; reloaded when the period changes, not per body pass.
    @State private var market: [Movers.MarketRow] = []
    /// Long-window changes for the cards you own, loaded from price history when a long window is on.
    @State private var longDeltas: [String: LongDelta] = [:]

    private var longWindow: LongWindow? { LongWindow(rawValue: longRaw) }
    private var windowLabel: String { longWindow?.label ?? period.label }
    private var windowShort: String { longWindow?.short ?? period.short }

    enum Scope: String, CaseIterable {
        case mine, market
        var label: String { self == .mine ? "My Cards" : "Market" }
    }

    private var period: DeltaPeriod { DeltaPeriod(rawValue: periodRaw) ?? .d1 }
    /// The stored choice, or — before one has been made — whichever segment has something in it.
    private var scope: Scope {
        Scope(rawValue: scopeRaw) ?? (model.entries.isEmpty ? .market : .mine)
    }
    /// Reads the RESOLVED scope and writes a real one, so the segmented control always shows a
    /// selection (a `""` selection matches no tag and renders as nothing selected) and the first
    /// tap is what turns the fallback off.
    private var scopeSelection: Binding<String> {
        Binding(get: { scope.rawValue }, set: { scopeRaw = $0 })
    }
    private var tier: CatalogTier { CatalogTier(rawValue: AppConfig.catalogTier) ?? .average }

    /// Cheap enough to compute in `body`: it's arithmetic over dictionaries `CollectionModel`
    /// already holds in memory — no SQLite reads, unlike the portfolio series.
    private var summary: Movers.Summary {
        if longWindow != nil {
            return LongMoves.summary(entries: model.entries, value: { model.entryValue($0) }, deltas: longDeltas)
        }
        return Movers.summary(entries: model.entries, prices: model.prices,
                       deltasByCard: model.deltasByCard,
                       variantsByCard: model.variantsByCard,
                       conditionsByCard: model.conditionsByCard,
                       matrixByCard: model.matrixByCard,
                       gradedByPrintingByCard: model.gradedByPrintingByCard,
                       period: period)
    }

    var body: some View {
        let summary = summary
        List {
            Section {
                header(summary)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            if scope == .mine, !summary.rows.isEmpty {
                Section {
                    ForEach(summary.rows) { row in
                        // Opens on the copy that moved the tin most, so the card shows the
                        // printing (and tints the condition) this row's number came from.
                        NavigationLink(value: CardID(raw: row.cardId,
                                                     highlight: CardHighlight(printing: row.printing,
                                                                              condition: row.condition))) {
                            MoverRow(row: row, card: try? store.card(id: row.cardId))
                        }
                    }
                } footer: {
                    coverageFooter(summary)
                }
                SupportNote(moment: .myMovers).listRowSeparator(.hidden)
            }
            if scope == .market, !market.isEmpty {
                Section {
                    ForEach(market) { row in
                        // The row quotes whichever printing moved most; opening on the card's
                        // default printing instead is how "+38%" became "+1.2%" one tap later.
                        NavigationLink(value: CardID(raw: row.cardId,
                                                     highlight: CardHighlight(
                                                        printing: row.printing.flatMap(CardVariant.init(rawValue:)),
                                                        condition: nil))) {
                            MarketMoverRow(row: row, card: try? store.card(id: row.cardId),
                                           owned: ownedIds.contains(row.cardId),
                                           wanted: wants?.isWanted(row.cardId) ?? false)
                        }
                    }
                } footer: {
                    Text("Cards over \(Movers.marketFloorUsd, format: .currency(code: "USD").precision(.fractionLength(0))), by percent moved. Cheaper cards swing on rounding alone.")
                }
            }
        }
        .listStyle(.plain)
        .supportMoment(.myMovers, when: scope == .mine && !summary.rows.isEmpty)
        .overlay { emptyState(summary) }
        // Keyed on the RESOLVED scope, not `scopeRaw`: unset, `scopeRaw` is "" and never changes
        // until the picker is touched, so the market load this fallback exists to trigger would
        // never run and the segment would open empty — the same bug in a new place.
        .task(id: "\(periodRaw)|\(longRaw)|\(scope.rawValue)|\(model.catalogGeneration)") { await loadMarket() }
        .task(id: "\(longRaw)|\(model.catalogGeneration)|\(model.entries.count)") { await loadLongDeltas() }
        .navigationTitle("Movers")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: CardID.self) { cardID in
            if let card = try? store.card(id: cardID.raw) {
                CardDetailView(model: CardDetailModel(store: store, card: card,
                                                      history: CatalogPriceHistory(store: store)),
                               store: store, collection: model, wants: wants,
                               highlight: cardID.highlight)
            }
        }
    }

    // MARK: pieces

    @ViewBuilder private func header(_ summary: Movers.Summary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Scope", selection: scopeSelection) {
                ForEach(Scope.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            if scope == .mine {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // No coverage is NOT a $0.00 move. `price_delta` only carries a window once
                    // the catalog has built that much history (30d is the long pole), and until
                    // then a bold "+$0.00 last month" is the app asserting something it doesn't
                    // know. An em dash says the same thing honestly.
                    Text(hasWindowData(summary) ? signed(summary.totalImpact) : "—")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .animatedNumber(summary.totalImpact)
                        .foregroundStyle(hasWindowData(summary) ? tint(summary.totalImpact) : .secondary)
                    Text(hasWindowData(summary) ? windowLabel : "no \(windowShort) data yet")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hasWindowData(summary)
                    ? "Your tin is \(summary.totalImpact >= 0 ? "up" : "down") \(MoneyContext.current.spoken(MoneyContext.current.usd(abs(summary.totalImpact)))) \(longWindow == nil ? "since " : "")\(windowLabel)"
                    : "No price changes for \(windowLabel) have reached the catalog yet")
            } else {
                // No total to headline: these aren't your cards, so there's no holding to sum.
                Text("Biggest movers \(windowLabel)")
                    .font(.headline)
            }
            MoversWindowPicker(periodRaw: $periodRaw, longRaw: $longRaw)
            if let asOf = model.priceAsOf { AsOfLabel(date: asOf) }
        }
    }

    private var ownedIds: Set<String> { Set(model.entries.map(\.cardId)) }

    /// False when the catalog carries no change at all for this window — which is "we don't know
    /// yet", not "nothing moved". The two look identical in the data (an absent `pct_30d` and a
    /// zero one both produce no rows) and only this denominator tells them apart.
    private func hasWindowData(_ summary: Movers.Summary) -> Bool { summary.cardsWithData > 0 }

    private func loadMarket() async {
        guard scope == .market else { return }
        let store = self.store
        let period = self.period
        let long = self.longWindow
        market = await Task.detached {
            if let long {
                return (try? store.topLongMovers(window: long, minUsd: Movers.marketFloorUsd,
                                                 limit: Movers.marketLimit)) ?? []
            }
            return (try? store.topMovers(period: period, minUsd: Movers.marketFloorUsd,
                                         limit: Movers.marketLimit)) ?? []
        }.value
    }

    private func loadLongDeltas() async {
        guard let long = longWindow else { longDeltas = [:]; return }
        let store = self.store
        let ids = Array(Set(model.entries.filter(LongMoves.measures).map(\.cardId)))
        longDeltas = await Task.detached {
            (try? store.longDeltas(cardIds: ids, window: long)) ?? [:]
        }.value
    }

    private func coverageFooter(_ summary: Movers.Summary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // The one list here of different cards: three copies of one are a single line, marked ×3.
            Text("^[\(summary.rows.count) different card](inflect: true) moved, one line each however many copies you have.")
            if longWindow != nil {
                Text("Based on \(summary.cardsWithData) of your \(summary.totalCards) cards. Changes over months use each card's Near Mint price history, so graded and played copies aren't counted, and a card whose history doesn't reach back that far is left out rather than shown on a shorter window.")
            } else if summary.cardsWithData < summary.totalCards {
                Text("Based on \(summary.cardsWithData) of your \(summary.totalCards) cards with price changes for this window.")
            }
        }
    }

    @ViewBuilder private func emptyState(_ summary: Movers.Summary) -> some View {
        // `publish-tiers.ts` empties price_delta for the Small catalog, exactly as it does
        // price_history — so there is nothing to show and the honest reason is a download-size
        // one. Same words as the portfolio and price-history notices: never an upsell, and it
        // says "free" out loud (PRODUCT.md anti-reference).
        if tier == .casual {
            VStack(alignment: .leading, spacing: 6) {
                Label("Price changes aren't in the Small catalog", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.medium))
                Text("Choose the Standard or Complete catalog in Settings to see what your cards — and the market — are doing. Every option is free.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            .padding()
        } else if scope == .market {
            // "Nothing moved" was a claim; an empty window is an absence of one. 30d in particular
            // stays empty until the catalog has built a month of history behind it.
            if market.isEmpty {
                ContentUnavailableView("No \(windowShort) data yet", systemImage: "hourglass",
                                       description: Text(longWindow != nil
                                            ? "No card's price history reaches back that far yet. Try a shorter window."
                                            : "Price changes for \(period.label) haven't reached the catalog yet — they fill in as it builds history. Try a shorter window."))
            }
        } else if model.entries.isEmpty {
            ContentUnavailableView("Nothing in your tin yet", systemImage: "chart.line.uptrend.xyaxis",
                                   description: Text("Add a card and this is where you'll see what it does."))
        } else if summary.rows.isEmpty {
            if !hasWindowData(summary) {
                ContentUnavailableView("No \(windowShort) data yet", systemImage: "hourglass",
                                       description: Text(longWindow != nil
                                            ? "None of your raw Near Mint cards has price history reaching back that far yet. Try a shorter window."
                                            : "Price changes for \(period.label) haven't reached the catalog for your cards yet — they fill in as it builds history. Try a shorter window."))
            } else {
                ContentUnavailableView("Nothing moved \(windowLabel)", systemImage: "equal.circle",
                                       description: Text("Your cards held their value. Try a longer window."))
            }
        }
    }

    /// A dollar change from the catalog, in the display currency ("+$12", "−≈ €3").
    private func signed(_ v: Double) -> String {
        let ctx = MoneyContext.current
        let text = ctx.signedText(ctx.usd(v) ?? .zero, fraction: MoneyFormat.compactFraction(v))
        return v == 0 ? "+" + text : text
    }

    private func tint(_ v: Double) -> Color {
        abs(v) < 0.005 ? .secondary : (v > 0 ? .green : .red)
    }
}

/// Movers' window picker: the three short windows every badge in the app shares, plus 3–12
/// months, which are Movers' alone. Picking a short one also sets the app-wide badge window, as
/// before; picking a long one leaves it alone.
struct MoversWindowPicker: View {
    @Binding var periodRaw: String
    @Binding var longRaw: String

    var body: some View {
        Picker("Window", selection: Binding(
            get: { longRaw.isEmpty ? periodRaw : longRaw },
            set: { v in
                if LongWindow(rawValue: v) != nil { longRaw = v } else { periodRaw = v; longRaw = "" }
            })) {
            ForEach(DeltaPeriod.allCases, id: \.rawValue) { Text($0.short).tag($0.rawValue) }
            ForEach(LongWindow.allCases) { Text($0.short).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
    }
}

/// A card the market moved that you may not own — percent-first, since there's no holding to
/// value. Badged when it's already in your tin or on your wishlist, which is the whole point:
/// spotting a card you're hunting climbing before you buy it.
private struct MarketMoverRow: View {
    let row: Movers.MarketRow
    let card: CardRecord?
    let owned: Bool
    let wanted: Bool

    var body: some View {
        HStack(spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 44)
                .overlay(alignment: .topTrailing) {
                    if owned || wanted { CardBadges(owned: owned, wanted: wanted).scaleEffect(0.85) }
                }
            RowWithTrailing {
                VStack(alignment: .leading, spacing: 1) {
                    Text(card?.name ?? row.cardId).rowName(lines: 1)
                    HStack(spacing: 4) {
                        Text(MoneyContext.current.usdText(row.usd)).monospacedDigit().wholeAmount()
                        // Which printing moved: "+40%" means different things for Unlimited and
                        // 1st Edition, and quoting one while pricing the other is what produced
                        // the impossible percentages.
                        if let printing = row.printing {
                            Text("· \(printing)").lineLimit(1)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                Text((row.pct > 0 ? "+" : "−") + abs(row.pct).formatted(.percent.precision(.fractionLength(1))))
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(row.pct > 0 ? Color.statusPositive : Color.statusNegative)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(card?.name ?? row.cardId), \(MoneyContext.current.spoken(MoneyContext.current.usd(row.usd))), \(row.pct >= 0 ? "up" : "down") \(abs(row.pct).formatted(.percent.precision(.fractionLength(1))))\(wanted ? ", on your wishlist" : "")\(owned ? ", in your tin" : "")")
    }
}

/// One card's move: art, what you hold, and the dollars it put on (or took off) the tin.
private struct MoverRow: View {
    let row: Movers.Row
    let card: CardRecord?

    var body: some View {
        HStack(spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 44)
            RowWithTrailing {
                VStack(alignment: .leading, spacing: 1) {
                    Text(card?.name ?? row.cardId).rowName(lines: 1)
                    Text("×\(row.qty) · \(MoneyContext.current.usdText(row.value))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } trailing: {
                TrailingColumn(spacing: 1) {
                    Text(signed(row.impact))
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(row.impact > 0 ? Color.statusPositive : Color.statusNegative)
                    if let pct = row.pct {
                        Text(pct, format: .percent.precision(.fractionLength(1)))
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let name = card?.name ?? row.cardId
        let direction = row.impact >= 0 ? "up" : "down"
        let amount = MoneyContext.current.spoken(MoneyContext.current.usd(abs(row.impact)))
        return "\(name), \(row.qty) \(row.qty == 1 ? "copy" : "copies"), \(direction) \(amount)"
    }

    private func signed(_ v: Double) -> String {
        let ctx = MoneyContext.current
        let text = ctx.signedText(ctx.usd(v) ?? .zero)
        return v == 0 ? "+" + text : text
    }
}
