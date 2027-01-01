import SwiftUI

/// Where a trade opens from. Carries the other person's shared list when there is one, so a
/// deep-linked trade and a hand-built one land on exactly the same screen.
struct TradeSessionRoute: Hashable {
    var offer: ShareList.Payload? = nil
    /// Your owned entry ids to put on the table, one copy each (a trade match's proposal).
    var yours: [String] = []
}

/// A trade, across a table.
///
/// Two columns and a balance between them. The screen exists to answer one question out loud —
/// who is favored and by how much — to two people who are about to act on the answer, so every
/// number on it states what it is a share of and admits when it doesn't know.
///
/// Nothing in the tin is written until Execute. See `TradeSession` for why there is no trade ledger.
/// What's on the table is kept on this phone as you go (`UnfinishedTradeStore`), so leaving the
/// screen loses nothing and "Start over" is the way to clear it.
struct TradeSessionView: View {
    @Bindable var model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    /// Incoming cards land here for review rather than straight into a divider. nil in contexts
    /// without a scanner tray, which disables execution rather than dropping the cards.
    var staging: ScanStagingStore? = nil
    /// A snapshot is written before the trade mutates anything — same safety rail as sync's
    /// seeding choice. nil in previews/tests.
    var backup: BackupService? = nil
    /// The list someone shared, if this trade opened from their link.
    var offer: ShareList.Payload? = nil
    /// Your rows to start with, by entry id — from a trade match. Ids no longer owned are skipped.
    var seedYours: [String] = []
    /// Lets the "their side" picker scan a card in rather than making you type a name you can't
    /// read off the table. nil where the pack isn't reachable, which hides the camera button.
    var pack: ScannerPackModel? = nil
    /// Shows the staged cards straight after executing, so filing them is the obvious next step
    /// rather than something you discover later.
    var onExecuted: (() -> Void)? = nil

    /// Which picker is up. ONE `@State` and one `.sheet`, not a Bool and a sheet per side.
    ///
    /// Two `.sheet` modifiers on one view is the case SwiftUI silently drops — the same bug
    /// StagingReviewView, ScanView and CardDetailView each carry a comment about. This screen
    /// stacked three presentations on the same List (two pickers plus the execute dialog), and
    /// the symptom was the one that pattern always produces: the sheet presents, and then a
    /// re-render lands on it and it comes back EMPTY. Adding a card re-renders this view by
    /// definition, so "their side" went blank on the tap that was supposed to work.
    private enum PickingSide: String, Identifiable {
        case yours, theirs
        var id: String { rawValue }
    }
    @State private var session: TradeSession?
    @State private var picking: PickingSide?
    @State private var confirmingExecute = false
    @State private var confirmingStartOver = false
    @State private var executing = false
    /// The unfinished trade, while this screen asks what to do with it and the cards it opened with.
    @State private var unfinished: UnfinishedTrade.Restored?
    /// Said above a trade that was picked up again. nil once you start over.
    @State private var pickedUpNote: String?
    /// The cards this screen opened with are on the table, rather than another trade you kept.
    @State private var seeded = false
    private var drafts: UnfinishedTradeStore { .shared }
    /// Opened with cards on it: a friend's list, or a trade match.
    private var isSeeded: Bool { offer != nil || !seedYours.isEmpty }
    /// Set once the trade is written. Holds the whole plan, because undoing needs the rows as
    /// they were and the ids the plan minted — not just the knowledge that something happened.
    @State private var executed: TradePlan?
    /// The decimal pad has no return key, so without a Done button of our own there is no way off
    /// the cash field at all — you can't tap past it, because the rows behind it are a List.
    @FocusState private var cashFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let executed {
                // The trade REPLACES the screen once it's written. Leaving the columns editable
                // would offer taps that change nothing — the session is in memory and the write
                // already happened.
                recorded(executed)
            } else if let session {
                content(session)
            } else if let unfinished {
                unfinishedChoice(unfinished)
            } else {
                TinLoadingView(label: "Setting up…")
            }
        }
        .navigationTitle("Trade")
        .navigationBarTitleDisplayMode(.inline)
        // Your side is looked up by id, so not before the tin has been read: a link can open this
        // screen during launch, and every card would look gone.
        .task(id: model.hasLoadedEntries) {
            if model.hasLoadedEntries { setTable() }
        }
    }

    // MARK: Opening

    /// Runs each time the screen appears: first to set the table, then to read it again, because a
    /// trade opened on top of this one (a friend's link) may have replaced or finished it.
    private func setTable() {
        guard executed == nil else { return }
        if let session {
            pickedUpNote = session.pickUp(owned: model.entries).changes
            return
        }
        guard let kept = drafts.trade else { return start(keeping: false) }
        let today = kept.restored(owned: model.entries, ctx: MoneyContext.current)
        if today.isEmpty { start(keeping: false) }
        else if isSeeded { unfinished = today }   // never merged or cleared without asking
        else { start(keeping: true) }
    }

    /// - Parameter keeping: start from the unfinished trade rather than an empty table.
    private func start(keeping: Bool, seeding: Bool = true) {
        let s = TradeSession(store: store, drafts: drafts)
        if keeping {
            let when = drafts.trade?.savedAt.formatted(.relative(presentation: .named)) ?? ""
            let changes = s.pickUp(owned: model.entries).changes
            pickedUpNote = ["Your unfinished trade, last changed \(when).", changes].compactMap { $0 }.joined(separator: " ")
        } else {
            s.startOver()
        }
        if seeding {
            if let offer { s.seedTheirSide(from: offer) }
            for id in seedYours {
                if let entry = model.entries.first(where: { $0.id == id && !$0.isSold }) { s.offer(entry) }
            }
        }
        seeded = seeding
        session = s
        unfinished = nil
    }

    /// Cards arrived (a friend's list, a match) while another trade was still on the table. Neither
    /// is touched until you say; going back leaves both as they are.
    private func unfinishedChoice(_ kept: UnfinishedTrade.Restored) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("You have an unfinished trade").font(.headline)
                    Text(unfinishedSummary(kept)).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            Section {
                Button("Keep my unfinished trade") { start(keeping: true, seeding: false) }
                // Your side laid out, and now their list: the two belong together.
                if offer != nil, seedYours.isEmpty, kept.theirs.lines.isEmpty {
                    Button("Add their cards to it") { start(keeping: true) }
                }
                Button("Start a new trade with these cards", role: .destructive) { start(keeping: false) }
            } footer: {
                Text("A new trade clears the unfinished one. Cards in your tin aren't touched.")
            }
        }
        .listStyle(.insetGrouped)
    }

    private func unfinishedSummary(_ kept: UnfinishedTrade.Restored) -> String {
        func cards(_ n: Int) -> String { n == 1 ? "1 card" : "\(n) cards" }
        return "You give \(cards(kept.yours.cardCount)), they give \(cards(kept.theirs.cardCount))."
    }

    @ViewBuilder private func content(_ session: TradeSession) -> some View {
        List {
            if let pickedUpNote { startOverSection(session, note: pickedUpNote) }
            balanceSection(session)
            if let offer, seedYours.isEmpty, seeded {
                // Opened from their trade link: their want list completes the picture.
                Section {
                    NavigationLink(value: TradeMatchRoute(want: nil, trade: offer)) {
                        Label("Match with their wishlist", systemImage: "arrow.left.arrow.right")
                    }
                }
            }
            if !session.theirs.lines.isEmpty { offersSection(session) }
            side(session, mine: true)
            side(session, mine: false)
            executeSection(session)
            if pickedUpNote == nil, !(session.yours.isEmpty && session.theirs.isEmpty) {
                startOverSection(session, note: nil)
            }
        }
        .listStyle(.insetGrouped)
        // Two ways off the decimal pad, because it offers none of its own: an explicit Done, and
        // a scroll — someone reaching for the balance is already dragging.
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { cashFocused = false }
            }
        }
        .sheet(item: $picking) { side in
            NavigationStack {
                switch side {
                case .yours:
                    TradeOwnedPicker(model: model, store: store,
                                     onTable: session.yours.copiesByEntryId) {
                        session.offer($0)
                    }
                case .theirs:
                    TradeCatalogPicker(store: store, wants: wants, collection: model,
                                       pack: pack, staging: staging,
                                       onTable: session.theirs.copiesByCardId) { card in
                        session.request(cardId: card.id, rarity: card.rarity)
                    }
                }
            }
        }
    }

    /// At the top while the screen explains where this trade came from, else at the bottom.
    private func startOverSection(_ session: TradeSession, note: String?) -> some View {
        Section {
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            Button("Start over", role: .destructive) { confirmingStartOver = true }
                // On the button, not the List, for the reason the execute dialog is.
                .confirmationDialog("Start over?", isPresented: $confirmingStartOver, titleVisibility: .visible) {
                    Button("Clear both sides", role: .destructive) {
                        session.startOver()
                        pickedUpNote = nil
                    }
                } message: {
                    Text("Both sides of the trade are cleared. Cards in your tin aren't touched.")
                }
        } footer: {
            if note == nil { Text("The trade is kept on this phone until you finish it or start over.") }
        }
    }

    // MARK: Balance

    @ViewBuilder private func balanceSection(_ session: TradeSession) -> some View {
        let balance = session.balance
        Section {
            VStack(spacing: 8) {
                Text(favoredHeadline(balance))
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                // The denominator, said out loud. A bare percentage across a table starts
                // arguments about what it was a percentage OF.
                if balance.favored != .even {
                    // The same gap in money: "add $14 and it's even" is how it gets settled.
                    Text("\(currency(balance.gap)) in \(balance.favored == .you ? "your" : "their") favor")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text("Measured against the larger side, \(currency(max(balance.yourGive, balance.theirGive))).")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack {
                    column("You give", currency(balance.yourGive))
                    Spacer()
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                    Spacer()
                    column("They give", currency(balance.theirGive))
                }
                .padding(.top, 2)
                // Unpriced cards are surfaced, never silently counted as $0 — a balance that
                // hides what it doesn't know is worse than one that admits it.
                let u = session.unpriced
                if u.unpriced > 0 {
                    Text("\(u.unpriced) of \(Int(u.total)) cards have no price — not counted above.")
                        .font(.caption).foregroundStyle(Color.statusCaution)
                        .multilineTextAlignment(.center)
                }
                if let asOf = model.priceAsOf { AsOfLabel(date: asOf) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }

    private func column(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }

    private func favoredHeadline(_ b: TradeBalance) -> String {
        switch b.favored {
        case .even: return b.yourGive == 0 ? "Nothing on the table yet" : "Even trade"
        case .you: return "You're favored by \(percent(b.percent))"
        case .them: return "They're favored by \(percent(b.percent))"
        }
    }

    // MARK: Offers

    /// "What would 95% look like?" — the question you cannot do in your head with fourteen cards
    /// on the table, and the reason someone opens a shared list in the app rather than reading it.
    @ViewBuilder private func offersSection(_ session: TradeSession) -> some View {
        // In the balance's currency and by the balance's rule, like every figure on this screen: a
        // card the balance wouldn't count can't be part of an offer either.
        let tables = TradePrices(prices: model.prices, variantsByCard: model.variantsByCard,
                                 conditionsByCard: model.conditionsByCard, matrixByCard: model.matrixByCard,
                                 gradedByPrintingByCard: model.gradedByPrintingByCard, ctx: session.pricing.ctx)
        let candidates = model.tradeEntries.map {
            TradeOfferBuilder.Candidate(entryId: $0.id,
                                        value: tables.exactMoney($0)?.only(tables.ctx.display) ?? 0)
        }
        // A suggestion naming exactly what's already up is not an offer, it's a no-op row that
        // reads as a choice. Drop it — the section is about changing the pile, not restating it.
        let onTable = Set(session.yours.lines.map(\.entry.id))
        let suggestions = session.suggestions(from: candidates)
            .filter { Set($0.entryIds) != onTable }
        if !suggestions.isEmpty {
            Section {
                ForEach(suggestions) { s in
                    Button {
                        session.apply(s, from: model.tradeEntries)
                    } label: {
                        HStack {
                            RowWithTrailing {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Offer \(s.percent)%").font(.body.weight(.medium))
                                    Text(offerCaption(s))
                                        .font(.caption)
                                        .foregroundStyle(reached(s) == s.percent ? Color.secondary
                                                                                 : Color.statusCaution)
                                }
                            } trailing: {
                                Text(currency(s.total)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(s.entryIds.isEmpty)
                }
            } header: {
                // "Build your side" is an instruction for an empty column, and it used to sit
                // there unchanged over a side you had just spent a minute building by hand —
                // still offering rows that would silently throw that work away. Once there is
                // something to lose, the section says what it would actually do instead.
                Text(session.yours.lines.isEmpty ? "Build your side" : "Replace your side")
            } footer: {
                Text(offersFooter(session))
            }
        }
    }

    /// Names the cost of tapping, which is the thing the old copy buried. "Tapping one replaces
    /// your side" is true and unreadable when your side holds four cards you chose yourself; the
    /// count is what makes it land before the tap rather than after it.
    private func offersFooter(_ session: TradeSession) -> String {
        let n = session.yours.lines.count
        guard n > 0 else {
            return "Picks from your For Trade list to reach that share of what you're taking."
        }
        return "Picks from your For Trade list to reach that share of what you're taking. Tapping one clears the \(n) \(n == 1 ? "card" : "cards") you've put up and uses these instead."
    }

    private func reached(_ s: TradeOfferBuilder.Suggestion) -> Int {
        Int((s.achieved * 100).rounded())
    }

    /// Says what the pile actually comes to whenever that isn't the share on the label — a list
    /// worth less than their side can't reach 100%, and a row that never admits it is a claim.
    ///
    /// Both directions, because they are different sentences. Falling short is the list's limit;
    /// landing over is the pile costing you more than the label says, and calling that "all your
    /// list reaches is 95%" reads as an apology for a row that is in fact asking for more.
    private func offerCaption(_ s: TradeOfferBuilder.Suggestion) -> String {
        let n = s.entryIds.count
        let cards = "\(n) \(n == 1 ? "card" : "cards")"
        if reached(s) == s.percent { return "\(cards) from your trade list" }
        return reached(s) < s.percent
            ? "\(cards) — all your list reaches is \(reached(s))%"
            : "\(cards) — the nearest pile comes to \(reached(s))%"
    }

    // MARK: Columns

    @ViewBuilder private func side(_ session: TradeSession, mine: Bool) -> some View {
        let lines = mine ? session.yours.lines : session.theirs.lines
        Section {
            ForEach(lines) { line in
                lineRow(session, line: line, mine: mine)
            }
            .onDelete { offsets in
                let ids = offsets.map { lines[$0].id }
                for id in ids {
                    if mine { session.yours.remove(id: id) } else { session.theirs.remove(id: id) }
                }
                session.reprice()
            }
            Button {
                picking = mine ? .yours : .theirs
            } label: {
                Label(mine ? "Add one of your cards" : "Add one of their cards",
                      systemImage: "plus.circle")
            }
            cashField(session, mine: mine)
        } header: {
            HStack {
                Text(mine ? "You give" : "They give")
                Spacer()
                Text(currency(mine ? session.balance.yourGive : session.balance.theirGive))
                    .monospacedDigit()
            }
        } footer: {
            if !mine {
                Text("Their cards come from the catalog — set each one's condition and printing to price it honestly. A reverse holo priced as the base card is the argument this screen exists to prevent.")
            }
        }
    }

    @ViewBuilder private func lineRow(_ session: TradeSession, line: TradeLine, mine: Bool) -> some View {
        let card = try? store.card(id: line.entry.cardId)
        // Their condition picker gets a row of its own. Five segments beside a price and a stepper
        // is wider than an iPhone, and the ×N label used to be drawn OUTSIDE the stepper's bounds
        // by a fixed offset, so "DMG" and "×1" landed on top of each other as `DMG⊗1`.
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                RowWithTrailing(minGap: 8) {
                    lineWords(line, card: card, mine: mine)
                } trailing: {
                    lineAmount(session, line: line, mine: mine)
                }
            }
            if !mine {
                // A slab from their shared list: its grade is its condition.
                if line.entry.gradeValue == nil {
                    Picker("Condition", selection: conditionBinding(session, line: line)) {
                        ForEach(CardCondition.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                // A MENU, not segments. Four printings including "Reverse Holo" cannot share a
                // row on an iPhone, and crowding this row is what put `DMG` on top of `×1`.
                Picker("Printing", selection: variantBinding(session, line: line)) {
                    ForEach(CardVariant.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .font(.caption)
            }
        }
    }

    private func lineWords(_ line: TradeLine, card: CardRecord?, mine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(card?.name ?? line.entry.cardId).font(.body)
                // What makes a shared list worth opening in the app: which of these you're
                // actually hunting, answered without reading fourteen names.
                if !mine, wants?.isWanted(line.entry.cardId) == true {
                    Image(systemName: "heart.fill")
                        .font(.caption2).foregroundStyle(.pink) // contrast-ok: glyph, not text
                        .accessibilityLabel("On your wishlist")
                }
            }
            if let card { Text(store.setAndNumber(card)).font(.caption).foregroundStyle(.secondary) }
            if mine || line.entry.gradeValue != nil {
                Text(subtitle(line)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lineAmount(_ session: TradeSession, line: TradeLine, mine: Bool) -> some View {
        TrailingColumn(spacing: 3) {
            if let v = session.pricing.lineValue(line) {
                Text(currency(v)).monospacedDigit()
            } else {
                Text("No price").font(.caption).foregroundStyle(Color.statusCaution)
            }
            HStack(spacing: 4) {
                Text("×\(line.copies)").font(.caption).monospacedDigit()
                Stepper("Copies", value: copiesBinding(session, line: line, mine: mine),
                        in: 1...(mine ? line.entry.qty : 99))
                    .labelsHidden()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func subtitle(_ line: TradeLine) -> String {
        var parts: [String] = []
        if let v = line.entry.variantValue { parts.append(v.label) }
        // The slab's own words, not "NM": a graded row can still carry the condition it was sent in.
        if let g = ShareItems.gradeText(line.entry) { parts.append(g) }
        else if let c = line.entry.condition { parts.append(c) }
        if line.entry.qty > line.copies { parts.append("of \(line.entry.qty) owned") }
        return parts.joined(separator: " · ")
    }

    private func conditionBinding(_ session: TradeSession, line: TradeLine) -> Binding<CardCondition> {
        Binding(get: { line.entry.conditionValue ?? .nm },
                set: { session.setCondition($0, forTheirLine: line.id) })
    }

    /// Defaults to `.regular` rather than to `defaultFor(rarity:)` — the session already made
    /// that guess when the card was added, so reading it back is what the row is showing.
    private func variantBinding(_ session: TradeSession, line: TradeLine) -> Binding<CardVariant> {
        Binding(get: { line.entry.variantValue ?? .regular },
                set: { session.setVariant($0, forTheirLine: line.id) })
    }

    private func copiesBinding(_ session: TradeSession, line: TradeLine, mine: Bool) -> Binding<Int> {
        Binding(get: { line.copies },
                set: { mine ? session.setCopies($0, forYourLine: line.id)
                            : session.setCopies($0, forTheirLine: line.id) })
    }

    @ViewBuilder private func cashField(_ session: TradeSession, mine: Bool) -> some View {
        // An explicit binding, not `$session` — the session arrives as a plain parameter (it is
        // held in `@State` as an Optional, unwrapped once at the top of `body`), so there is no
        // projected value to reach through.
        let cash = Binding(get: { mine ? session.yours.cashUsd : session.theirs.cashUsd },
                           set: { if mine { session.yours.cashUsd = $0 } else { session.theirs.cashUsd = $0 } })
        HStack {
            Label("Cash (\(session.pricing.ctx.display.code))",
                  systemImage: session.pricing.ctx.display == .eur ? "eurosign.circle" : "dollarsign.circle")
            Spacer()
            TextField("0", value: cash,
                      format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad)
                .focused($cashFocused)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
                .monospacedDigit()
        }
    }

    // MARK: Execute

    @ViewBuilder private func executeSection(_ session: TradeSession) -> some View {
        Section {
            Button {
                confirmingExecute = true
            } label: {
                if executing {
                    HStack { ProgressView(); Text("Executing…") }
                } else {
                    Text("Execute trade").frame(maxWidth: .infinity)
                }
            }
            .disabled(!session.isExecutable || executing || staging == nil)
            // Anchored on the button, not the List: the List already carries the picker sheet,
            // and stacked presentations on one view are what SwiftUI drops (see `PickingSide`).
            .confirmationDialog("Execute this trade?", isPresented: $confirmingExecute,
                                titleVisibility: .visible) {
                Button("Execute trade", role: .destructive) { Task { await execute(session) } }
            } message: {
                Text(executeSummary(session))
            }
        } footer: {
            Text(staging == nil
                 ? "Incoming cards need the scan tray, which isn't available here."
                 : "Cards you give are marked gone — they keep their cost basis and stop counting toward what you own. Cards you take land in the scan tray for review. Cash is not recorded anywhere.")
        }
    }

    private func executeSummary(_ session: TradeSession) -> String {
        let out = session.yours.cardCount, inn = session.theirs.cardCount
        return "\(out) \(out == 1 ? "card leaves" : "cards leave") your tin, \(inn) \(inn == 1 ? "card lands" : "cards land") in the scan tray for review. You can undo it on the next screen."
    }

    private func execute(_ session: TradeSession) async {
        guard let staging else { return }
        executing = true
        defer { executing = false }
        // A snapshot BEFORE the writes, not after: the auto-backup fires on change and would
        // capture the post-trade state, which is the one state a restore can't help you leave.
        await backup?.backUpNow()

        let plan = session.plan()
        // The outgoing write first. Staging only fills once the tin has actually changed —
        // reversed, a failed write would hand you their cards while yours stayed put.
        guard await model.applyTradePlan(plan) else { return }
        for draft in plan.incomingDrafts { staging.append(draft) }
        session.finish()
        executed = plan
    }

    /// What was written, plus the way back.
    ///
    /// This screen does NOT dismiss on execute. Routing straight to the scan tray put the undo a
    /// tab away from the person who just realised they tapped the wrong card, and a timed toast
    /// would be counting down while they read the tray. The way out is a button.
    @ViewBuilder private func recorded(_ plan: TradePlan) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.largeTitle).imageScale(.large).foregroundStyle(Color.statusPositive)
            Text("Trade recorded").font(.title3.weight(.semibold))
            Text(recordedSummary(plan))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button {
                    dismiss()
                    onExecuted?()
                } label: {
                    Text("Review the scan tray").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    Task { await undo(plan) }
                } label: {
                    if executing {
                        HStack { ProgressView(); Text("Undoing…") }.frame(maxWidth: .infinity)
                    } else {
                        Text("Undo this trade").frame(maxWidth: .infinity)
                    }
                }
                .disabled(executing)
            }
            .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: 420)
    }

    private func recordedSummary(_ plan: TradePlan) -> String {
        // Copies, not rows: a stack traded in part contributes two rows and only one of them left.
        let out = plan.updatedEntries.filter { $0.soldAt != nil }.reduce(0) { $0 + $1.qty }
        let inn = plan.incomingDrafts.reduce(0) { $0 + $1.qty }
        let left = out == 1 ? "1 card left your tin" : "\(out) cards left your tin"
        let landed = inn == 1 ? "1 landed in the scan tray"
                              : "\(inn) landed in the scan tray"
        return "\(left), \(landed) for review."
    }

    /// Reverse both halves. The tin first — if that write fails the cards stay in the tray, which
    /// is recoverable; clearing the tray first and then failing would lose them outright.
    private func undo(_ plan: TradePlan) async {
        executing = true
        defer { executing = false }
        guard await model.revertTradePlan(plan) else { return }
        for draft in plan.incomingDrafts { staging?.remove(id: draft.id) }
        // Not a finished trade after all.
        session?.keep()
        executed = nil
    }

    /// A figure on this screen, in the balance's currency; "≈" when anything on the table was
    /// converted at the exchange rate.
    private func currency(_ v: Double) -> String {
        guard let session else { return MoneyFormat.plain(v, .usd, fraction: MoneyFormat.compactFraction(v)) }
        let ctx = session.pricing.ctx
        let mark = session.pricing.isConverted([session.yours, session.theirs]) ? "≈ " : ""
        return mark + MoneyFormat.plain(v, ctx.display, fraction: MoneyFormat.compactFraction(v))
    }

    private func percent(_ p: Double) -> String {
        (p).formatted(.percent.precision(.fractionLength(0...1)))
    }
}
