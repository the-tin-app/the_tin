import SwiftUI

/// Route to a trade match. Starts from whichever of the friend's lists was opened; the other is
/// pasted on the screen.
struct TradeMatchRoute: Hashable {
    var want: ShareList.Payload?
    var trade: ShareList.Payload?
}

/// A friend's want list and trade list, matched against your tin. See `TradeMatch`.
struct TradeMatchView: View {
    @State var want: ShareList.Payload?
    @State var trade: ShareList.Payload?
    let store: CatalogStore
    let collection: CollectionModel
    let wants: WantsModel?

    @State private var pasted = ""
    @State private var pasteError: String?
    @State private var resolving = false

    init(route: TradeMatchRoute, store: CatalogStore, collection: CollectionModel, wants: WantsModel?) {
        _want = State(initialValue: route.want)
        _trade = State(initialValue: route.trade)
        self.store = store; self.collection = collection; self.wants = wants
    }

    private var result: TradeMatch.Result {
        TradeMatch.compute(theirWants: want?.i ?? [], theirTrades: trade?.i ?? [],
                           myEntries: collection.entries, myWants: wants?.wanted ?? [])
    }

    var body: some View {
        let result = result
        List {
            if want == nil || trade == nil { pasteSection }
            if trade != nil {
                Section {
                    if result.theyHaveYouWant.isEmpty {
                        Text("Nothing on their trade list is on your wishlist.").foregroundStyle(.secondary)
                    }
                    ForEach(result.theyHaveYouWant, id: \.c) { row($0, detail: $0.d.map { "Their copy: \($0)" }) }
                } header: { Text("They have, you want") }
            }
            if want != nil {
                Section {
                    if result.youHaveTheyWant.isEmpty {
                        Text("You don't own anything on their wishlist yet.").foregroundStyle(.secondary)
                    }
                    ForEach(result.youHaveTheyWant, id: \.item.c) { give in
                        row(give.item, detail: give.markedForTrade ? "On your trade list"
                            : give.copies.count == 1 ? "You own 1" : "You own \(give.copies.count)")
                    }
                } header: { Text("You have, they want") }
            }
            if !result.isEmpty {
                Section {
                    NavigationLink(value: TradeSessionRoute(offer: result.proposedTheirs,
                                                            yours: result.proposedYours)) {
                        Label("Start a trade with these", systemImage: "arrow.left.arrow.right")
                    }
                } footer: {
                    Text("Puts one copy of each match on the table, priced. Adjust before you agree. Nothing here is saved or sent.")
                }
            }
        }
        .navigationTitle("Trade match")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pasteSection: some View {
        Section {
            TextField(want == nil ? "Paste their wishlist link" : "Paste their trade list link", text: $pasted)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button(resolving ? "Opening…" : "Add") { Task { await add() } }
                .disabled(pasted.isEmpty || resolving)
            if let pasteError { Text(pasteError).font(.footnote).foregroundStyle(Color.statusNegative) }
        } footer: {
            Text("Ask them for the other list's share link. It opens on this phone; nobody else sees the match.")
        }
    }

    private func add() async {
        resolving = true
        defer { resolving = false }
        do {
            let payload = try await SharedLinkResolver.resolve(pasted)
            // Not a `switch`: other list kinds (a view-only collection link) aren't matchable,
            // and an exhaustive switch would break the build the day one is added.
            if payload.k == .want { want = payload }
            else if payload.k == .trade { trade = payload }
            else { pasteError = "That link is a different kind of list. Paste their wishlist or trade list link."; return }
            pasted = ""; pasteError = nil
        } catch SharedLinkResolver.Failure.gone {
            pasteError = "That link isn't shared any more."
        } catch {
            pasteError = "That doesn't look like a The Tin list link."
        }
    }

    private func row(_ item: ShareList.Item, detail: String?) -> some View {
        let card = try? store.card(id: item.c)
        return HStack(spacing: 12) {
            CardImageView(card: card, quality: "low").frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.n ?? card?.name ?? item.c).font(.body.weight(.semibold))
                if let set = item.s { Text(set).font(.caption).foregroundStyle(.secondary) }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
