import SwiftUI
import TipKit

/// Edit a wishlist card's priority / price target / notes / hunt. Writes via `WantsModel.update`,
/// which no-ops if the card isn't wanted, so this is only presented for wanted cards.
struct WishlistEditSheet: View {
    let card: CardRecord
    /// The card's catalog prices: the dollar market and Cardmarket's euros, so the sheet can show
    /// and seed the market in whichever currency the target is typed in.
    let price: PriceRecord?
    let wants: WantsModel
    /// Open with Hunting already on and a budget seeded from market price.
    ///
    /// The second door into hunting: the eBay search is gated on `entry.hunt != nil` and this
    /// sheet was the only place to set one, so the feature was invisible to anyone who never
    /// opened it. Deliberately still a SHEET rather than a one-tap action — `save()` drops a
    /// hunt with no budget, so a one-tap "hunt this" would silently store nothing.
    var armHunt: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app: AppModel?
    /// Price alerts were switched on from this sheet, so it says so where it said they were off.
    @State private var turnedOnAlerts = false

    @State private var priority: WantPriority = .normal
    @State private var targetText = ""
    @State private var notes = ""
    @State private var hunting = false
    @State private var minCondition: CardCondition = .hp
    @State private var targetCurrency: Currency = .usd
    /// The currency the target is typed in. An existing target keeps its own; a new one starts in
    /// the display currency. Saved on the entry (`WantEntry.currency`).
    @FocusState private var targetFocused: Bool

    /// Conditions offered as a floor. DMG is absent on purpose: "I'll take a damaged one"
    /// is not a floor, it's the absence of one, and nobody hunting a grail means it.
    private static let floors: [CardCondition] = [.hp, .lp, .nm]

    /// A non-positive budget is no budget: `Double("0")` is non-nil, and a zero-target hunt
    /// would be stored, promised in the footer, then silently dropped by `huntSorted`'s
    /// `target > 0` guard. One definition of "has a budget", used by the footer and by save().
    ///
    /// `Double(_:)` only accepts "." while `.decimalPad` shows the LOCALE's separator, so a
    /// French "300,00" parsed as nil — and since save() writes `targetUsd = budget` and drops
    /// the hunt when the budget is nil, opening the sheet and pressing Done deleted both fields.
    /// Static and separator-injectable so that can be tested without a view host.
    static func parseBudget(_ text: String,
                            separator: String = Locale.current.decimalSeparator ?? ".") -> Double? {
        let normalised = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: separator, with: ".")
        guard let v = Double(normalised), v > 0 else { return nil }
        return v
    }

    /// The budget an armed hunt starts with. Market price is the only number available at the
    /// tap site, and it is the right default: "I'd pay about what it's worth."
    ///
    /// Formatted with an explicit "." to match `parseBudget`'s canonical form, then re-parsed
    /// through the locale separator at save time. An unpriced or zero-priced card seeds EMPTY,
    /// not "0.00" — `parseBudget` rejects non-positive values, so a zero seed would arm a hunt
    /// that refuses to save and give no reason.
    static func seedBudget(marketUsd: Double?) -> String {
        guard let marketUsd, marketUsd > 0 else { return "" }
        return String(format: "%.2f", marketUsd)
    }

    private var budget: Double? { Self.parseBudget(targetText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        CardImageView(card: card, quality: "low").frame(width: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.name).font(.headline).lineLimit(2)
                            if let market = MoneyContext.current.market(price) {
                                Text("Market \(MoneyContext.current.text(market))")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel("Market \(MoneyContext.current.spoken(market))")
                            }
                        }
                    }
                }
                Section("Priority") {
                    // `.popoverTip` doesn't reliably present on a control inside a `Form` `Section`
                    // (inferred from the toolbar `Menu` result, not directly confirmed here) —
                    // `TipView` is the documented inline alternative.
                    TipView(GrailTip())
                    Picker("Priority", selection: $priority) {
                        ForEach(WantPriority.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    TextField("e.g. 25.00", text: $targetText)
                        .keyboardType(.decimalPad)
                        .focused($targetFocused)
                    Picker("Currency", selection: $targetCurrency) {
                        ForEach(Currency.allCases) { Text($0.label).tag($0) }
                    }
                    alertButton
                } header: {
                    Text("Price target (\(targetCurrency.code))")
                } footer: {
                    Text(targetNote)
                }
                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(1...4)
                }
                huntingSection
            }
            .navigationTitle("Wishlist details")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() } }
                // ⚠️ **A `.decimalPad` field in a `Form` has no way out without this.** There is no
                // return key on that keypad, and a `Form` does not dismiss on tap-outside — so the
                // keyboard stayed up over the hunting section for as long as the sheet was open.
                // Worse here than at the app's nine other decimal-pad fields, all of which already
                // had this: `huntingSection` FOCUSES this field when you switch Hunting on without
                // a budget, so the app raised a keyboard the user didn't ask for, over the footer
                // explaining why they needed one, with no way to lower it.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { targetFocused = false }
                }
            }
            .onAppear(perform: load)
            // Again on the way back from iOS Settings, where notifications may have been allowed.
            .task(id: scenePhase) { await app?.pushAlerts.refreshAuthorization() }
        }
    }

    // MARK: Price alerts

    /// A target with alerts off is reached in silence, which is worth saying where it is set.
    private var alertHint: PriceAlertHint? {
        guard PushAlertsFeature.available, let alerts = app?.pushAlerts else { return nil }
        return PriceAlertHint.of(isEnabled: alerts.isEnabled, authorization: alerts.authorization)
    }

    /// The same switch as Settings, so iOS asks for permission here exactly as it does there.
    @ViewBuilder private var alertButton: some View {
        if alertHint == .turnOn {
            Button("Turn on price alerts") {
                Task {
                    await app?.pushAlerts.setEnabled(true)
                    guard alertHint == nil else { return }
                    turnedOnAlerts = true
                    SpokenAloud.say("Price alerts are on.")
                }
            }
        } else if alertHint == .openSettings {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }

    private var targetNote: String {
        // The alert compares with the price in this currency only, so say which.
        let compared = targetCurrency == .eur ? "Compared with Cardmarket's euro price."
                                              : "Compared with the dollar market price."
        switch alertHint {
        case .turnOn?: return compared + " Price alerts are off, so you won't be told when it gets there."
        case .openSettings?: return compared + " Notifications are off for The Tin in iOS Settings, so you won't be told when it gets there."
        case nil: return turnedOnAlerts ? compared + " Price alerts are on." : compared
        }
    }

    @ViewBuilder private var huntingSection: some View {
        Section {
            TipView(HuntingTip())
            Toggle("Hunting", isOn: Binding(
                get: { hunting },
                set: { on in
                    hunting = on
                    if on, budget == nil { targetFocused = true }
                }
            ))
            if hunting {
                Picker("Condition floor", selection: $minCondition) {
                    ForEach(Self.floors) { Text($0.floorLabel).tag($0) }
                }
            }
        } header: {
            Text("Hunting")
        } footer: {
            if hunting && budget == nil {
                // A hunt with no budget has nothing to compare against, so the eBay search has
                // no ceiling and the sort has nothing to rank it by. Say so rather than saving
                // something inert.
                Text("Set a price target above — a hunt needs a budget to search against.")
            } else if hunting {
                // No expiry to mention: a hunt runs until you switch it off. Deliberately says
                // nothing about being notified — eBay's saved search is a DAILY email, and the
                // app itself no longer sends anything.
                Text("Shows this card under Watching and Wishlist → Hunting, with a one-tap search.")
            }
        }
    }

    private func load() {
        let e = wants.entry(card.id) ?? WantEntry()
        priority = e.priority
        targetText = e.targetUsd.map { String(format: "%.2f", $0) } ?? ""
        targetCurrency = e.targetUsd == nil ? MoneyContext.current.display : e.currencyValue
        notes = e.notes
        // A stored hunt is a live hunt now — there is no expiry to test.
        if let h = e.hunt {
            minCondition = h.minCondition
            hunting = true
        } else if armHunt {
            hunting = true
            // Only seed a budget the entry doesn't already have — an existing target the user
            // typed outranks market price.
            if targetText.isEmpty {
                targetText = Self.seedBudget(marketUsd: targetCurrency == .eur ? price?.rawEur : price?.rawUsd)
            }
            // No budget to seed (unpriced card) means the footer's "a hunt needs a budget"
            // is the next thing to read, so put the cursor where it points.
            if budget == nil { targetFocused = true }
        }
    }

    private func save() {
        let target = budget
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        wants.update(card.id) { e in
            e.priority = priority
            e.targetUsd = target
            // Dollars are never written, so a dollar target stays byte-identical.
            e.currency = target == nil ? nil : targetCurrency.stored
            e.notes = cleanNotes
            // A hunt without a budget has no search ceiling and nothing for `huntSorted` to
            // rank, so don't store one.
            e.hunt = (hunting && target != nil) ? Hunt(minCondition: minCondition) : nil
        }
    }
}
