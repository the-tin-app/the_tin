import SwiftUI

/// What you said you care about, and what it has been doing. Cards at the price you set lead: that
/// is the one thing here you asked to be told. Then hunting, because it is what you are actually
/// buying; everything under it is information, not a prompt.
///
/// ⚠️ On the **casual** tier — which is every simulator, because App Attest can't run there —
/// `price_history` and `price_delta` are empty, so only the first two sections render. That is the
/// honest degradation and it is deliberate: a section drawing a flat line would read as a real
/// trend. The footer says so in words, because a short screen otherwise reads as "nothing moved",
/// which is a different and false claim.
struct WatchingView: View {
    let store: CatalogStore
    let wants: WantsModel
    @State private var model = WatchingModel()

    var body: some View {
        List {
            if model.loaded && isEmpty { empty }
            reachedSection
            huntingSection
            tinSection
            dropsSection
            if !model.drops.isEmpty { SupportNote(moment: .wishlistDrop).listRowSeparator(.hidden) }
            grailsSection
            freshnessFooter
        }
        .listStyle(.insetGrouped)
        .supportMoment(.wishlistDrop, when: !model.drops.isEmpty)
        .cardZoomSpace()
        .navigationTitle("Watching")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(store: store, wants: wants)
            // Visiting IS what clears the dot, so this writes on the way in, not on the way out.
            AppConfig.watchingSeen = model.news.stored
        }
    }

    /// "No section will draw." ⚠️ This must mirror the section conditions EXACTLY, including
    /// `tin?.delta7d` rather than `tin` — a widget snapshot exists on the casual tier but carries
    /// no `delta7d`, so `tin != nil` reported "not empty" while every section still declined to
    /// draw, and the screen rendered as a bare footer with no heading. Caught on the simulator,
    /// not by a test, because the disagreement is between two view conditions.
    private var isEmpty: Bool {
        model.reached.isEmpty && model.hunting.isEmpty && model.drops.isEmpty && model.grails.isEmpty
            && model.tin?.delta7d == nil
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing to watch yet", systemImage: "binoculars")
        } description: {
            Text("Switch on Hunting for a card you're buying, mark one a Grail, or set a price target — and what they do next shows up here.")
        }
        .listRowSeparator(.hidden)
    }

    // MARK: Sections

    /// Market and target in the currency the target was typed in, cents and all: rounded, a card at
    /// $12.40 and a target of $12.50 would read as the same number.
    @ViewBuilder private var reachedSection: some View {
        if !model.reached.isEmpty {
            Section("Reached your price") {
                ForEach(model.reached) { item in
                    CardLink(item.id, key: "reached \(item.id)") { reachedRow(item).growsAsRow() }
                }
            }
        }
    }

    private func reachedRow(_ item: WatchingModel.ReachedItem) -> some View {
        let ctx = MoneyContext.current
        return HStack(alignment: .top) {
            RowWithTrailing {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.card.name).font(.headline).rowName(lines: 1)
                    Text("You're watching for \(ctx.text(ctx.typed(item.target, item.currency)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                MoneyText(money: ctx.money(item.market, item.currency))
                    .foregroundStyle(Color.statusPositive)
            }
        }
    }

    /// A LINK to the hunt, not the hunt itself.
    ///
    /// This section used to render the same `HuntRow`s as the Hunting segment of Wishlist — so one
    /// list existed twice, on two screens reached from two pinned rows stacked on top of each
    /// other, and `WatchingTip` existed to explain that Watching "isn't another list" while its
    /// first section was demonstrably the other list. Watching is the news; hunting is the doing.
    /// The row says how many and gets out of the way.
    @ViewBuilder private var huntingSection: some View {
        if !model.hunting.isEmpty {
            Section {
                NavigationLink(value: WantedRoute(scope: .hunting)) {
                    HStack(spacing: 10) {
                        Image(systemName: "binoculars").foregroundStyle(.tint)
                        Text("^[\(model.hunting.count) card](inflect: true) on the hunt")
                        Spacer()
                    }
                }
            } header: {
                Text("Hunting")
            }
        }
    }

    /// The tin's change over the week as an amount: total − total ÷ (1 + fraction).
    static func weekChange(_ tin: WidgetSnapshot) -> Double {
        guard let d = tin.delta7d, d > -1 else { return 0 }
        return abs(tin.totalValue - tin.totalValue / (1 + d))
    }

    /// `delta7d == nil` means no history coverage, so say nothing rather than draw a flat week.
    @ViewBuilder private var tinSection: some View {
        if let tin = model.tin, let delta = tin.delta7d {
            Section("Your tin this week") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tin.totalText)
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    // `delta7d` is a FRACTION of the week-ago value (0.042 = +4.2%). It used to be
                    // printed as dollars, so every week read "up $0". The amount is the total
                    // minus what it was a week ago, in the widget total's own currency.
                    Text("^[\(tin.cardCount) card](inflect: true) · \(delta < 0 ? "down" : "up") \(Self.weekChange(tin), format: .currency(code: tin.currencyCode).precision(.fractionLength(0))) this week")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var dropsSection: some View {
        if !model.drops.isEmpty {
            Section("Wishlist — biggest drops") {
                ForEach(model.drops) { drop in
                    CardLink(drop.id, key: "drop \(drop.id)") { dropRow(drop).growsAsRow() }
                }
            }
        }
    }

    private func dropRow(_ drop: WatchingModel.DropItem) -> some View {
        HStack(alignment: .top) {
            RowWithTrailing {
                VStack(alignment: .leading, spacing: 2) {
                    Text(drop.card.name).font(.headline).rowName(lines: 1)
                    Text(MoneyContext.current.typed(drop.targetUsd, drop.targetCurrency).map {
                        "You're watching for \(MoneyContext.current.text($0, fraction: 0))"
                    } ?? "No target set")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                TrailingColumn {
                    if let market = MoneyContext.current.market(usd: drop.marketUsd, eur: drop.marketEur) {
                        MoneyText(money: market)
                    }
                    // Always a real drop here (past DiscoverConstants.dealsMaxPct7d),
                    // so this can never be the flat case.
                    Text(HuntRow.delta(drop.pct7d).text)
                        .font(.caption).foregroundStyle(Color.statusPositive)
                }
            }
        }
    }

    @ViewBuilder private var grailsSection: some View {
        if !model.grails.isEmpty {
            Section {
                ForEach(model.grails) { grail in
                    CardLink(grail.id, key: "grail \(grail.id)") { grailRow(grail).growsAsRow() }
                }
            } header: {
                Text("Your grails")
            } footer: {
                Text("Two years of weekly history — the long view, not this week's noise.")
            }
        }
    }

    private func grailRow(_ grail: WatchingModel.GrailItem) -> some View {
        HStack(alignment: .top) {
            RowWithTrailing {
                VStack(alignment: .leading, spacing: 2) {
                    Text(grail.card.name).font(.headline).rowName(lines: 1)
                    Text("Up \(grail.trend.upWeeks) of the last \(grail.trend.totalWeeks) weeks")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                if let market = MoneyContext.current.market(usd: grail.marketUsd, eur: grail.marketEur) {
                    MoneyText(money: market)
                }
            }
        }
    }

    /// Prices always carry their as-of stamp (Caption Ledger Rule), and when the three
    /// history-backed sections are dark the screen says WHY rather than just being short.
    @ViewBuilder private var freshnessFooter: some View {
        // Shown even when empty: on the casual tier "nothing to watch yet" is only half the
        // story, and the missing-history line is the other half.
        if model.loaded {
            VStack(alignment: .leading, spacing: 6) {
                if let asOf = model.asOf { AsOfLabel(date: asOf) }
                if historyMissing {
                    Text("Weekly movement, wishlist drops and grail trends need price history, which isn't in the card data on this device. Hunting and the prices you set only need today's price.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
        }
    }

    /// True on the casual tier: no delta rows and no history rows, so three sections are empty
    /// for a reason that is not "the market was quiet".
    private var historyMissing: Bool {
        model.tin?.delta7d == nil && !model.hasWeeklyPrices && model.grails.isEmpty
    }
}

private extension View {
    /// These rows are words with no picture, so the row itself grows into the card's page.
    func growsAsRow() -> some View { growsIntoCardPage(fill: Color(.secondarySystemGroupedBackground)) }
}
