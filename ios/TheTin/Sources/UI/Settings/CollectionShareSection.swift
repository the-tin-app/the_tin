import SwiftUI

/// Settings → "Share your tin": the read-only web viewer. A living link (`LiveShareModel`, kind
/// `.collection`) whose page lists every card you own by divider — and no prices.
///
/// Same transport and guarantee as wishlist and trade links (SHARING.md): encrypted on the phone,
/// key in the link's fragment, revocable by "Stop sharing", expires 90 days after its last update.
/// The switch for the whole-tin view link. Off in shipping builds until the site's `/l/` page that
/// renders a `collection` link is live (SETUP.md): today's live page reads any link that isn't a
/// trade list as a wanted list, so a shared tin would arrive as "240 cards wanted". Debug builds
/// can preview it with the `viewerPreview` default.
enum TinViewLinkFeature {
    static var available: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "viewerPreview")
        #else
        false
        #endif
    }
}

struct CollectionShareSection: View {
    let shares: LiveShareModel
    let collection: CollectionModel
    let store: CatalogStore

    @State private var sharing: SharePayload?
    @State private var working = false
    @State private var failure: String?
    @State private var confirmingStop = false

    var body: some View {
        let live = shares.link(.collection)
        Section {
            Button {
                share()
            } label: {
                HStack {
                    Label(live == nil ? "Share a view-only link to your tin" : "Share your tin's link",
                          systemImage: "globe")
                    if working { Spacer(); ProgressView() }
                }
            }
            .disabled(working || collection.entries.isEmpty)
            if live != nil {
                Button("Stop sharing your tin", role: .destructive) { confirmingStop = true }
                    .disabled(working)
            }
        } footer: {
            Text("Anyone with the link sees your cards by divider, with condition and grade, in a browser. No prices, photos or sealed products. It updates as your tin changes, and stops working when you stop sharing.")
        }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .confirmationDialog("Stop sharing your tin?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop sharing", role: .destructive) { stop() }
        } message: {
            Text("Anyone with the link will see that it's no longer shared. Sharing again makes a new link.")
        }
        .alert("Couldn't update sharing", isPresented: Binding(get: { failure != nil },
                                                             set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func share() {
        if let existing = shares.link(.collection) { sharing = SharePayload(url: existing.url()); return }
        working = true
        Task {
            defer { working = false }
            do {
                sharing = SharePayload(url: try await shares.start(.collection,
                                                                   items: ShareItems.collection(collection, store: store)))
            } catch LiveShareTransportError.status(413) {
                failure = "Your tin is too large for a shared link right now."
            } catch {
                failure = "The link couldn't be created. Check your connection and try again."
            }
        }
    }

    private func stop() {
        working = true
        Task {
            defer { working = false }
            do { try await shares.stop(.collection) }
            catch { failure = "Your tin is still shared: the link couldn't be removed. Check your connection and try again." }
        }
    }
}
