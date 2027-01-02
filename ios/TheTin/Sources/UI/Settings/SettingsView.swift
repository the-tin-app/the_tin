import SwiftUI
import UniformTypeIdentifiers

/// Settings sheet. What keeps the owner's own tin safe comes first (iCloud Backup, sync, export);
/// then how the app looks and behaves, the scanner pack and the card data with its two servers;
/// then Support, printing and Storage.
struct SettingsView: View {
    @Bindable var app: AppModel
    let pack: ScannerPackModel
    @State private var model = SettingsModel()
    @State private var confirmingClear = false
    @State private var editingPriceTiers = false
    // Presentation state for the Sync and "Share your tin" sections, presented from the List.
    @State private var syncUI = SyncSettingsUI()
    @State private var collectionShareUI = CollectionShareUI()
    /// Mirrors `AppConfig.priceTiers` so the row updates the moment the sheet saves.
    @State private var priceTiers = AppConfig.priceTiers
    #if DEBUG
    @State private var confirmingCatalogWipe = false
    @State private var confirmingPackRewind = false
    #endif
    @State private var confirmingPackDelete = false
    /// Settings → Testing. `.appStore` until StoreKit says otherwise, so the section fails closed.
    @State private var channel: TestingTools.Channel = .appStore
    @AppStorage(TestingTools.unlockedKey) private var testingUnlocked = false
    @State private var versionTaps = 0
    @State private var confirmingFirstRunReset = false
    @State private var confirmingPackCellular = false
    @State private var restoreCandidate: BackupSnapshot?
    @State private var confirmingRestore = false
    @State private var restoreError: String?
    @State private var exportDoc: CSVDocument?
    @State private var importing = false
    @State private var importSummary: ImportSummary?
    @State private var importError: String?
    @State private var importInFlight = false
    @State private var showingReport = false
    @AppStorage(SheetPDF.contactLineKey) private var contactLine = ""
    @AppStorage(LabelSheet.offsetXKey) private var labelOffsetX = 0.0
    @AppStorage(LabelSheet.offsetYKey) private var labelOffsetY = 0.0
    @FocusState private var labelOffsetFocused: Bool
    @State private var printingAlignment = false
    @Environment(\.dismiss) private var dismiss

    private var funding: FundingDisplay { app.funding }

    /// Split out of `body`: with the scanner-pack section added, one ten-section `List` literal
    /// tipped the type-checker into "unable to type-check this expression in reasonable time".
    @ViewBuilder private var sections: some View {
        safekeepingSections
        appSection
        discoverSection
        scannerPackSection
        cardDataSections
        supportSection
        printoutSection
        labelsSection
        storageSection
        testingSection
        #if DEBUG
        debugSection
        #endif
    }

    /// The catalog: how much of it to download, where it comes from, and how that has gone.
    @ViewBuilder private var cardDataSections: some View {
        tierSection
        connectionSection
        activitySection
    }

    var body: some View {
        NavigationStack {
            List {
                sections
            }
            .navigationTitle("Settings")
            .labelCalibrationFlow(isActive: $printingAlignment)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                // A number-pad field has no return key, so inside a List there is otherwise NO
                // way to dismiss the keyboard — no tap-outside, no return.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { labelOffsetFocused = false }
                }
            }
            .task {
                channel = await TestingTools.channel()
                // Unstructured so a slow offerings fetch never holds up the rest of this block.
                Task { await app.tipJar.load() }
                await model.refresh()
                // Without this, Settings reports whatever the pack looked like at cold launch:
                // `pack.refresh()` ran once in RootView's `.task` and nowhere else, so a pack
                // published while the app was running never showed up here however many times
                // you opened this screen. That is "I looked and saw nothing".
                await pack.small?.refresh()
                await pack.refresh()
                await model.probeConnections(app: app)
                await app.backup?.refreshStatus()
            }
            .onChange(of: testingUnlocked) { Task { await pack.small?.refresh() } }
            .confirmationDialog("Clear all cached card images?",
                                isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { Task { await model.clear() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Images will re-download as you view cards.")
            }
            .confirmationDialog("Delete the scanner pack?", isPresented: $confirmingPackDelete,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) { pack.deletePack() }
                Button("Cancel", role: .cancel) {}
            } message: {
                // Naming what is NOT lost matters more than naming what is: people assume
                // deleting anything in a collection app deletes their collection.
                Text("Camera scanning stops working until you download it again. Your tin isn't affected.")
            }
            .confirmationDialog("Download over cellular?", isPresented: $confirmingPackCellular,
                                titleVisibility: .visible) {
                Button("Download now") { pack.startDownload(allowingExpensive: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You're not on Wi-Fi. This may count against your data plan — you can pause and resume anytime.")
            }
            #if DEBUG
            .confirmationDialog("Delete the installed catalog and re-download it?",
                                isPresented: $confirmingCatalogWipe, titleVisibility: .visible) {
                Button("Delete & re-download", role: .destructive) {
                    Task { await app.debugDeleteCatalogAndRedownload() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your tin, wishlist and scanner pack aren't affected.")
            }
            .confirmationDialog("Pretend the installed scanner pack is one version older?",
                                isPresented: $confirmingPackRewind, titleVisibility: .visible) {
                Button("Rewind recorded version") { pack.debugRewindInstalledVersion() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The pack file isn't touched, so nothing re-downloads until you tap Update — which then pulls the full pack. Relaunch to see it.")
            }
            #endif
            .confirmationDialog(manualRestoreTitle, isPresented: $confirmingRestore,
                                titleVisibility: .visible) {
                Button("Replace collection", role: .destructive) {
                    guard let backup = app.backup, let snapshot = restoreCandidate else { return }
                    Task {
                        do { try await backup.performRestore(snapshot: snapshot) }
                        catch { restoreError = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This replaces everything currently in The Tin with the backup.")
            }
            .alert("Restore failed", isPresented: restoreErrorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(restoreError ?? "")
            }
            .fileExporter(isPresented: Binding(get: { exportDoc != nil },
                                               set: { if !$0 { exportDoc = nil } }),
                          document: exportDoc, contentType: .commaSeparatedText,
                          defaultFilename: CollectionCSV.filename("the-tin-collection")) { _ in
                exportDoc = nil
            }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
                Task { await runImport(result) }
            }
            // A CSV opened in The Tin from Files / AirDrop lands here rather than in the picker:
            // RootView presents Settings on the route token, and this runs the same import the
            // button does, so the result sheet and skipped-rows export behave identically.
            // BOTH import routes share one `.task`, and that is a type-checker constraint, not a
            // style choice: adding a second `.task` here failed the build outright with "unable to
            // type-check this expression in reasonable time" — the same budget this file's
            // `sections` property was already split out of `body` to stay inside. One more
            // modifier on this chain is genuinely not affordable.
            //
            // `pendingImportURL` first: it carries a file somebody already chose, so it outranks a
            // bare request to go choose one.
            .task(id: app.importRouteToken) {
                if let url = app.pendingImportURL {
                    app.pendingImportURL = nil
                    await runImport(.success(url))
                    return
                }
                // The empty tin's "Import a list" — no file picked yet, so put the picker up, then
                // clear the request. Clearing it on the MODEL is the whole fix: a `@State` counter
                // here resets every time this sheet is rebuilt, so it re-fired on every visit to
                // Settings. See `AppModel.wantsImportPicker`.
                if app.wantsImportPicker {
                    app.wantsImportPicker = false
                    importing = true
                }
            }
            .sheet(item: $importSummary) { ImportResultSheet(summary: $0) }
            .syncSettingsPresentations(sync: app.sync, ui: syncUI)
            .collectionSharePresentations(shares: app.liveShares, ui: collectionShareUI)
            // ⚠️ Attached HERE, on the List, not on the Section that owns the row. A `Section` is
            // re-identified whenever its siblings change — and this screen has sections that appear
            // and disappear (scanner pack, debug) — which detaches an attached sheet and dismisses
            // it. Observed on device: the editor opened and closed itself after ~2 seconds.
            .sheet(isPresented: $editingPriceTiers) {
                ForYouSeedView(initial: priceTiers) {
                    priceTiers = AppConfig.priceTiers
                    editingPriceTiers = false
                }
            }
            .alert("Import failed", isPresented: Binding(get: { importError != nil },
                                                         set: { if !$0 { importError = nil } })) {
                Button("OK") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .modifier(OptionalCollectionReportFlow(isActive: $showingReport,
                                                    collection: app.collection, store: app.store))
        }
    }

    // MARK: App

    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
    @AppStorage(CollectingMode.storageKey) private var collectingMode = false
    @AppStorage(TinLayout.storageKey) private var tinLayout = TinLayout.cards

    /// The one place price lives.
    ///
    /// ⚠️ This section is what made deleting the per-card "Too expensive" thumbs-down safe. That
    /// gesture accumulated an *invisible* price cut nobody could review or undo; these two numbers
    /// say the same thing where the user can see them and change them. Shipping the deletion without
    /// this row would have left no way to state a price preference at all.
    private var discoverSection: some View {
        Section {
            Button { editingPriceTiers = true } label: {
                HStack {
                    Label("What you'd spend", systemImage: "slider.horizontal.3")
                        .foregroundStyle(.primary)
                    Spacer()
                    if let tiers = priceTiers {
                        Text("$\(Int(tiers.routineCeiling)) · $\(Int(tiers.occasionalCeiling))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Not set").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
        } header: {
            Text("Discover")
        } footer: {
            Text("Sorts For You into what you'd grab without thinking, what's worth a think, and what you'd plan for. Once you've recorded a few purchases, what you actually paid takes over.")
        }
    }

    private var appSection: some View {
        Section("App") {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.label) }
            }
            Picker("Tin layout", selection: $tinLayout) {
                ForEach(TinLayout.allCases) { Text($0.label).tag($0) }
            }
            CurrencySettingRow(currencies: Currencies.shared)
            // #198. In this section rather than its own: `sections` is already at the
            // type-checker's limit. The subtitle carries what a footer would have.
            Toggle(isOn: $collectingMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Collecting mode")
                    Text("Hide card values and price changes. Trades, your wishlist and printed reports keep their numbers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            // The widget lives in another process and only learns the mode from its snapshot.
            .onChange(of: collectingMode) { app.collection?.publishWidgetSnapshot() }
            // Opt-in push price alerts (ALERTS.md). Off until switched on; switching on is what asks
            // for notification permission. The copy promises nothing about timing: iOS may delay or
            // skip the wake-up, and the catalog itself updates once a day. Hidden until the setup is
            // done (`PushAlertsFeature`).
            if PushAlertsFeature.available {
                Toggle(isOn: Binding(get: { app.pushAlerts.isEnabled },
                                     set: { on in Task { await app.pushAlerts.setEnabled(on) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Price alerts")
                        Text(app.pushAlerts.authorization == .denied
                             ? "Notifications are turned off for The Tin in iOS Settings."
                             : "Get a notification when a wishlist card reaches the price you set. Prices update daily, and iOS can delay or skip a check, so an alert may arrive late.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let problem = app.pushAlerts.lastError {
                            Text(problem).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .task { await app.pushAlerts.refreshAuthorization() }
            }
            // The app had no route to help of any kind — no FAQ, no contact, nothing explaining
            // dividers, catalog tiers or the scanner pack, in a product whose own vocabulary has
            // to be learned. The page already exists; nothing in the app pointed at it.
            Link(destination: AppConfig.helpURL) {
                HStack {
                    Text("Help & FAQ")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            // Credit for the bundled card-names.json (MIT): the German, Italian, French, Spanish and
            // Portuguese names the scanner reads come from TCGdex's open card database.
            Link(destination: URL(string: "https://github.com/tcgdex/cards-database")!) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Card names in other languages")
                    Text("From TCGdex, under the MIT licence").font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Version", value: Self.appVersion)
                // TestFlight only: five taps reveal Settings → Testing (see `TestingTools`).
                // Inert on the App Store, where `channel` is never `.testFlight`.
                .contentShape(Rectangle())
                .onTapGesture {
                    guard channel == .testFlight, !testingUnlocked else { return }
                    versionTaps += 1
                    if versionTaps >= TestingTools.unlockTaps { testingUnlocked = true }
                }
        }
    }

    private static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }

    // MARK: Connection

    private var connectionSection: some View {
        Section {
            LabeledContent("Card catalog", value: model.catalogText)
            StatusRow(title: CardDataServer.main.rawValue, systemImage: "server.rack",
                      ok: model.connection.map { $0.selfHostAlive && $0.selfHostAuthOK },
                      detail: selfHostDetail)
            StatusRow(title: CardDataServer.spare.rawValue, systemImage: "externaldrive",
                      ok: model.connection.map { $0.backupReachable }, detail: backupDetail)
            LabeledContent("In use", value: activeSourceText)
        } header: {
            HStack {
                Text("Card data")
                Spacer()
                if model.probing {
                    ProgressView()
                } else {
                    Button("Refresh") { Task { await model.probeConnections(app: app) } }
                        .font(.caption).textCase(nil)
                }
            }
        } footer: {
            if onBackupSource {
                Text("The spare price server has the same card data as the main one, including your chosen size.")
            }
        }
    }

    /// True when catalog data is coming from the R2 backup instead of the self-hosted
    /// server — either the last update actually fell back, or the probe shows auth failing.
    private var onBackupSource: Bool {
        if app.activeSource == .backup { return true }
        if let c = model.connection { return c.selfHostConfigured && !c.selfHostAuthOK }
        return false
    }

    private var selfHostDetail: String {
        guard let c = model.connection else { return "…" }
        guard c.selfHostAlive else { return "Unreachable" }
        var parts: [String] = []
        if let ms = c.selfHostLatencyMs { parts.append("\(ms) ms") }
        parts.append(c.selfHostAuthOK ? Self.versionText(c.selfHostVersion) : "sign-in failed, using the spare")
        return parts.joined(separator: " · ")
    }

    private var backupDetail: String {
        guard let c = model.connection else { return "…" }
        return c.backupReachable ? Self.versionText(c.backupVersion) : "Unreachable"
    }

    private var activeSourceText: String {
        switch app.activeSource {
        case .selfHosted: return CardDataServer.main.rawValue
        case .backup: return CardDataServer.spare.rawValue
        case nil: return "—"
        }
    }

    private static func versionText(_ v: Int?) -> String { v.map { "v\($0)" } ?? "Reachable" }

    // MARK: Data tier

    private var tierSection: some View {
        Section {
            ForEach(CatalogTier.allCases) { tier in
                Button { Task { await app.setTier(tier) } } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tier.title)
                            Text(tier.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 2) {
                            if tier.rawValue == app.currentTier {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                            if let sz = model.connection?.tierSizes[tier.rawValue] {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(sz), countStyle: .file))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                // The checkmark is the only thing distinguishing the installed tier from the other
                // two, and it says nothing to VoiceOver on its own — see `BrowseFilterSheet`.
                .accessibilityAddTraits(tier.rawValue == app.currentTier ? .isSelected : [])
                .disabled(app.tierChange == .downloading)
            }
        } header: {
            Text("Catalog download")
        } footer: {
            tierFooter
        }
    }

    @ViewBuilder private var tierFooter: some View {
        switch app.tierChange {
        case .downloading:
            HStack(spacing: 6) { ProgressView(); Text("Switching catalog…") }
        case .done:
            Text("Downloaded. Restart The Tin to finish switching.")
        case .failed(let msg):
            Text(msg).foregroundStyle(Color.statusNegative)
        case .idle:
            if onBackupSource {
                Text("The spare price server has your chosen size too.\(installedTierNote)")
            } else {
                Text("Just a download-size choice — every option is free. Change it anytime.")
            }
        }
    }

    /// " Currently installed: Casual." when the on-device data doesn't match the picked tier.
    private var installedTierNote: String {
        guard let installed = app.catalogState?.tier, installed != app.currentTier else { return "" }
        return " Currently installed: \(CatalogTier(rawValue: installed)?.title ?? installed)."
    }

    // MARK: Scanner pack

    /// The scanner pack's own section: start it here instead of only from the Scan tab, watch a
    /// transfer that was started anywhere, and — the part that had no home at all — give the disk
    /// space back once you've finished cataloguing.
    private var scannerPackSection: some View {
        Section {
            switch pack.phase {
            case .checking:
                HStack(spacing: 6) { ProgressView(); Text("Checking…") }
            case .notInstalled:
                LabeledContent("Camera scanning", value: "Not set up")
                Button("Download scanner pack") {
                    if app.network.isExpensive { confirmingPackCellular = true } else { pack.startDownload() }
                }
            case .downloading(let p):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: p.fraction)
                    Text(p.byteSummary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button("Pause") { pack.pause() }
            case .paused(let p, let reason):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: p.fraction)
                    Text("Paused — \(p.byteSummary)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button(reason == .cellular ? "Resume anyway" : "Resume") {
                    pack.startDownload(allowingExpensive: reason == .cellular)
                }
                Button("Discard partial download", role: .destructive) { pack.discardPartialDownload() }
            case .ready:
                LabeledContent("Scanner pack", value: installedPackText)
                if pack.updateAvailable {
                    Button("Update scanner pack") {
                        if app.network.isExpensive { confirmingPackCellular = true } else { pack.startDownload() }
                    }
                }
                Button("Delete scanner pack", role: .destructive) { confirmingPackDelete = true }
            case .unavailable(let msg):
                LabeledContent("Camera scanning", value: "Unavailable")
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Connection", value: app.network.connectionDescription)
        } header: {
            Text("Camera scanning")
        } footer: {
            scannerPackFooter
        }
    }

    @ViewBuilder private var scannerPackFooter: some View {
        switch pack.phase {
        case .ready where pack.updateAvailable:
            Text("A newer scanner pack is available. The one you have keeps working until you update.")
        case .ready:
            Text("Used to identify cards from the camera. Deleting it frees the space and leaves your tin untouched.")
        case .paused(_, .cellular):
            Text("Paused automatically because you're not on Wi-Fi. Your progress is saved either way.")
        default:
            Text("Lets The Tin identify a card from your camera, offline. One-time download; you can pause and resume it.")
        }
    }

    private var installedPackText: String {
        let version = pack.installedVersion.map { "v\($0)" }
        let size = pack.installedBytes.map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        }
        return [version, size].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Catalog activity

    /// Breadcrumb trail of recent catalog operations (source, outcome, failures) — the on-device
    /// answer to "why does my data look wrong", collapsed behind a DisclosureGroup.
    private var activitySection: some View {
        Section {
            DisclosureGroup("Catalog activity") {
                let lines = CatalogActivity.read()
                if lines.isEmpty {
                    Text("No catalog updates recorded yet.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(lines.prefix(20), id: \.self) { line in
                        Text(line)
                            .font(.caption.monospaced())
                            .foregroundStyle(line.contains("failed") || line.contains("FAILED")
                                             ? AnyShapeStyle(Color.statusNegative)
                                             : AnyShapeStyle(.secondary))
                    }
                }
            }
        }
    }

    // MARK: CSV export / import

    /// Snapshot the main-actor model state, then build the CSV off the main actor —
    /// mirrors `runImport`, so a 20k-entry export can't freeze the UI either.
    private func makeExportDocument() async -> CSVDocument? {
        guard let collection = app.collection, let store = app.store else { return nil }
        // `allEntries`: an export is the whole file. Using the owned-only list would drop every
        // sold copy — the one place a silent omission looks exactly like a successful backup.
        let entries = collection.allEntries
        let groups = collection.groups
        let prices = collection.prices
        let variantsByCard = collection.variantsByCard
        let conditionsByCard = collection.conditionsByCard
        let matrixByCard = collection.matrixByCard
        let gradedByPrintingByCard = collection.gradedByPrintingByCard
        // `allSealed` for the same reason as `allEntries`: an export is the whole file.
        let sealed = collection.allSealed
        let sealedProducts = collection.sealedProducts
        let usdPerEur = Currencies.shared.rate?.usdPerEur
        return await Task.detached {
            let ids = Array(Set(entries.map(\.cardId)))
            let cards = Dictionary(uniqueKeysWithValues: ((try? store.cards(ids: ids)) ?? []).map { ($0.id, $0) })
            let sets = Dictionary(uniqueKeysWithValues: ((try? store.sets()) ?? []).map { ($0.id, $0) })
            return CSVDocument(data: CollectionCSV.export(
                entries: entries, groups: groups, cards: cards, sets: sets,
                prices: prices, variantsByCard: variantsByCard,
                conditionsByCard: conditionsByCard,
                matrixByCard: matrixByCard,
                gradedByPrintingByCard: gradedByPrintingByCard,
                sealed: sealed, sealedProducts: sealedProducts, usdPerEur: usdPerEur))
        }.value
    }

    /// Decide which divider each imported row lands in.
    ///
    /// Two different jobs wear the same button. Importing SOMEONE ELSE's CSV is an append: it
    /// knows nothing about your dividers, so everything lands in one dated pile you re-file from.
    /// Importing OUR OWN export is a restore — moving your tin to another device — and it has to
    /// come back looking like the tin you exported, which is the whole point of the `divider`
    /// column we've always written and never read (fixed 2026-07-27).
    ///
    /// Groups are matched by name, case-insensitively, and reused before being created, so a
    /// re-import doesn't spawn "Binder" beside "binder". An empty divider on one of our rows means
    /// it was deliberately ungrouped, and it stays that way — `groupId ""` is the tin at large.
    private func fileImportedEntries(_ result: CollectionCSVImport.Result,
                                     into collection: CollectionModel) async -> [CollectionEntry] {
        guard result.carriesDividers else {
            // Append-only: everything lands in a fresh divider ("Imported Jul 14"); the user
            // re-files from there. A re-import just makes a second divider.
            let name = "Imported \(Date().formatted(.dateTime.month(.abbreviated).day()))"
            let groupId = await collection.createGroup(name: name)
            return result.entries.map { var e = $0; e.groupId = groupId; return e }
        }
        var idByName: [String: String] = [:]
        for group in collection.groups { idByName[group.name.lowercased()] = group.id }
        var out: [CollectionEntry] = []
        for var entry in result.entries {
            let name = result.dividerByEntryId[entry.id] ?? ""
            let key = name.lowercased()
            if name.isEmpty {
                entry.groupId = ""
            } else if let existing = idByName[key] {
                entry.groupId = existing
            } else {
                let created = await collection.createGroup(name: name)
                // A failed create returns "", which is the tin at large — better than dropping
                // the card, and it stays visible rather than vanishing into a group that isn't there.
                idByName[key] = created
                entry.groupId = created
            }
            out.append(entry)
        }
        return out
    }

    private func runImport(_ picked: Result<URL, Error>) async {
        guard !importInFlight else { return }   // buttons are disabled while in flight; belt+suspenders
        guard let collection = app.collection, let store = app.store else { return }
        importInFlight = true
        defer { importInFlight = false }
        do {
            let url = try picked.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // File read + CSV parse + catalog matching (up to 20k rows) is real work — keep it
            // off the main actor so the UI doesn't freeze on a large import.
            let result = try await Task.detached {
                // UTF-8 only by design — Dex's UTF-16 exports are out of scope (spec).
                let text = try String(contentsOf: url, encoding: .utf8)
                return try CollectionCSVImport.importCSV(text, matcher: CardMatcher(store: store))
            }.value
            if !result.entries.isEmpty {
                let entries = await fileImportedEntries(result, into: collection)
                await collection.addEntries(entries)
            }
            // Sealed isn't filed behind a divider — it has its own section — so these land as
            // they are, with no "Imported <date>" pile to re-file from.
            for entry in result.sealed {
                await collection.saveSealed(entry)
            }
            var skippedURL: URL?
            if !result.skipped.isEmpty {
                let out = FileManager.default.temporaryDirectory
                    .appendingPathComponent("skipped-rows.csv")
                try CollectionCSVImport.skippedRowsCSV(result).write(to: out)
                skippedURL = out
            }
            importSummary = ImportSummary(text: "\(result.formatName): \(result.summary)",
                                          experimental: result.experimental,
                                          skippedURL: skippedURL)
        } catch {
            importError = error.localizedDescription
        }
    }

    // MARK: Existing sections

    private var supportSection: some View {
        Section("Support") {
            VStack(alignment: .leading, spacing: 8) {
                Text("The Tin is free and works offline. Chip in to help cover the price-data and hosting costs — nothing is locked either way.")
                    .font(.footnote).foregroundStyle(.secondary)
                // Meter gated on money raised, not on `isLive` — see that flag's doc comment.
                // It appears on its own the day the first sponsorship lands, no build needed.
                if funding.raisedCents > 0 {
                    FundedMeter(fundedPct: funding.fundedPct)
                    Text("\(FundingModel.dollars(funding.raisedCents)) of \(FundingModel.dollars(funding.monthlyGoalCents)) per month")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !FundingModel.isLive {
                    Text("Community funding is almost ready — coming soon!")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            // No external sponsorship link: tips go through the in-app tip jar below, and App
            // Review can read a payment link beside it as steering around in-app purchase.
            // Only when a tip store exists and its offering loaded — a row that opens onto "tips
            // aren't available" is worse than no row. Quiet by design: one line, Settings only.
            if app.tipJar.isAvailable {
                NavigationLink("Leave a tip") { TipJarView(model: app.tipJar) }
            }
            // Shown once the served list has names. Data-driven on purpose: the first listed
            // sponsor makes this appear with no app update, and until then nobody is sent to a
            // guaranteed-empty screen.
            //
            // ⚠️ This used to read `|| FundingModel.isLive`, which broke the very promise the
            // comment makes the moment that flag went true — `supporters.json` is empty and is
            // the resting state, so every user would have been offered a blank screen.
            if !app.supporters.isEmpty {
                NavigationLink("Supporters") { SupportersView(supporters: app.supporters) }
            }
        }
    }

    // MARK: Your tin, kept safe

    /// First in the list: the copy of your tin in your own iCloud, your other devices, and the files
    /// you can take with you. Below everything else, the only "Backup" in sight was a server's.
    @ViewBuilder private var safekeepingSections: some View {
        if let backup = app.backup { backupSection(backup) }
        if let sync = app.sync { SyncSettingsSection(sync: sync, ui: syncUI) }
        filesSection
        if TinViewLinkFeature.available, let collection = app.collection, let store = app.store {
            CollectionShareSection(shares: app.liveShares, collection: collection, store: store, ui: collectionShareUI)
        }
    }

    private func backupSection(_ backup: BackupService) -> some View {
        Section {
            LabeledContent("iCloud Backup", value: Self.backupStatusText(backup.status))
            // One backup file, last writer wins — so a second device holding older data
            // would quietly overwrite the newer one. It refuses now and says so here.
            if let conflict = backup.conflict {
                VStack(alignment: .leading, spacing: 6) {
                    Label("A newer backup from another device",
                          systemImage: "exclamationmark.icloud")
                        .font(.subheadline.weight(.semibold))
                    Text("\(conflict.cardCount) \(conflict.cardCount == 1 ? "card" : "cards"), backed up \(conflict.exportedAt.formatted(date: .abbreviated, time: .shortened)). This device hasn't taken it on, so it isn't backing up — that would overwrite it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Restore the newer backup") {
                    Task {
                        do { try await backup.acceptConflict() }
                        catch { restoreError = error.localizedDescription }
                    }
                }
                Button("Back up this device instead", role: .destructive) {
                    Task { await backup.overwriteConflict() }
                }
            }
            Button("Back Up Now") { Task { await backup.backUpNow() } }
            Button("Restore from backup…") { Task { await prepareManualRestore(backup) } }
        } header: {
            Text("Keep your tin safe")
        } footer: {
            Text("A copy of your tin in your own iCloud, updated as your tin changes.")
        }
    }

    private var filesSection: some View {
        Section("Export and import") {
            Button {
                Task { exportDoc = await makeExportDocument() }
            } label: {
                Label("Export collection (CSV)", systemImage: "square.and.arrow.up")
            }
            .disabled(app.collection == nil || app.store == nil || importInFlight)
            Button {
                importing = true
            } label: {
                Label("Import collection (CSV)…", systemImage: "square.and.arrow.down")
            }
            .disabled(app.collection == nil || app.store == nil || importInFlight)
            if importInFlight {
                HStack(spacing: 6) { ProgressView(); Text("Importing…") }
            }
            Button("Collection report (PDF)") { showingReport = true }
                .disabled(app.collection?.entries.isEmpty ?? true)
        }
    }

    private static func backupStatusText(_ status: BackupService.Status) -> String {
        switch status {
        case .unknown: return "No backup yet"
        case .unavailable: return "iCloud unavailable"
        case .backedUp(let date):
            return "Backed up \(date.formatted(date: .abbreviated, time: .shortened))"
        case .failed: return "Last backup failed"
        }
    }

    /// Load the backup before confirming, so the dialog can show its entry count and date.
    /// Errors (unavailable / missing / undecodable) surface in the failure alert.
    private func prepareManualRestore(_ backup: BackupService) async {
        do {
            restoreCandidate = try await backup.loadBackup()
            confirmingRestore = true
        } catch {
            restoreError = error.localizedDescription
        }
    }

    private var manualRestoreTitle: String {
        guard let c = restoreCandidate else { return "Restore from backup?" }
        let n = c.entries.filter { !$0.isSold }.cardCount
        return "Restore \(n) \(n == 1 ? "card" : "cards") from \(c.exportedAt.formatted(date: .abbreviated, time: .omitted))?"
    }

    private var restoreErrorBinding: Binding<Bool> {
        Binding(get: { restoreError != nil }, set: { if !$0 { restoreError = nil } })
    }

    private var printoutSection: some View {
        Section {
            TextField("Name or handle", text: $contactLine)
                .autocorrectionDisabled()
        } header: {
            Text("Printout contact line")
        } footer: {
            Text("Shown in the header of printed trade sheets, wishlists, and collection reports. Leave empty to omit.")
        }
    }

    /// The calibration knob for a physical process. The stock's margins are derived arithmetic,
    /// not measured, and printers differ in unprintable margin and feed alignment — so a layout
    /// that is arithmetically perfect still lands 1–2 mm off and no amount of care in the code
    /// fixes it. Print the alignment page, measure the error, type it here.
    /// ⚠️ Its own `struct`, not another computed property on this view. `sections` above already
    /// had to be split out of `body` because ten sections tipped the type checker into "unable to
    /// type-check this expression in reasonable time"; an eleventh built from generic
    /// `LabeledContent` + `TextField(value:format:)` sent it away for seven minutes with no error
    /// and no output. A child View is a fresh, small inference context and costs nothing.
    private var labelsSection: some View {
        LabelsSettingsSection(offsetX: $labelOffsetX, offsetY: $labelOffsetY,
                              focused: $labelOffsetFocused,
                              onPrintAlignment: { printingAlignment = true })
    }

    fileprivate struct LabelsSettingsSection: View {
        @Binding var offsetX: Double
        @Binding var offsetY: Double
        var focused: FocusState<Bool>.Binding
        let onPrintAlignment: () -> Void

        var body: some View {
            CopyIDSettingsSection()
            Section {
                row("Shift right", value: $offsetX)
                row("Shift down", value: $offsetY)
                Button("Print alignment page", action: onPrintAlignment)
            } header: {
                Text("Card labels")
            } footer: {
                Text("Millimetres; negative values shift the other way. Print the alignment page on plain paper at 100% (not \"scale to fit\"), hold it against a label sheet, and enter the error you measure.")
            }
        }

        private func row(_ title: String, value: Binding<Double>) -> some View {
            HStack {
                Text(title)
                Spacer()
                // `.numbersAndPunctuation`, not `.decimalPad`: the offset can be negative and the
                // decimal pad has no minus sign. Either way there is no return key, which is why
                // SettingsView carries a keyboard-toolbar Done bound to `focused`.
                TextField("0", value: value, format: .number)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .focused(focused)
            }
        }
    }

    private var storageSection: some View {
        Section("Storage") {
            LabeledContent("Cached images", value: model.sizeText)
            Button("Clear image cache", role: .destructive) { confirmingClear = true }
        }
    }

    // MARK: Testing

    /// Xcode and (unlocked) TestFlight builds only, never the App Store — see `TestingTools` for
    /// why this is a runtime gate rather than `#if DEBUG`.
    @ViewBuilder private var testingSection: some View {
        if TestingTools.isVisible(channel: channel, unlocked: testingUnlocked) {
            Section {
                if let small = pack.small { ScannerTrialRows(small: small) }
                LabeledContent("Days used", value: "\(UserDefaults.standard.integer(forKey: SupportAsk.activeDaysKey)) of \(SupportAsk.minActiveDays)")
                LabeledContent("Cards in tin", value: "\(app.collection?.entries.reduce(0) { $0 + $1.qty } ?? 0) of \(SupportAsk.minCards)")
                LabeledContent("Next tip note", value: supportNextNoteText)
                Button("Show support ask") {
                    TestingTools.showSupportAsk()
                    dismiss()
                }
                LabeledContent("Rating pop-up", value: ratingLastAskedText)
                Button("Show rating request") {
                    TestingTools.showRatingRequest()
                    dismiss()
                }
                Button("Reset to first launch", role: .destructive) { confirmingFirstRunReset = true }
                    .confirmationDialog("Reset prompts and tips to first launch?",
                                        isPresented: $confirmingFirstRunReset, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) {
                            TestingTools.resetToFirstLaunch()
                            dismiss()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your tin, wishlist, backups and settings stay. Swipe the app away and reopen it to finish: tips come back on the next launch.")
                    }
                if channel == .testFlight {
                    Button("Hide testing tools") { testingUnlocked = false; versionTaps = 0 }
                }
            } header: {
                Text("Testing")
            } footer: {
                Text("Card scanner switches the Scan tab between today's scanner and a small one being tried out, with its own download of about 22 MB. The time runs from the first picture of a card to the answer. A tip note first appears after \(SupportAsk.minCards) cards and \(SupportAsk.minActiveDays) days of use, then at most every \(Int(SupportPromptModel.cooldown / 86_400)) days (\(Int(SupportPromptModel.dismissedCooldown / 86_400)) after ✕, \(Int(SupportPromptModel.tippedCooldown / 86_400)) after a tip). \"Show support ask\" lets the next one appear now: file a scan, or open Portfolio, Watching or My Cards movers. The App Store rating pop-up is asked for after a scan session of \(RatingPromptModel.minFiled)+ cards filed with no errors, after the same wait, once per version and at most every \(Int(RatingPromptModel.cooldown / 86_400)) days, never in the same visit as a tip note. \"Show rating request\" asks on the next scan filed; iOS shows the pop-up only in Xcode builds, never in TestFlight. \"Reset to first launch\" brings back every prompt, banner and tip you've dismissed, as on a new install. Not in App Store builds.")
            }
        }
    }

    /// When the rating pop-up was last asked for, for the Testing section.
    private var ratingLastAskedText: String {
        let t = UserDefaults.standard.double(forKey: RatingPromptModel.lastRequestKey)
        guard t > 0 else { return "Never asked" }
        let version = UserDefaults.standard.string(forKey: RatingPromptModel.lastVersionKey) ?? ""
        return "\(Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .omitted)) · \(version)"
    }

    /// When the cooldown lets the next tip note appear, for the Testing section.
    private var supportNextNoteText: String {
        let next = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: SupportPromptModel.nextEligibleKey))
        return next <= Date() ? "No cooldown" : next.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Debug

    #if DEBUG
    private var debugSection: some View {
        Section {
            Toggle("Simulate primary outage", isOn: Binding(
                get: { AppConfig.simulatePrimaryOutage },
                set: { AppConfig.simulatePrimaryOutage = $0 }))
            Button("Delete catalog & re-download", role: .destructive) {
                confirmingCatalogWipe = true
            }
            .disabled(app.catalogDownloadProgress != nil)
            Button("Rewind recorded pack version") { confirmingPackRewind = true }
                .disabled(pack.installedVersion == nil || pack.isDownloading)
        } header: {
            Text("Debug")
        } footer: {
            Text("Forces the self-hosted origin to fail so the backup origin can be tested. \"Delete catalog & re-download\" wipes the installed catalog and pulls a fresh one, honoring the outage switch above. \"Rewind recorded pack version\" drops the recorded scanner-pack version by one without touching the pack file, so a pack update can be rehearsed against the live server — relaunch to pick it up. Debug builds only.")
        }
    }
    #endif
}

/// One backend's reachability: label, one-line detail, and a colored dot (gray until probed).
private struct StatusRow: View {
    let title: String
    let systemImage: String
    let ok: Bool?
    let detail: String

    var body: some View {
        HStack {
            Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 24)
            Text(title)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Circle().fill(dotColor).frame(width: 9, height: 9)
        }
    }

    /// A 9pt dot is a graphic, not text — but it is the ONLY thing distinguishing a healthy
    /// connection row from a failed one, and systemGreen at 2.22:1 misses even the 3:1 floor for
    /// meaning-bearing graphics. Same tokens as the text, so a green dot and a green number agree.
    private var dotColor: Color {
        switch ok {
        case .some(true): return .statusPositive
        case .some(false): return .statusNegative
        case nil: return .gray
        }
    }
}

/// Import outcome for the result sheet: headline, experimental-format tag, skipped-rows file.
struct ImportSummary: Identifiable {
    let id = UUID()
    let text: String
    let experimental: Bool
    let skippedURL: URL?
}

private struct ImportResultSheet: View {
    let summary: ImportSummary
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: SharePayload?

    var body: some View {
        NavigationStack {
            List {
                Text(summary.text)
                if summary.experimental {
                    Label("This format's support is experimental — double-check the imported cards.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let url = summary.skippedURL {
                    // Not a `ShareLink` — see `ShareSheet`. This one is the least likely to have
                    // been broken (a plain row, already inside a presented sheet) and the least
                    // likely to be noticed if it were: it only appears after an import that
                    // skipped rows. Converted with the rest rather than left as the odd one out.
                    Button("Share skipped rows (CSV)") { sharing = SharePayload(url: url) }
                }
            }
            .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
            .navigationTitle("Import complete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}

/// `collectionReportFlow` needs non-optional `CollectionModel`/`CatalogStore`; at Settings' top
/// level (`SettingsView.body`) `AppModel`'s `collection`/`store` are still optional. No-ops when
/// either is nil, so the flow is attached to the whole screen (matching CollectionView) instead
/// of a single row button — the flow's progress UI is an `.overlay` and sizes to whatever it's
/// attached to.
private struct OptionalCollectionReportFlow: ViewModifier {
    @Binding var isActive: Bool
    let collection: CollectionModel?
    let store: CatalogStore?

    func body(content: Content) -> some View {
        if let collection, let store {
            content.collectionReportFlow(isActive: $isActive, collection: collection, store: store)
        } else {
            content
        }
    }
}

/// Settings → App → Currency: US dollars (the default) or euros, and the exchange rate in use.
/// Its own view so the settings list stays within the type-checker's reach.
struct CurrencySettingRow: View {
    @Bindable var currencies: Currencies

    var body: some View {
        Picker(selection: $currencies.display) {
            ForEach(Currency.allCases, id: \.self) { Text($0.label).tag($0) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Currency")
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        // Switching to euros is the moment a rate first matters; fetch one if it's due.
        .onChange(of: currencies.display) { _, now in
            if now == .eur { Task { await currencies.fetchIfDue() } }
        }
    }

    private var detail: String {
        if let rate = currencies.rate {
            let usd = MoneyFormat.plain(rate.usdPerEur, .usd, fraction: 4)
            return "€1 = \(usd), \(rate.dateText). Converted prices are marked ≈. \(ExchangeRate.source)."
        }
        return "No exchange rate yet: amounts that need converting show in their own currency. \(ExchangeRate.source)."
    }
}
