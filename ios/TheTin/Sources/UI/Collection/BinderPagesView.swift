import SwiftUI

/// A binder, open: pages of pockets you flip through. A pocket shows the card that's in it, a card
/// you own that belongs there, or a faded one you still need, with its number and name.
struct BinderPagesView: View {
    let model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    let binderId: String

    private enum Sheet: Identifiable {
        case edit, addCards, pocket(Int), check(BinderScan)
        var id: String {
            switch self {
            case .edit: "edit"
            case .addCards: "add"
            case .pocket(let i): "pocket\(i)"
            case .check: "check"
            }
        }
    }

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int? = 0
    @State private var sheet: Sheet?
    @State private var sharing: SharePayload?
    @State private var confirmingShare = false
    @State private var shareFailure: String?
    @State private var working = false
    @State private var noScan = false
    @State private var deleting: Place?

    private var binder: Place? { model.place(binderId) }

    var body: some View {
        Group {
            if let binder { pages(binder) } else {
                ContentUnavailableView("Binder deleted", systemImage: "book.closed")
            }
        }
        .navigationTitle(binder?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let binder { menu(binder) }
            }
        }
        .sheet(item: $sheet) { sheetContent($0) }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .alert("Share this binder?", isPresented: $confirmingShare) {
            Button("Create a link") { startSharing() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anyone with the link can see the binder's name, its cards and which pocket each goes in. The link follows your changes until you stop sharing.")
        }
        .alert("Couldn't update sharing", isPresented: Binding(get: { shareFailure != nil },
                                                             set: { if !$0 { shareFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(shareFailure ?? "") }
        .alert("No recent binder scan", isPresented: $noScan) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Photograph the binder's pages with the binder lens first (Scan → Binder), then check it here. Scans are kept for a day.")
        }
        .binderDeleteAlert($deleting, model: model) { dismiss() }
    }

    @ViewBuilder private func pages(_ binder: Place) -> some View {
        let pockets = BinderPages.pockets(binder, entries: model.entries)
        let loose = BinderPages.loose(binder, entries: model.entries)
        VStack(spacing: 0) {
            if let p = BinderPages.progress(pockets) {
                ProgressView(value: Double(p.have), total: Double(p.planned)) {
                    Text("You have \(p.have) of \(p.planned)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.horizontal).padding(.top, 8)
                .frame(maxWidth: 700)
            }
            BinderPager(pockets: pockets, shape: binder.shape ?? .default, store: store, page: $page) {
                sheet = .pocket($0.index)
            }
            if !loose.isEmpty {
                NavigationLink {
                    BinderLooseCards(cards: loose, store: store)
                } label: {
                    Label("\(loose.count) here without a pocket", systemImage: "tray")
                        .font(.footnote)
                }
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: Sheet) -> some View {
        switch sheet {
        case .edit:
            BinderEditSheet(model: model, store: store, binder: binder)
        case .addCards:
            BinderAddCardsSheet(model: model, store: store, binderId: binderId)
        case .pocket(let index):
            BinderPocketSheet(model: model, store: store, wants: wants, binderId: binderId, index: index)
        case .check(let scan):
            if let binder {
                NavigationStack { BinderCheckView(model: model, store: store, place: binder, scan: scan) }
                    .wishlistUndoToast()
            }
        }
    }

    // MARK: Menu

    private func menu(_ binder: Place) -> some View {
        let link = app?.binderShares.link(binder.id)
        return Menu {
            Button { sheet = .edit } label: { Label("Edit binder", systemImage: "pencil") }
            Button { sheet = .addCards } label: { Label("Add a set or other cards", systemImage: "square.grid.3x3.fill") }
            Button { addPage(binder) } label: { Label("Add a page", systemImage: "plus.rectangle.portrait") }
            Section {
                Button {
                    if let link { sharing = SharePayload(url: link.url()) } else { confirmingShare = true }
                } label: { Label(link == nil ? "Share a link" : "Share its link", systemImage: "square.and.arrow.up") }
                Button { exportFile(binder) } label: { Label("Send as a file", systemImage: "doc.text") }
                if link != nil {
                    Button(role: .destructive) { stopSharing() }
                        label: { Label("Stop sharing", systemImage: "xmark.circle") }
                }
            }
            if !binder.isDigitalOnly {
                Button {
                    if let scan = BinderCache.shared.load() { sheet = .check(scan) } else { noScan = true }
                } label: { Label("Check against my latest binder scan", systemImage: "checklist") }
            }
            Button(role: .destructive) { deleting = binder } label: { Label("Delete binder", systemImage: "trash") }
        } label: {
            if working { ProgressView() } else { Label("Binder actions", systemImage: "ellipsis.circle") }
        }
        .disabled(working)
    }

    private func addPage(_ binder: Place) {
        let count = BinderPages.pageCount(binder, entries: model.entries)
        var b = binder
        b.pages = count + 1
        Task {
            if await model.savePlace(b) { withAnimation { page = count } }
        }
    }

    // MARK: Sharing

    private func startSharing() {
        guard let shares = app?.binderShares, let binder else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let payload = ShareItems.binder(binder, model: model, store: store)
                sharing = SharePayload(url: try await shares.start(binder.id, payload: payload))
            } catch {
                shareFailure = "The link couldn't be created. Check your connection and try again, or send the binder as a file, which needs no connection."
            }
        }
    }

    private func stopSharing() {
        guard let shares = app?.binderShares else { return }
        working = true
        Task {
            defer { working = false }
            do { try await shares.stop(binderId) } catch {
                shareFailure = "The binder is still shared, because the link couldn't be removed. Check your connection and try again."
            }
        }
    }

    private func exportFile(_ binder: Place) {
        let list = BinderList(binder: binder, entries: model.entries)
        let (cards, setNames) = ShareItems.catalogNames(for: list.plan, store: store)
        // The name ends up in a path: letters, numbers and spaces only.
        let safe = list.name.filter { $0.isLetter || $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safe.isEmpty ? "Binder" : safe).csv")
        do {
            try BinderListText.csv(list, cards: cards, setNames: setNames).write(to: url, options: .atomic)
            sharing = SharePayload(url: url)
        } catch {
            shareFailure = "The file couldn't be written. Check free storage and try again."
        }
    }
}

/// Cards kept in a binder that aren't in one of its pockets.
private struct BinderLooseCards: View {
    let cards: [CollectionEntry]
    let store: CatalogStore

    var body: some View {
        List(cards) { e in
            let card = try? store.card(id: e.cardId)
            NavigationLink(value: CardID(raw: e.cardId, highlight: CardHighlight(entry: e))) {
                HStack {
                    CardImageView(card: card, quality: "low").frame(width: 36)
                    Text(card?.name ?? e.cardId)
                    Spacer()
                    if e.qty > 1 { Text("×\(e.qty)").foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Without a pocket")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The pages themselves, swiped or stepped through. Shared by a binder of yours and a preview of
/// someone else's.
struct BinderPager: View {
    let pockets: [BinderPocket]
    let shape: BinderShape
    let store: CatalogStore
    @Binding var page: Int?
    var onTap: ((BinderPocket) -> Void)? = nil
    /// Catalog records for every pocket, read once and off the main actor.
    @State private var cards: [String: CardRecord] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { max(1, pockets.count / shape.pocketsPerPage) }
    private var current: Int { min(max(page ?? 0, 0), count - 1) }

    var body: some View {
        VStack(spacing: 0) {
            // Lazy paging, as in `GroupPagerView`: only the pages near the open one hold art.
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { p in
                        pageGrid(p).containerRelativeFrame(.horizontal).id(p)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            pageBar
        }
        .task(id: Set(pockets.compactMap(\.cardId))) { await load() }
        // Smaller or fewer pages can leave the position past the end.
        .onChange(of: count) { if (page ?? 0) >= count { page = count - 1 } }
        .onChange(of: page) { _, new in
            guard new != nil else { return }
            AccessibilityNotification.Announcement("Page \(current + 1) of \(count)").post()
        }
    }

    private func pageGrid(_ p: Int) -> some View {
        let per = shape.pocketsPerPage
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: shape.cols),
                      spacing: 10) {
                ForEach(pockets.filter { $0.index / per == p }) { pocket in
                    let cell = BinderPocketCell(pocket: pocket, card: pocket.cardId.flatMap { cards[$0] })
                    if let onTap {
                        Button { onTap(pocket) } label: { cell }.buttonStyle(.plain)
                    } else {
                        cell
                    }
                }
            }
            .padding()
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
    }

    private var pageBar: some View {
        HStack {
            Button { turn(to: current - 1) } label: { Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44) }
                .disabled(current == 0)
                .accessibilityLabel("Previous page")
            Spacer()
            Text("Page \(current + 1) of \(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button { turn(to: current + 1) } label: { Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44) }
                .disabled(current >= count - 1)
                .accessibilityLabel("Next page")
        }
        .padding(.horizontal)
        .frame(maxWidth: 700)
    }

    private func turn(to p: Int) {
        if reduceMotion { page = p } else { withAnimation { page = p } }
    }

    private func load() async {
        let ids = Array(Set(pockets.compactMap(\.cardId)))
        guard !ids.isEmpty else { cards = [:]; return }
        let store = self.store
        let found = await Task.detached(priority: .userInitiated) { (try? store.cards(ids: ids)) ?? [] }.value
        guard !Task.isCancelled else { return }
        cards = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

private struct BinderPocketCell: View {
    let pocket: BinderPocket
    let card: CardRecord?

    private var printing: String? {
        (pocket.isFiled ? pocket.copy?.variant : pocket.planned?.variant)
            .flatMap(CardVariant.init(rawValue:)).flatMap { $0 == .regular ? nil : $0.label }
    }

    var body: some View {
        VStack(spacing: 3) {
            if pocket.isEmpty {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .aspectRatio(0.717, contentMode: .fit)
                    .overlay { Image(systemName: "plus").font(.caption).foregroundStyle(.tertiary) }
            } else {
                CardImageView(card: card, quality: "low")
                    .opacity(pocket.isMissing ? 0.28 : 1)
                    .overlay {
                        if pocket.isMissing {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4]))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if pocket.holdsAnotherCard {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption).padding(3)
                                .background(.ultraThinMaterial, in: Circle()).padding(3)
                        }
                    }
                Text(line).font(.caption2).foregroundStyle(pocket.isMissing ? .primary : .secondary).lineLimit(1)
                // Two pockets for one card differ only by printing, so the printing is written out.
                if let printing {
                    Text(printing).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        // A plain button is hit-tested on what it draws, and an empty pocket draws only an outline.
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var line: String {
        guard let card else { return pocket.cardId ?? "" }
        return "#\(card.number) \(card.name)"
    }

    private var spoken: String {
        guard !pocket.isEmpty else { return "Empty pocket" }
        let name = card.map { "\($0.name), number \($0.number)" } ?? (pocket.cardId ?? "Card")
        let state = pocket.isMissing ? "you don't have it yet"
            : pocket.holdsAnotherCard ? "in this pocket, but another card is planned here"
            : pocket.isFiled ? "in this pocket" : "in your tin"
        return [name, printing, state].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Someone else's binder, read against your own tin before you add it. Nothing is saved until you
/// tap Add.
struct SharedBinderView: View {
    let list: BinderList
    let model: CollectionModel
    let store: CatalogStore
    @State private var page: Int? = 0
    @State private var added: String?

    var body: some View {
        let preview = list.place(id: "shared", sortOrder: 0)
        let pockets = BinderPages.pockets(preview, entries: model.entries)
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                if let p = BinderPages.progress(pockets) {
                    Text("You have \(p.have) of the \(p.planned) cards in this binder.").font(.subheadline)
                }
                if let added {
                    NavigationLink(value: BinderRoute(id: added)) { Label("Added. Open it", systemImage: "checkmark.circle") }
                } else {
                    Button("Add to my binders") {
                        Task {
                            let new = list.place(sortOrder: (model.places.map(\.sortOrder).max() ?? -1) + 1)
                            if await model.savePlace(new) { added = new.id }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(list.plan.isEmpty)
                }
            }
            .padding(.top, 10)
            BinderPager(pockets: pockets, shape: list.shape, store: store, page: $page)
        }
        .navigationTitle(preview.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
