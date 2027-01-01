import SwiftUI

/// Show mode: scan a stack at a dealer's table, see what it costs at 70/80/90% of market against
/// the cash you brought. Nothing enters the tin until "Bought these", which files the stack with
/// what you paid. Works on the scan tray, so the scanner needs no second mode.
struct ShowModeView: View {
    @Bindable var staging: ScanStagingStore
    let collection: CollectionModel
    let store: CatalogStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showModePercent") private var percent = 80
    @AppStorage("showModeBudget") private var budgetText = ""
    @State private var seller = ""
    @State private var excluded: Set<String> = []
    @State private var buying = false
    @State private var tables = TradePrices()

    private var lines: [ScanDraft] { staging.drafts.filter { !excluded.contains($0.id) } }
    private var budget: Double? { EntryFormView.parseAmount(budgetText) }

    var body: some View {
        let totals = ShowMath.totals(lines: lines.map { (market($0), $0.qty) }, percent: percent, budget: budget)
        List {
            Section {
                Picker("Offer", selection: $percent) {
                    ForEach(ShowMath.percents, id: \.self) { Text("\($0)%").tag($0) }
                }
                .pickerStyle(.segmented)
                // The deal runs in the display currency: the budget is typed in it, and what you
                // pay is saved in it on each card.
                TextField("Cash budget (\(MoneyContext.current.display.code))", text: $budgetText).keyboardType(.decimalPad)
            }
            Section {
                LabeledContent("Market", value: usd(totals.market))
                LabeledContent("At \(percent)%", value: usd(totals.offer)).bold()
                if let left = totals.left {
                    LabeledContent(left >= 0 ? "Left in budget" : "Over budget", value: usd(abs(left)))
                        .foregroundStyle(left >= 0 ? Color.primary : Color.statusNegative)
                }
                if totals.unpriced > 0 {
                    Text("\(totals.unpriced) card\(totals.unpriced == 1 ? "" : "s") without a price for \(totals.unpriced == 1 ? "its" : "their") condition or grade — not counted.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                if staging.drafts.isEmpty {
                    Text("Scan cards and they appear here. Nothing is added to your tin until you buy them.")
                        .foregroundStyle(.secondary)
                }
                ForEach(staging.drafts) { d in
                    let off = excluded.contains(d.id)
                    Button {
                        if off { excluded.remove(d.id) } else { excluded.insert(d.id) }
                    } label: {
                        HStack {
                            Image(systemName: off ? "circle" : "checkmark.circle.fill")
                            VStack(alignment: .leading) {
                                Text(name(d)).strikethrough(off)
                                Text(detail(d))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ShowMath.offer(market: market(d), percent: percent, qty: d.qty).map(usd) ?? "—")
                                .monospacedDigit()
                        }
                    }
                    .tint(.primary)
                }
            } header: { Text("The stack") } footer: {
                Text("Tap a card to leave it out of the deal.")
            }
            if !lines.isEmpty {
                Section {
                    TextField("Bought from (optional)", text: $seller)
                    Button("Bought these — add \(lines.reduce(0) { $0 + $1.qty }) to the tin") { buy() }
                        .disabled(buying)
                } footer: {
                    Text("Each card is saved with its share of what you paid at \(percent)%. Cards left out stay in the scan tray.")
                }
            }
        }
        .navigationTitle("Show mode")
        .task(id: staging.drafts.map(\.cardId)) { loadMarkets() }
    }

    /// One card's market in the display currency, at the condition or grade and printing set on it in the
    /// tray, read the same way the trade table reads it. An LP card used to be offered a share of
    /// the Near Mint price. Another language: Cardmarket's all-languages euro price, never the
    /// English printing's dollar price. nil when the catalog has no price for that condition or grade, or it
    /// can't be brought into the display currency: "—", not counted.
    private func marketMoney(_ d: ScanDraft) -> Money? {
        var tables = tables
        tables.ctx = MoneyContext.current
        return tables.market(d)
    }
    private func market(_ d: ScanDraft) -> Double? { marketMoney(d)?.only(MoneyContext.current.display) }
    /// Any figure on the screen converted at the rate.
    private var converted: Bool { lines.contains { marketMoney($0)?.converted == true } }
    /// "LP · ×3", or a slab's "CGC 9.5".
    private func detail(_ d: ScanDraft) -> String {
        let what = ShareItems.gradeText(d.entry()) ?? d.condition.rawValue
        return d.qty > 1 ? "\(what) · ×\(d.qty)" : what
    }
    private func name(_ d: ScanDraft) -> String { (try? store.card(id: d.cardId))?.name ?? d.cardId }
    /// An amount in the display currency, "≈" when any market on the table was converted.
    private func usd(_ v: Double) -> String {
        (converted ? "≈ " : "") + MoneyFormat.plain(v, MoneyContext.current.display)
    }

    private func loadMarkets() {
        let ids = Array(Set(staging.drafts.map(\.cardId)))
        tables = TradePrices.load(cardIds: ids, from: store)
    }

    private func buy() {
        buying = true
        let deal = lines
        let pct = percent
        let from = seller.trimmingCharacters(in: .whitespaces)
        let currency = MoneyContext.current.display
        Task {
            var bought: [String] = []
            for d in deal {
                var draft = d
                draft.acquiredVia = .bought
                guard await collection.commitScan(draft, to: .tin, pricePaid: ShowMath.offer(market: market(d), percent: pct, qty: d.qty),
                                                  acquiredAt: Date(), acquiredFrom: from.isEmpty ? nil : from,
                                                  currency: currency) else { continue }
                bought.append(d.id)
            }
            for id in bought { staging.remove(id: id) }
            excluded = []
            buying = false
            if bought.count == deal.count { dismiss() }
        }
    }
}
