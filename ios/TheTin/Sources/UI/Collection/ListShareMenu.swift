import SwiftUI

/// The share button on the Wanted and For Trade screens: a living link or a snapshot.
///
/// - **Live** (`LiveShareModel`): `thetinapp.com/l/<id>#<key>`. Encrypted, uploaded, kept current
///   as the list changes, carries the whole list, and can be revoked. The first tap creates it;
///   after that the same link is handed out again, so a link already posted keeps working.
/// - **Snapshot** (`ShareList`): the list frozen into the URL. Nothing is uploaded, it unfurls with
///   a card count in Discord, and it can't be revoked or updated — and long lists truncate.
///
/// ⚠️ Both open the system sheet through `sharing` (see `ShareSheet`) — never a `ShareLink`.
struct ListShareMenu: View {
    let kind: ShareList.Kind
    let snapshot: (url: URL, included: Int)?
    let total: Int
    /// Built only when a live link is actually created — catalog reads, so not per body pass.
    let liveItems: () -> [ShareList.Item]
    @Binding var sharing: SharePayload?

    @Environment(AppModel.self) private var app: AppModel?
    @State private var working = false
    @State private var failure: String?
    @State private var confirmingStop = false

    var body: some View {
        let live = app?.liveShares.link(kind)
        Menu {
            Section("Live — updates as your list changes") {
                Button {
                    shareLive()
                } label: {
                    Label(live == nil ? "Share a live link" : "Share your live link",
                          systemImage: "dot.radiowaves.left.and.right")
                }
                if live != nil {
                    Button(role: .destructive) {
                        confirmingStop = true
                    } label: {
                        Label("Stop sharing live link", systemImage: "xmark.circle")
                    }
                }
            }
            Section("Snapshot — frozen, nothing uploaded") {
                Button {
                    if let snapshot { sharing = SharePayload(url: snapshot.url) }
                } label: {
                    Label((snapshot?.included ?? 0) < total
                          ? "Share the first \(snapshot?.included ?? 0) cards"
                          : "Share a snapshot link",
                          systemImage: "link")
                }
                .disabled(snapshot == nil)
            }
        } label: {
            if working { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
        }
        .accessibilityLabel(live == nil ? "Share this list" : "Share this list, live link on")
        .disabled(working)
        .confirmationDialog("Stop sharing this list?", isPresented: $confirmingStop,
                            titleVisibility: .visible) {
            Button("Stop sharing", role: .destructive) { stopLive() }
        } message: {
            Text("Anyone with the live link will see that it's no longer shared. Sharing again makes a new link.")
        }
        .alert("Couldn't update sharing", isPresented: Binding(get: { failure != nil },
                                                             set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func shareLive() {
        guard let shares = app?.liveShares else { return }
        if let existing = shares.link(kind) {
            sharing = SharePayload(url: existing.url())
            return
        }
        working = true
        Task {
            defer { working = false }
            do {
                sharing = SharePayload(url: try await shares.start(kind, items: liveItems()))
            } catch {
                failure = "The live link couldn't be created. Check your connection and try again — or share a snapshot link, which needs no connection."
            }
        }
    }

    private func stopLive() {
        guard let shares = app?.liveShares else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await shares.stop(kind)
            } catch {
                failure = "The list is still shared: the link couldn't be removed. Check your connection and try again."
            }
        }
    }
}
