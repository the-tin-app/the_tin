import Foundation
import Observation

/// Talks to `/share/<id>` on the tin-backup Worker. Behind a protocol so `LiveShareModel` is
/// testable without a network.
protocol LiveShareTransport {
    func upload(_ blob: Data, for link: LiveShare.Link) async throws
    func revoke(_ link: LiveShare.Link) async throws
}

enum LiveShareTransportError: Error, Equatable { case status(Int), noAppCheck }

struct WorkerLiveShareTransport: LiveShareTransport {
    var baseURL: URL = AppConfig.backupBaseURL
    var http: HTTPClient = URLSessionHTTPClient()
    var appCheckToken: @Sendable (Bool) async -> String? = { await StorageAuth.appCheckToken(forcingRefresh: $0) }

    private func request(_ link: LiveShare.Link, method: String) -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("share").appendingPathComponent(link.id))
        req.httpMethod = method
        req.setValue(link.writeSecret, forHTTPHeaderField: "X-Share-Write")
        return req
    }

    func upload(_ blob: Data, for link: LiveShare.Link) async throws {
        // Same retry-once-on-401 shape as `Authorizers.appCheck`: an App Check token can be stale.
        for refresh in [false, true] {
            guard let token = await appCheckToken(refresh) else { throw LiveShareTransportError.noAppCheck }
            var req = request(link, method: "PUT")
            req.setValue(token, forHTTPHeaderField: "X-Firebase-AppCheck")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = blob
            let (_, res) = try await http.send(req)
            if (200..<300).contains(res.statusCode) { return }
            if res.statusCode == 401 && !refresh { continue }
            throw LiveShareTransportError.status(res.statusCode)
        }
    }

    /// No App Check: revoking must work even when attestation doesn't. The write secret is the proof.
    func revoke(_ link: LiveShare.Link) async throws {
        let (_, res) = try await http.send(request(link, method: "DELETE"))
        guard (200..<300).contains(res.statusCode) || res.statusCode == 404 else {
            throw LiveShareTransportError.status(res.statusCode)
        }
    }
}

/// The want list's and the trade list's living links: at most one each.
///
/// Owns the lifecycle — create, keep current, revoke — and nothing about what goes IN a list:
/// callers hand it the same `ShareList.Item`s a snapshot link is built from (`ShareItems`), so the
/// two kinds of link can never disagree about what a list contains.
///
/// **Keeping current** is `listChanged(_:items:)`, called from the root view whenever the wishlist
/// or the trade list changes, from any screen. It is debounced (SYNC.md, "Write frequency"): a
/// burst of edits is one upload, and an unchanged list is no upload at all.
@MainActor @Observable
final class LiveShareModel {
    private(set) var links: [ShareList.Kind: LiveShare.Link] = [:]

    private let store: KeyValueStore
    private let transport: LiveShareTransport
    private let now: () -> Date
    private let debounce: Duration
    @ObservationIgnored private var pending: [ShareList.Kind: Task<Void, Never>] = [:]

    init(store: KeyValueStore = KeychainStore(service: "ai.reyes.thetin.liveshare"),
         transport: LiveShareTransport = WorkerLiveShareTransport(),
         now: @escaping () -> Date = { Date() },
         debounce: Duration = .seconds(3)) {
        self.store = store; self.transport = transport; self.now = now; self.debounce = debounce
        for kind in [ShareList.Kind.want, .trade, .collection] {
            if let json = store.get(Self.storageKey(kind)),
               let link = try? JSONDecoder().decode(LiveShare.Link.self, from: Data(json.utf8)) {
                links[kind] = link
            }
        }
    }

    private static func storageKey(_ kind: ShareList.Kind) -> String { "link.\(kind.rawValue)" }

    private func save(_ link: LiveShare.Link) {
        links[link.kind] = link
        if let data = try? JSONEncoder().encode(link), let json = String(data: data, encoding: .utf8) {
            store.set(Self.storageKey(link.kind), json)
        }
    }

    func link(_ kind: ShareList.Kind) -> LiveShare.Link? { links[kind] }

    /// Create the living link and upload the list once, so the URL works the moment it's pasted.
    /// Throws (and keeps nothing) if that first upload fails — handing out a link that 404s would
    /// read as "revoked" to whoever opens it.
    func start(_ kind: ShareList.Kind, items: [ShareList.Item]) async throws -> URL {
        if let existing = links[kind] { return existing.url() }
        let link = LiveShare.newLink(kind: kind, now: now())
        let uploaded = try await upload(link, items: items)
        save(uploaded)
        return uploaded.url()
    }

    /// Stop sharing: delete the upload, then forget the link. If the delete fails the link is
    /// kept, so the user can try again rather than believing it's gone while it isn't.
    func stop(_ kind: ShareList.Kind) async throws {
        guard let link = links[kind] else { return }
        pending[kind]?.cancel()
        try await transport.revoke(link)
        links[kind] = nil
        store.delete(Self.storageKey(kind))
    }

    /// The list changed (or the app came forward). Debounced; a no-op without a living link.
    /// `items` is a closure so the catalog reads behind it run once, after the burst settles.
    func listChanged(_ kind: ShareList.Kind, items: @escaping @MainActor () -> [ShareList.Item]) {
        guard links[kind] != nil else { return }
        pending[kind]?.cancel()
        pending[kind] = Task { [weak self, debounce] in
            guard (try? await Task.sleep(for: debounce)) != nil else { return }   // superseded
            await self?.sync(kind, items: items())
        }
    }

    /// Upload if the contents changed, or if the last upload is old enough that the bucket's
    /// expiry rule would otherwise take the link down while the user still thinks it's live.
    /// Failures are silent and retried on the next change or foreground: a living link that is a
    /// few minutes stale is the expected failure mode, not an error to interrupt anyone with.
    func sync(_ kind: ShareList.Kind, items: [ShareList.Item]) async {
        guard let link = links[kind],
              let plaintext = try? ShareList.encodeRaw(ShareList.Payload(k: kind, i: items)) else { return }
        let digest = LiveShare.digest(plaintext)
        if link.uploadedDigest == digest, let at = link.uploadedAt,
           now().timeIntervalSince(at) < LiveShare.refreshAfter { return }
        guard let updated = try? await upload(link, plaintext: plaintext, digest: digest),
              links[kind]?.id == link.id else { return }   // stopped or replaced meanwhile
        save(updated)
    }

    private func upload(_ link: LiveShare.Link, items: [ShareList.Item]) async throws -> LiveShare.Link {
        let plaintext = try ShareList.encodeRaw(ShareList.Payload(k: link.kind, i: items))
        return try await upload(link, plaintext: plaintext, digest: LiveShare.digest(plaintext))
    }

    private func upload(_ link: LiveShare.Link, plaintext: Data, digest: String) async throws -> LiveShare.Link {
        try await transport.upload(try LiveShare.seal(plaintext, for: link), for: link)
        var updated = link
        updated.uploadedAt = now()
        updated.uploadedDigest = digest
        return updated
    }
}
