import Foundation
import Observation

/// Living links for binders: the same encrypted, revocable link the wishlist and trade list have
/// (`LiveShare`, SHARING.md), one per binder instead of one per list.
///
/// Off until the owner shares a binder. After that the link follows it: `bindersChanged` re-uploads
/// a shared binder whose list, name or page size changed, and stays quiet otherwise.
@MainActor @Observable
final class BinderShareModel {
    /// Binder id → its link.
    private(set) var links: [String: LiveShare.Link] = [:]

    private let store: KeyValueStore
    private let transport: LiveShareTransport
    private let now: () -> Date
    private let debounce: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?

    private static let storageKey = "links.binder"

    init(store: KeyValueStore = KeychainStore(service: "ai.reyes.thetin.liveshare"),
         transport: LiveShareTransport = WorkerLiveShareTransport(),
         now: @escaping () -> Date = { Date() }, debounce: Duration = .seconds(3)) {
        self.store = store; self.transport = transport; self.now = now; self.debounce = debounce
        links = store.get(Self.storageKey)
            .flatMap { try? JSONDecoder().decode([String: LiveShare.Link].self, from: Data($0.utf8)) } ?? [:]
    }

    private func persist() {
        guard !links.isEmpty else { store.delete(Self.storageKey); return }
        if let data = try? JSONEncoder().encode(links), let json = String(data: data, encoding: .utf8) {
            store.set(Self.storageKey, json)
        }
    }

    func link(_ binderId: String) -> LiveShare.Link? { links[binderId] }

    /// Upload the binder and hand back its link. Throws, keeping nothing, if the upload fails: a
    /// link that opens to "no longer shared" is worse than no link.
    func start(_ binderId: String, payload: ShareList.Payload) async throws -> URL {
        if let existing = links[binderId] { return existing.url() }
        let link = LiveShare.newLink(kind: .binder, now: now())
        let uploaded = try await upload(link, plaintext: try ShareList.encodeRaw(payload))
        links[binderId] = uploaded
        persist()
        return uploaded.url()
    }

    /// Delete the upload, then forget the link. A failed delete keeps the link, so nobody believes
    /// a binder is private while it is still up.
    func stop(_ binderId: String) async throws {
        guard let link = links[binderId] else { return }
        try await transport.revoke(link)
        links[binderId] = nil
        persist()
    }

    /// Binders or the cards in them changed. `payload` is built after the burst settles, and only
    /// for binders that are shared. nil = that binder isn't there, so its link is left alone.
    func bindersChanged(payload: @escaping @MainActor (String) -> ShareList.Payload?) {
        guard !links.isEmpty else { return }
        pending?.cancel()
        pending = Task { [weak self, debounce] in
            guard (try? await Task.sleep(for: debounce)) != nil, let self else { return }
            for id in self.links.keys.sorted() {
                if let payload = payload(id) { await self.sync(id, payload: payload) }
            }
        }
    }

    /// Upload if the list changed, or if the server would soon expire it. Failures are retried on
    /// the next change, as `LiveShareModel.sync` does.
    func sync(_ binderId: String, payload: ShareList.Payload) async {
        guard let link = links[binderId], let plaintext = try? ShareList.encodeRaw(payload) else { return }
        if link.uploadedDigest == LiveShare.digest(plaintext), let at = link.uploadedAt,
           now().timeIntervalSince(at) < LiveShare.refreshAfter { return }
        guard let updated = try? await upload(link, plaintext: plaintext),
              links[binderId]?.id == link.id else { return }   // stopped meanwhile
        links[binderId] = updated
        persist()
    }

    private func upload(_ link: LiveShare.Link, plaintext: Data) async throws -> LiveShare.Link {
        try await transport.upload(try LiveShare.seal(plaintext, for: link), for: link)
        var updated = link
        updated.uploadedAt = now()
        updated.uploadedDigest = LiveShare.digest(plaintext)
        return updated
    }
}
