import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        switch model.phase {
        case .launching:
            TinLoadingView(label: "Starting…")
        case .downloadingCatalog:
            FirstDownloadView(download: model.firstDownload)
        case .failed(let message):
            ContentUnavailableView {
                Label("Something went wrong", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await model.retry() } }
                    .buttonStyle(.borderedProminent)
            }
        case .ready:
            if let store = model.store, let collection = model.collection {
                MainTabView(store: store, collection: collection, wants: model.wants, model: model)
                    .restoreBackupPrompt(model.backup)
                    .modifier(AddedCardPrompt(app: model, collection: collection, store: store))
                    .environment(model.supportPrompt)
                    .environment(model.ratingPrompt)
                    .environment(\.refreshCatalog) { [model] in
                        let result = await model.refreshNow()
                        RefreshHaptic.forResult(result, isOffline: model.network.isOffline)?.play()
                    }
            }
        }
    }
}

/// The first launch, while the card catalog comes down: how big it is, how far along, and why.
private struct FirstDownloadView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil for the moment before the server has said how big it is.
    let download: FirstDownload?

    var body: some View {
        VStack(spacing: 12) {
            TinLoadingView()
            Text("Downloading card catalog…").font(.headline)
            if let download {
                VStack(spacing: 6) {
                    ProgressView(value: download.fraction)
                        .animation(reduceMotion ? nil : .linear(duration: 0.2), value: download.fraction)
                        .frame(maxWidth: 260)
                    Text(download.summary)
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Download progress")
                .accessibilityValue(download.summary)
            }
            Text("You only do this once. After it, browsing and search work offline.")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal)
        }
    }
}

private struct MainTabView: View {
    let store: CatalogStore
    let collection: CollectionModel
    let wants: WantsModel?
    @Bindable var model: AppModel
    /// Owned here, not in the Scan tab: the pack download must be startable from Settings and the
    /// first-run prompt, must keep running when the user leaves Scan, and must stay watchable
    /// from every tab.
    @State private var pack: ScannerPackModel
    @State private var searchModel: SearchModel?
    @State private var showingSettings = false
    /// The scan tray, owned HERE rather than in the Scan tab.
    ///
    /// A trade's incoming cards land in it too, and `ScanStagingStore.persisted()` reads the same
    /// file — so two instances would each hold half the tray and the last write would erase the
    /// other's cards. One instance, two writers.
    @State private var staging = ScanStagingStore.persisted()

    init(store: CatalogStore, collection: CollectionModel, wants: WantsModel?, model: AppModel) {
        self.store = store
        self.collection = collection
        self.wants = wants
        self.model = model
        _pack = State(wrappedValue: ScannerPackModel.live(catalogStore: store, network: model.network))
    }
    // Browse is no longer a tab: it lives behind Discover, which already had a (different)
    // browse row of its own. The freed slot went to Movers — the daily check-in this app had
    // no home for (2026-07-24).
    private enum Tab: Hashable { case discover, movers, search, tin, scan }
    // The tin is the product's home ("daily check-ins"), so launch there once it has cards;
    // an empty tin (first run) opens on Discover so there's something to see.
    @State private var selection: Tab =
        UserDefaults.standard.bool(forKey: "hasCards") ? .tin : .discover
    /// Path for the Tin tab's stack, so Siri and the Action button can push programmatically.
    @State private var tinPath = NavigationPath()
    /// Path for the Discover stack, so the empty tin's "Browse sets" CTA lands ON the catalog
    /// rather than on Discover's home with the catalog somewhere below the fold.
    @State private var discoverPath = NavigationPath()
    @State private var consumedCardToken = 0
    @State private var consumedTradeToken = 0
    @State private var consumedWantListToken = 0
    @State private var consumedBinderToken = 0
    @State private var consumedIntentToken = 0
    @State private var consumedImportToken = 0
    @State private var consumedPinnedToken = 0
    /// #198. Drives `\.hidesPrices` for the whole app, and drops the Movers tab — a screen that is
    /// nothing but price movement has nothing to show in collecting mode.
    @AppStorage(CollectingMode.storageKey) private var collectingMode = false

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack(path: $discoverPath) {
                DiscoverView(store: store, collection: collection, wants: model.wants,
                             goals: model.setGoals, signals: model.discoverSignals)
                    .catalogRefreshable()
                    // Install day is when someone is most likely on home Wi-Fi — the right moment
                    // to mention the scanner. A dismissible banner, never a modal: stacking a
                    // second large download behind the catalog's would make first run worse.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        ScannerPackPrompt(pack: pack, isExpensive: model.network.isExpensive) {
                            selection = .scan
                        }
                    }
                    .statusBanners(model: model, store: store)
            }
            .appToasts(model: model, pack: pack)
            .tabItem { Label("Discover", systemImage: "sparkles") }
            .tag(Tab.discover)

            // Settings — the only place the mode is switched — opens from the Tin tab, so the
            // selection is never Movers at the moment this tab disappears.
            if !collectingMode {
                NavigationStack {
                    MoversView(model: collection, store: store, wants: model.wants)
                        .catalogRefreshable()
                        .statusBanners(model: model, store: store)
                }
                .appToasts(model: model, pack: pack)
                .tabItem { Label("Movers", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(Tab.movers)
            }

            NavigationStack {
                Group {
                    if let searchModel {
                        SearchView(model: searchModel, store: store, collection: collection, wants: wants,
                                   goals: model.setGoals)
                    } else {
                        TinLoadingView()
                    }
                }
                .statusBanners(model: model, store: store)
            }
            .appToasts(model: model, pack: pack)
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(Tab.search)

            NavigationStack(path: $tinPath) {
                CollectionView(model: collection, store: store, wants: wants,
                               onGetStarted: { tab in
                                   switch tab {
                                   case .scan: selection = .scan
                                   case .search:
                                       searchModel?.text = ""   // a new card, not the last search
                                       selection = .search
                                   // There is no Browse tab any more — push the catalog onto
                                   // Discover's stack so the CTA lands ON it, not near it.
                                   case .browse:
                                       discoverPath.append(BrowseRoute())
                                       selection = .discover
                                   // Settings owns the whole import flow (picker, progress,
                                   // result sheet, skipped-rows export), so it is the honest
                                   // destination — but opened at the file picker, not at the top
                                   // of the list with Data eight sections down.
                                   case .importCSV:
                                       model.requestImportPicker()
                                       showingSettings = true
                                   }
                               },
                               scannerReady: pack.phase == .ready,
                               pack: pack,
                               // Searching your tin used to dead-end in a note telling you to go
                               // to another tab. Now it takes you there, carrying the query.
                               onSearchCatalog: { query in
                                   searchModel?.text = query
                                   selection = .search
                               },
                               goals: model.setGoals,
                               openPager: { id in tinPath.append(TinPagerRoute(groupId: id)) },
                               open: openFromTin,
                               staging: staging,
                               backup: model.backup,
                               // Filing the cards you just took is the obvious next step, so land
                               // on the tray rather than leaving it to be discovered later.
                               onExecutedTrade: { selection = .scan },
                               // A scanned label takes the same route a deep link does, so the
                               // in-app scanner and the system Camera land in the same place.
                               onOpenLabel: { model.openLabel($0) },
                               // The gear belongs to CollectionView's own toolbar. Applying it
                               // here as a second `.toolbar` is what lost it on iPadOS 18.
                               onOpenSettings: { showingSettings = true })
                    .catalogRefreshable()
                    .sheet(isPresented: $showingSettings) { SettingsView(app: model, pack: pack) }
                    .statusBanners(model: model, store: store)
            }
            .appToasts(model: model, pack: pack)
            .tabItem { Label("The Tin", systemImage: "square.stack.3d.up") }
            .tag(Tab.tin)

            NavigationStack {
                ScanTabContainer(store: store, collection: collection, wants: model.wants,
                                 pack: pack, network: model.network,
                                 onOpenLabel: { model.openLabel($0) },
                                 onSearchInstead: { selection = .search },
                                 staging: staging)
                    .statusBanners(model: model, store: store)
            }
            // The Scan tab shows the full-screen progress view for the whole transfer, so a
            // toast here would say the same thing twice. It appears on every other tab — the
            // point of hoisting the download is that you can walk away from it.
            .appToasts(model: model, pack: pack, showsScannerToast: false)
            .tabItem { Label("Scan", systemImage: "camera.viewfinder") }
            .tag(Tab.scan)
        }
        .environment(\.hidesPrices, collectingMode)
        .modifier(TabFeel(selection: selection, hasUndo: collection.undoable != nil))
        .task {
            if searchModel == nil { searchModel = SearchModel(store: store) }
            consumeCardRoute()
            consumeTradeRoute()      // a shared list opened the app from cold
            consumeWantListRoute()
            consumeBinderRoute()
            consumeIntentRoute()   // …same for a cold launch from Siri or the Action button
            await pack.refresh()   // learn the pack's state once, for Settings and the prompt
        }
        // Living share links: see `LiveShareSync` (split out — one more modifier on this chain
        // and the type checker gives up on the whole body).
        .modifier(LiveShareSync(model: model, wants: wants, collection: collection, store: store,
                                onWantListRoute: consumeWantListRoute, onBinderRoute: consumeBinderRoute))
        .onChange(of: model.importRouteToken) { consumeImportRoute() }
        .onChange(of: model.cardRouteToken) { consumeCardRoute() }
        .onChange(of: model.tradeRouteToken) { consumeTradeRoute() }
        .onChange(of: model.pinnedRouteToken) { consumePinnedRoute() }
        // A shared WANT link belongs in the browser. `UIApplication.open` called from the app that
        // owns the universal link opens Safari rather than bouncing back here — which is the whole
        // point, since the association file cannot tell a want link from a trade link.
        .onChange(of: model.externalURLToken) {
            if let url = model.pendingExternalURL { UIApplication.shared.open(url) }
        }
        .onChange(of: model.intentRouteToken) { consumeIntentRoute() }
        // Labels are printed from the tin, from a card's detail screen (which lives under Search
        // and Discover too) and from the entry form — and that last one is a sheet that dismisses
        // itself, taking any flow it owned with it. Same reasoning as the alert below.
        .labelPrintFlow($model.labelRequest, store: store)
        // Someone else's label with a published record (`AppModel.openLabel`), over the card page.
        .sheet(item: $model.presentedCopyRecord) { OwnerRecordSheet(record: $0.record) }
        .modifier(SharedDeckSheet(app: model, collection: collection, store: store))
        // …and the screens that ask for one are four layers down, so they reach the model through
        // the environment rather than having it threaded through every initialiser between here
        // and them. Read as an OPTIONAL (`AppModel?`) everywhere — the non-optional form traps
        // when it is absent, which would take out previews and the view tests.
        .environment(model)
        // Collection writes can fail from any tab (card detail lives under Browse/Search too),
        // so the failure alert hangs off the TabView, not the Tin stack.
        .alert("Save failed", isPresented: Binding(
            get: { collection.writeError != nil },
            set: { if !$0 { collection.writeError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(collection.writeError?.message ?? "")
        }
    }

    /// A CSV opened in The Tin from Files / AirDrop / a share sheet. Settings owns the whole
    /// import flow — picker, progress, result sheet, skipped-rows export — so opening it is the
    /// honest destination rather than duplicating any of that at the root.
    private func consumeImportRoute() {
        guard model.importRouteToken > consumedImportToken, model.pendingImportURL != nil else { return }
        consumedImportToken = model.importRouteToken
        showingSettings = true
    }

    private func consumeIntentRoute() {
        guard model.intentRouteToken > consumedIntentToken,
              let route = model.pendingIntentRoute else { return }
        consumedIntentToken = model.intentRouteToken
        switch route {
        case .scan:
            selection = .scan
        case .search(let query):
            // searchModel is created in the same `.task` immediately above this call, so it
            // exists by the time a cold-launch intent is consumed.
            searchModel?.text = query
            selection = .search
        }
    }

    private func consumeCardRoute() {
        DeepLinkDiag.record("consumeCardRoute",
                            "token=\(model.cardRouteToken) consumed=\(consumedCardToken) "
                            + "pendingId=\(model.pendingCardId ?? "nil") tab=\(selection)")
        guard model.cardRouteToken > consumedCardToken, let id = model.pendingCardId else {
            DeepLinkDiag.record("dropped", "stale token or no pending id")
            return
        }
        consumedCardToken = model.cardRouteToken
        // A deep link can carry an unknown id (garbage link, or a card missing from an older
        // local catalog). The CardID destination has no not-found branch, so pushing it would
        // land on a blank screen — only navigate when the card actually resolves.
        guard (try? store.card(id: id)) != nil else {
            DeepLinkDiag.record("dropped", "catalog has no card '\(id)'")
            return
        }
        selection = .tin
        tinPath.append(CardID(raw: id, highlight: model.pendingCardHighlight))
        DeepLinkDiag.record("pushed", "\(id) depth=\(tinPath.count)")
    }

    /// Someone's shared trade list, opened in the app: land on a live trade with their side
    /// already filled in.
    ///
    /// The payload travels ON the route rather than being read out of `AppModel` by the screen, so
    /// one destination serves both a deep link and a trade you started yourself with nothing in it.
    private func consumeTradeRoute() {
        guard model.tradeRouteToken > consumedTradeToken,
              let offer = model.pendingTradeOffer else { return }
        consumedTradeToken = model.tradeRouteToken
        selection = .tin
        tinPath.append(TradeSessionRoute(offer: offer))
    }

    private func consumeWantListRoute() {
        guard model.wantListRouteToken > consumedWantListToken,
              let list = model.pendingWantList else { return }
        consumedWantListToken = model.wantListRouteToken
        selection = .tin
        tinPath.append(SharedWantListRoute(payload: list))
    }

    private func consumeBinderRoute() {
        guard model.binderRouteToken > consumedBinderToken,
              let list = model.pendingSharedBinder else { return }
        consumedBinderToken = model.binderRouteToken
        selection = .tin
        tinPath.append(SharedBinderRoute(list: list))
    }

    /// A tile, divider or card on the Tin tab.
    private func openFromTin(_ route: TinRoute) {
        switch route {
        case .everything: tinPath.append(TinAllCardsRoute())
        case .portfolio: tinPath.append(PortfolioRoute())
        case .movers: selection = .movers
        case .divider(let id): tinPath.append(id)
        case .card(let card): tinPath.append(card)
        case .binder(let id): tinPath.append(BinderRoute(id: id))
        case .door(.wishlist): tinPath.append(WantedRoute())
        case .door(.watching): tinPath.append(WatchingRoute())
        case .door(.forTrade): tinPath.append(TradeRoute())
        }
    }

    /// The confirmation toast's "View": land on the pinned row the card just moved to.
    private func consumePinnedRoute() {
        guard model.pinnedRouteToken > consumedPinnedToken,
              let route = model.pendingPinnedRoute else { return }
        consumedPinnedToken = model.pinnedRouteToken
        selection = .tin
        switch route {
        case .trade: tinPath.append(TradeRoute())
        // The card just hearted is a single. The list opens on the last segment used, or Sets, where
        // it looked as if it had vanished.
        case .wishlist: tinPath.append(WantedRoute(scope: .singles))
        case .divider(let id) where id.isEmpty: tinPath.append(TinAllCardsRoute())
        case .divider(let id): tinPath.append(id)
        }
    }
}

/// Anchors the offline banner directly under a tab's navigation bar.
/// Must live INSIDE the NavigationStack: a TabView-level `safeAreaInset` lets the child nav bars
/// draw over it (it was covering the Discover section headers).
private extension View {
    /// The one honesty banner above a tab's content. There is no support bar anywhere in the
    /// chrome: the only tip notes are `SupportNote`s inside the four screens that earn one.
    func statusBanners(model: AppModel, store: CatalogStore) -> some View {
        modifier(StatusBanners(model: model, store: store))
    }

    /// Attach to the tab's `NavigationStack`, never to its root view — see `AppToasts`.
    ///
    /// `showsScannerToast: false` on the Scan tab — that screen already renders the download
    /// full-size, so the toast would be a second copy of the same bar sitting on top of its
    /// Pause button. The toast exists for the other tabs, so progress follows you out of Scan.
    func appToasts(model: AppModel, pack: ScannerPackModel,
                   showsScannerToast: Bool = true) -> some View {
        modifier(AppToasts(model: model, pack: pack, showsScannerToast: showsScannerToast))
    }
}

/// The haptics for the tab shell, split out of `MainTabView.body` — more modifiers on that chain
/// and the type checker gives up on the whole body (same reason as `LiveShareSync`).
///
/// They live on the shell, once. `appToasts` is applied to all five tab stacks, so a trigger there
/// would fire up to five times per toast.
private struct TabFeel<Selection: Hashable>: ViewModifier {
    let selection: Selection
    let hasUndo: Bool

    func body(content: Content) -> some View {
        content
            // A tick on switching tabs, like the system's own pickers. Deliberately `.selection`,
            // the lightest pattern: tabs are switched constantly and this must never become a buzz.
            .sensoryFeedback(.selection, trigger: selection)
            // No haptic for confirmation toasts: both callers ("On your wishlist", "On your trade
            // list") follow an action that already has its own — the heart, the save's success —
            // and a second buzz beside it is noise. A delete raising Undo has no other, so it gets
            // a firmer thud.
            .sensoryFeedback(trigger: hasUndo) { _, new in
                new ? .impact(weight: .medium) : nil
            }
    }
}

/// Anchors the honesty banners — and, on The Tin, the support bar — under a tab's navigation bar.
/// Must live INSIDE the `NavigationStack`: a TabView-level `safeAreaInset` lets the child nav bars
/// draw over it (it was covering the Discover section headers).
///
/// **One banner, not a stack.** Offline and reduced-data could both render, and on Discover the
/// scanner-pack prompt sat above them as a third — so a first run, on cellular, with a backup-tier
/// catalog opened on four strips of chrome before a single card. They also say overlapping things:
/// both mean "these prices are not today's". Offline wins, because it is the one the user can't
/// act on and it dates the prices explicitly.
///
/// **The support bar is The Tin's alone.** DESIGN.md called it always-on and it was, on all five
/// tabs and every screen pushed from them — including the scanner viewfinder and search results,
/// where the relationship it asks about is not what the user is doing. It costs ~24pt of the top
/// of every screen in the app to say something one screen can say. Settings still carries the full
/// Support section, so the ask is never more than a tab away.
private struct StatusBanners: ViewModifier {
    let model: AppModel
    let store: CatalogStore

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.network.isOffline {
                    OfflineBanner(asOf: model.catalogState?.priceAsOf ?? (try? store.priceAsOf()) ?? nil)
                } else if model.reducedData {
                    ReducedDataBanner(installedTier: model.catalogState?.tier)
                }
            }
    }
}

/// The bottom toasts — undo, catalog update, scanner download.
///
/// Applied to the tab's `NavigationStack`, NOT to the stack's root view. Attached to the root, an
/// overlay is covered the moment anything is pushed: you delete a card inside a divider
/// (`GroupDetailView`), and the undo toast renders on the hidden root screen behind it. The Tin's
/// write-failure alert already lives at this level for the same reason — collection writes happen
/// from screens all over the app, so the response to one can't live on any single screen.
///
/// Pinning to the bottom of the NavigationStack puts the toast just above the tab bar (the stack's
/// frame stops there), which is also clear of the home indicator.
private struct AppToasts: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AppModel
    let pack: ScannerPackModel
    let showsScannerToast: Bool

    func body(content: Content) -> some View {
        content
            // `safeAreaInset`, not `overlay`: a TabView lays its content out BEHIND the tab bar and
            // communicates the bar via safe-area insets, so an overlay pinned to the bottom of the
            // NavigationStack renders underneath the tab bar and is never seen. safeAreaInset is
            // the modifier that means "place this in the safe area at the bottom of this
            // container" — it clears the tab bar, and being attached to the stack it stays put
            // when a screen is pushed.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if let confirmation = model.confirmation {
                        ConfirmToast(confirmation: confirmation) {
                            model.openPinned(confirmation.route)
                        }
                        .transition(toastTransition)
                    }
                    if let collection = model.collection, let undoable = collection.undoable {
                        // Both answers on the "Just added" sheet are one thing the owner did, so
                        // they get one toast and one Undo.
                        let along = model.wants?.undoable.flatMap { $0.goesWith == undoable.id ? $0 : nil }
                        UndoToast(undoable: undoable.offer(with: along)) {
                            if along != nil { model.wants?.undoRemoval() }
                            model.addedCards.forget(undo: undoable.id)
                            Task { await collection.undoLastDelete() }
                        }
                        .transition(toastTransition)
                    }
                    if let wants = model.wants, let undoable = wants.undoable,
                       undoable.standsAlone(beside: model.collection?.undoable?.id) {
                        UndoToast(undoable: undoable.offer) {
                            withAnimation(reduceMotion ? nil : .snappy) { wants.undoRemoval() }
                        }
                            .transition(toastTransition)
                    }
                    if let progress = model.catalogDownloadProgress {
                        UpdateToast(label: "Updating card data…", progress: progress)
                    }
                    // Follows the user out of the Scan tab — the whole point of hoisting the
                    // download is that they can walk away from it.
                    if showsScannerToast, case .downloading(let p) = pack.phase {
                        // "Setting up" is a lie once a pack is installed and scanning — that
                        // transfer is an update running behind a scanner that already works.
                        UpdateToast(label: "\(pack.isScannerUsable ? "Updating" : "Setting up") scanner… \(p.byteSummary)",
                                    progress: p.fraction)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25),
                       value: model.catalogDownloadProgress == nil)
            // Confirmation and undo toasts used to pop in and out: nothing animated them, so a
            // delete's "Undo" appeared with no motion to say where it came from. They rise from the
            // tab bar they sit above; Reduce Motion gets a plain fade.
            .animation(reduceMotion ? nil : .snappy(duration: 0.3),
                       value: model.confirmation?.id)
            .animation(reduceMotion ? nil : .snappy(duration: 0.3),
                       value: model.collection?.undoable != nil)
            .animation(reduceMotion ? nil : .snappy(duration: 0.3),
                       value: model.wants?.undoable?.id)
    }

    private var toastTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }
}

/// One-line invitation to set up the scanner, shown on Discover until it's taken or dismissed.
/// Deliberately a banner in the same vocabulary as the offline / reduced-data banners rather
/// than a modal — it must be ignorable.
private struct ScannerPackPrompt: View {
    let pack: ScannerPackModel
    let isExpensive: Bool
    let onOpen: () -> Void
    @AppStorage(AppConfig.scannerPromptDismissedKey) private var dismissed = false

    private var shouldShow: Bool {
        if dismissed { return false }
        return pack.phase == .notInstalled
    }

    var body: some View {
        if shouldShow {
            HStack(spacing: 10) {
                Image(systemName: "camera.viewfinder").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Add cards with your camera").font(.caption.bold())
                    Text(sizeCaption).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button("Set up", action: onOpen).font(.caption.bold()).buttonStyle(.bordered)
                Button {
                    dismissed = true
                } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss scanner setup")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    private var sizeCaption: String {
        guard let bytes = pack.publishedBytes else { return "One-time download, best on Wi-Fi" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return isExpensive ? "One-time \(size) download — best on Wi-Fi"
                           : "One-time \(size) download"
    }
}

/// Bottom card toast (approved mockup A) shown while a new daily catalog artifact is actually
/// downloading — never for the sub-second already-current check, see
/// `CatalogUpdater.ensureLatest(onProgress:)`. Byte-accurate % against the manifest's sizeBytes.
/// Also carries the scanner pack download, so leaving the Scan tab doesn't lose sight of it.
private struct UpdateToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let progress: Double

    /// Nothing has landed yet. A determinate bar pinned at 0% reads as a stalled download, and on
    /// a slow link the pack's first chunk is minutes away — so say "working" instead of "0%".
    private var isIndeterminate: Bool { progress <= 0 }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(label)
                Spacer()
                if isIndeterminate {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
            }
            // Monospaced digits so the byte count doesn't shuffle sideways as it counts up.
            .font(.caption.weight(.semibold).monospacedDigit())
            ProgressView(value: progress)
                .animation(reduceMotion ? nil : .linear(duration: 0.2), value: progress)
                .opacity(isIndeterminate ? 0.35 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        // Flat Tin Rule: chrome earns separation from a system material, never a shadow.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    /// The wishlist's undo toast, on a sheet that can add cards and stay open. `AppToasts` sits on
    /// the tab under the sheet, so an offer raised from here would run out behind it, unseen.
    func wishlistUndoToast() -> some View { modifier(WishlistUndoToast()) }
}

private struct WishlistUndoToast: ViewModifier {
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let wants = app?.wants, let undoable = wants.undoable {
                    UndoToast(undoable: undoable.offer) {
                        withAnimation(reduceMotion ? nil : .snappy) { wants.undoRemoval() }
                    }
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: app?.wants?.undoable?.id)
    }
}

/// What the undo toast needs from an offer, so the tin's deletes and the wishlist's removals share
/// one toast — and one look — without the toast knowing about either model.
private struct UndoOffer: Equatable {
    let id: UUID
    let message: String
    let expiresAt: Date
    let window: Duration
}

private extension CollectionModel.UndoableDelete {
    /// `removal`: a wishlist removal made in the same go, undone with this.
    func offer(with removal: WantsModel.UndoableRemoval?) -> UndoOffer {
        UndoOffer(id: id, message: ([message] + (removal.map { [$0.message] } ?? [])).joined(separator: ". "),
                  expiresAt: expiresAt, window: window)
    }
}

private extension WantsModel.UndoableRemoval {
    var offer: UndoOffer { UndoOffer(id: id, message: message, expiresAt: expiresAt, window: window) }
}

/// Six seconds to change your mind (`ToastWindow`). Same material vocabulary as `UpdateToast` so the bottom of
/// the screen has one voice; auto-dismisses, because an undo you have to dismiss is a dialog.
private struct UndoToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let undoable: UndoOffer
    let onUndo: () -> Void

    /// Share of the undo window still left, 1 → 0.
    private func remaining(at now: Date) -> CGFloat {
        let left = undoable.expiresAt.timeIntervalSince(now) / undoable.window.seconds
        return CGFloat(min(1, max(0, left)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(undoable.message)
                    .font(.subheadline)
                    .lineLimit(3)
                Spacer(minLength: 8)
                Button("Undo", action: onUndo)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
            // How long you have left. The offer used to vanish with no warning, so the only way
            // to learn the window was to miss it.
            //
            // Read off the clock on every frame, never an animation started once: one started while a
            // sheet was still leaving, or in the same update as the toast's own entrance, was lost and
            // the bar never showed (build 67). It isn't gated on Reduce Motion: this is the state
            // itself, not decoration, and freezing it would leave a bar that lies.
            // A scaled Capsule rather than ProgressView so it reads as a depleting bar, not a
            // task that's loading.
            TimelineView(.animation) { clock in
                Capsule()
                    .fill(.tint)
                    .scaleEffect(x: remaining(at: clock.date), y: 1, anchor: .leading)
            }
                .frame(height: 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)   // the label below already says undo is available
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        // Flat Tin Rule: chrome earns separation from a system material, never a shadow.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: undoable.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(undoable.message). Undo available.")
    }
}

/// "On your trade list · View" — the follow-through after a state change that moves a card to a
/// screen the user is not currently looking at.
///
/// No countdown bar, unlike `UndoToast`: there is no window to race, so a depleting bar would
/// imply urgency that isn't there.
private struct ConfirmToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let confirmation: AppModel.Confirmation
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(confirmation.message)
                .font(.subheadline)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("View", action: onOpen)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        // Flat Tin Rule: chrome earns separation from a system material, never a shadow.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: confirmation.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(confirmation.message). View available.")
    }
}

/// Shown while the installed catalog is a poorer tier than the one the user picked — e.g. a tier
/// switch that didn't finish, or a legacy install that predates the current choice. Every backup
/// origin (R2 included) now carries all three tiers, so this is never a "which server answered"
/// problem — otherwise missing history/grades would read as a bug rather than a state.
private struct ReducedDataBanner: View {
    /// `AppModel.catalogState?.tier`, the raw tier string of what's actually installed.
    let installedTier: String?

    private var tierTitle: String? {
        installedTier.flatMap { CatalogTier(rawValue: $0)?.title }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "externaldrive.badge.icloud")
            Text(tierTitle.map { "Showing \($0) card data — switch it in Settings" }
                 ?? "Showing a smaller catalog than you chose — switch it in Settings")
        }
        .font(.caption.bold())
        .padding(.vertical, 6).frame(maxWidth: .infinity)
        // ⚠️ **`ignoresSafeAreaEdges: []` is load-bearing, and only on iPad.** `background(_:)`
        // defaults to `.all`, so a view inside a top `safeAreaInset` paints the whole safe-area
        // region above itself. On iPhone that region is already filled by the navigation bar and
        // nothing showed — for the app's entire life. On **iPadOS 26 the tab bar floats at the top
        // and there is no nav bar there**, so this banner painted the status bar and the area
        // behind the floating tab pills: a full-bleed yellow header, on an app whose brief names
        // "kiddie Pokémon kitsch — no Pikachu-yellow" as an anti-reference.
        //
        // Found by rendering on an iPadOS 26 simulator, which is the ONLY thing that surfaces it —
        // the test iPad runs 18.7.9 and cannot. Do not delete this argument to tidy the call.
        .background(.yellow.opacity(0.9), ignoresSafeAreaEdges: [])
        .foregroundStyle(.black)
    }
}

private struct OfflineBanner: View {
    let asOf: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
            Text(asOf.map { "Offline — prices as of \($0)" } ?? "Offline")
        }
        .font(.caption.bold())
        .padding(.vertical, 6).frame(maxWidth: .infinity)
        // Same safe-area bleed as `ReducedDataBanner` — this one is topmost whenever you're
        // offline, which is exactly when it will be seen.
        .background(.orange.opacity(0.9), ignoresSafeAreaEdges: [])
        .foregroundStyle(.black) // white-on-orange fails contrast; black is ~9.5:1
    }
}

/// Presents the launch restore prompt whenever `BackupService` publishes an offer. When
/// acceptance detects the collection is no longer empty (first-scan race), the service
/// re-publishes the offer with `requiresOverwriteConfirmation` and this re-presents it as a
/// destructive warn-and-confirm.
private struct RestoreBackupPrompt: ViewModifier {
    let backup: BackupService
    @State private var offer: BackupService.RestoreOffer?
    @State private var presented = false

    func body(content: Content) -> some View {
        content
            .onChange(of: backup.restoreOffer, initial: true) { _, new in
                if let new { offer = new; presented = true }
            }
            .alert(offer?.requiresOverwriteConfirmation == true
                       ? "Replace everything in your tin?" : "iCloud Backup Found",
                   isPresented: $presented, presenting: offer) { offer in
                Button("Restore",
                       role: offer.requiresOverwriteConfirmation ? ButtonRole.destructive : nil) {
                    Task { await backup.acceptRestore(offer) }
                }
                Button("Not Now", role: .cancel) { backup.restoreOffer = nil }
            } message: { offer in
                Text(offer.requiresOverwriteConfirmation
                     ? "Your tin is no longer empty. Restoring replaces everything in it with the \(offer.cardCount)-card backup from \(dateText(offer))."
                     : "Restore \(offer.cardCount) \(offer.cardCount == 1 ? "card" : "cards") from the iCloud backup made \(dateText(offer))?")
            }
    }

    private func dateText(_ offer: BackupService.RestoreOffer) -> String {
        offer.exportedAt.formatted(date: .abbreviated, time: .omitted)
    }
}

private extension View {
    @ViewBuilder
    func restoreBackupPrompt(_ backup: BackupService?) -> some View {
        if let backup { modifier(RestoreBackupPrompt(backup: backup)) } else { self }
    }
}

/// Keeps the user's living share links current, and routes an opened shared want list.
///
/// Living share links follow the list from wherever it was edited — card detail, a scan, an
/// import — not only from the list screen. Debounced inside LiveShareModel, and a no-op unless
/// the user has a live link for that list.
///
/// No sync on foreground or at launch: the lists start EMPTY until their streams deliver, and
/// uploading that would blank a live link for everyone holding it. The first delivery is itself a
/// change, so it lands here — and that sync also does the 60-day refresh.
private struct LiveShareSync: ViewModifier {
    let model: AppModel
    let wants: WantsModel?
    let collection: CollectionModel
    let store: CatalogStore
    let onWantListRoute: () -> Void
    let onBinderRoute: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: wants?.entries) {
                guard let wants else { return }
                model.liveShares.listChanged(.want) { ShareItems.wants(wants, store: store) }
            }
            .onChange(of: collection.tradeEntries) {
                guard collection.hasLoadedEntries else { return }
                model.liveShares.listChanged(.trade) { ShareItems.trades(collection, store: store) }
            }
            // The view-only tin link: any edit to the tin or a divider name. Debounced and skipped
            // when unchanged inside LiveShareModel, and a no-op unless that link exists.
            .onChange(of: collection.entries) {
                guard collection.hasLoadedEntries else { return }
                model.liveShares.listChanged(.collection) { ShareItems.collection(collection, store: store) }
            }
            .onChange(of: collection.groups) {
                guard collection.hasLoadedEntries else { return }
                model.liveShares.listChanged(.collection) { ShareItems.collection(collection, store: store) }
            }
            .onChange(of: model.wantListRouteToken) { onWantListRoute() }
            .modifier(BinderShareSync(model: model, collection: collection, store: store, onRoute: onBinderRoute))
    }
}

/// The same for shared binders, each with its own link. Its own modifier for the type checker's sake.
/// `hasLoadedEntries` for the reason above: a binder with no plan is shared as the cards filed in it,
/// and those load after launch.
private struct BinderShareSync: ViewModifier {
    let model: AppModel
    let collection: CollectionModel
    let store: CatalogStore
    let onRoute: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: collection.places) { listsChanged() }
            .onChange(of: collection.entries) { listsChanged() }
            .onChange(of: model.binderRouteToken) { onRoute() }
    }

    private func listsChanged() {
        guard collection.hasLoadedEntries else { return }
        model.binderShares.bindersChanged { (id: String) -> ShareList.Payload? in
            guard let binder = collection.place(id) else { return nil }
            return ShareItems.binder(binder, model: collection, store: store)
        }
    }
}
