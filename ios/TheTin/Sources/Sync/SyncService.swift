import CryptoKit
import Foundation
import Observation

/// `/sync/<space>` on the tin-backup Worker (`workers/tin-backup/src/sync.ts`).
struct WorkerSyncTransport: SyncTransport {
    var keys: SyncCrypto.Keys
    var baseURL: URL = AppConfig.backupBaseURL
    var http: HTTPClient = URLSessionHTTPClient()
    var appCheckToken: @Sendable (Bool) async -> String? = { await StorageAuth.appCheckToken(forcingRefresh: $0) }

    private func request(_ name: String?, method: String) -> URLRequest {
        var url = baseURL.appendingPathComponent("sync").appendingPathComponent(keys.space)
        if let name { url = url.appendingPathComponent("o").appendingPathComponent(name) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(keys.auth, forHTTPHeaderField: "X-Sync-Auth")
        return req
    }

    private func check(_ res: HTTPURLResponse) throws {
        switch res.statusCode {
        case 200..<300: return
        case 404: throw SyncTransportError.notFound
        case 409: throw SyncTransportError.exists
        case 507: throw SyncTransportError.quotaExceeded
        default: throw SyncTransportError.status(res.statusCode)
        }
    }

    private struct Listing: Decodable { var objects: [SyncRemoteObject] }

    func list() async throws -> [SyncRemoteObject] {
        let (data, res) = try await http.send(request(nil, method: "GET"))
        if res.statusCode == 404 { return [] }   // nothing written to this space yet
        try check(res)
        return try JSONDecoder().decode(Listing.self, from: data).objects
    }

    func get(_ name: String) async throws -> Data {
        let (data, res) = try await http.send(request(name, method: "GET"))
        try check(res)
        return data
    }

    func put(_ name: String, _ blob: Data) async throws {
        // Same retry-once-on-401 shape as the share transport: an App Check token can be stale.
        for refresh in [false, true] {
            guard let token = await appCheckToken(refresh) else { throw SyncTransportError.noAppCheck }
            var req = request(name, method: "PUT")
            req.setValue(token, forHTTPHeaderField: "X-Firebase-AppCheck")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = blob
            let (_, res) = try await http.send(req)
            if res.statusCode == 401 && !refresh { continue }
            return try check(res)
        }
    }

    func delete(_ name: String) async throws {
        let (_, res) = try await http.send(request(name, method: "DELETE"))
        if res.statusCode == 404 { return }
        try check(res)
    }

    func deleteSpace() async throws {
        let (_, res) = try await http.send(request(nil, method: "DELETE"))
        if res.statusCode == 404 { return }
        try check(res)
    }
}

/// Where the root key lives. The real one is a **synchronizable** Keychain item, so iCloud
/// Keychain carries it to the person's other Apple devices (SYNC.md, "Keys"); the recovery code
/// covers everything else, including the move to Android.
protocol SyncKeyStore {
    func load() -> Data?
    func save(_ root: Data)
    func clear()
}

struct KeychainSyncKeyStore: SyncKeyStore {
    var service = "ai.reyes.thetin.sync"
    var account = "root"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kCFBooleanTrue!]
    }

    func load() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func save(_ root: Data) {
        clear()
        var attrs = query
        attrs[kSecValueData as String] = root
        // AfterFirstUnlock: a background refresh must be able to sync. Not ThisDeviceOnly, by design.
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    func clear() { SecItemDelete(query as CFDictionary) }
}

final class InMemorySyncKeyStore: SyncKeyStore {
    var root: Data?
    init(_ root: Data? = nil) { self.root = root }
    func load() -> Data? { root }
    func save(_ root: Data) { self.root = root }
    func clear() { root = nil }
}

/// Encrypted sync, as the app sees it: off, or on with a key. Owns enable / join / turn off,
/// debounced runs after edits, and the status Settings shows.
///
/// **Off by default and not reachable from release UI** until the bucket exists
/// (`SyncFeature.available`): the Worker answers 503 without it.
@MainActor @Observable
final class SyncService {
    enum Status: Equatable {
        case off
        case idle(lastSynced: Date?)
        case syncing
        case failed(String)
    }

    private(set) var status: Status = .off
    /// Whether this device syncs: it holds a key, and sync wasn't turned off here. Stored, not read from the keychain on demand, so
    /// SwiftUI sees it change: as a computed keychain read, Settings never redrew after "Turn On
    /// Sync" and kept offering it, and a second tap would have replaced the key behind the
    /// recovery code just shown (TestFlight 57). Set wherever the key is saved or cleared.
    private(set) var isOn = false

    private let keyStore: SyncKeyStore
    private let makeLocal: () -> SyncLocal
    private let makeTransport: (SyncCrypto.Keys) -> SyncTransport
    private let stateURL: URL
    private let debounce: Duration
    private let now: () -> Date
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var running = false

    init(keyStore: SyncKeyStore = KeychainSyncKeyStore(),
         local: @escaping () -> SyncLocal,
         transport: @escaping (SyncCrypto.Keys) -> SyncTransport = { WorkerSyncTransport(keys: $0) },
         stateURL: URL = SyncService.defaultStateURL,
         debounce: Duration = .seconds(30),
         now: @escaping () -> Date = { Date() }) {
        self.keyStore = keyStore; self.makeLocal = local; self.makeTransport = transport
        self.stateURL = stateURL; self.debounce = debounce; self.now = now
        if keyStore.load() != nil, !isOffHere { isOn = true; status = .idle(lastSynced: nil) }
    }

    /// Sync was turned off on THIS device while the key stayed for the others. An empty file beside
    /// the sync state. It can't live in the keychain: the key there is one item, shared by every
    /// device on the person's Apple account, so removing it here removed it everywhere.
    private var offMarker: URL { stateURL.appendingPathExtension("off") }
    private var isOffHere: Bool { FileManager.default.fileExists(atPath: offMarker.path) }
    private func markOffHere() throws {
        try FileManager.default.createDirectory(at: offMarker.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data().write(to: offMarker, options: .atomic)
    }

    nonisolated static var defaultStateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sync", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    // MARK: Turning it on and off

    /// Start a new sync space for this tin. Returns the recovery code, which the caller must show
    /// exactly once and the person must keep: SYNC.md's guarantee means nobody can recover it.
    ///
    /// Already on: returns the existing code and changes nothing. A new key would silently orphan
    /// the recovery code the person already wrote down. Turned off on this device earlier: picks up
    /// the key the other devices still use, and this tin is merged back in, as in `join`.
    func enable() -> String {
        if let existing = keyStore.load() {
            if !isOn { resetState(); status = .idle(lastSynced: nil) }
            clearOffHere()
            isOn = true
            return RecoveryCode.encode(root: existing)
        }
        clearOffHere()
        let root = SyncCrypto.newRootKey()
        keyStore.save(root)
        isOn = true
        resetState()
        status = .idle(lastSynced: nil)
        return RecoveryCode.encode(root: root)
    }

    /// Join an existing space from its recovery code. Local data is merged in, not replaced.
    /// false = the code didn't decode (typo or checksum), and nothing changed.
    func join(code: String) -> Bool {
        guard let root = RecoveryCode.decode(code) else { return false }
        // The key this device's Apple account already holds needs no second copy, and saving is a
        // delete and an add that every other device would see.
        if keyStore.load() != root { keyStore.save(root) }
        clearOffHere()
        isOn = true
        resetState()
        status = .idle(lastSynced: nil)
        return true
    }

    /// The recovery code again, for a device that already holds the key. Whether this should be
    /// shown after setup at all is an open product question (SYNC.md "Still open" 1).
    func recoveryCode() -> String? { keyStore.load().map { RecoveryCode.encode(root: $0) } }

    /// Stop syncing on this device. The key stays in the keychain, because the other devices sync
    /// with that same item. With `deleteCloudData`, wipes the space on the server and the key,
    /// which stops sync for EVERY device using it, and is the in-app GDPR deletion path.
    func turnOff(deleteCloudData: Bool) async throws {
        pending?.cancel()
        if deleteCloudData {
            if let root = keyStore.load() {
                try await makeTransport(SyncCrypto.derive(root: root)).deleteSpace()
            }
            keyStore.clear()
            clearOffHere()
        } else {
            // First, and allowed to fail: without the marker this device would start syncing again
            // at the next launch.
            try markOffHere()
        }
        isOn = false
        resetState()
        engine = nil
        status = .off
    }

    private func clearOffHere() { try? FileManager.default.removeItem(at: offMarker) }

    private func resetState() {
        engine = nil
        try? FileManager.default.removeItem(at: stateURL)
    }

    // MARK: Running

    @ObservationIgnored private var streamTasks: [Task<Void, Never>] = []

    /// Run after edits: subscribe to the repositories and coalesce every mutation into `changed()`.
    /// Each stream's first emission (the current state on subscribe) is skipped, as in
    /// `BackupService.start`. Goals have no stream; the caller chains `SetGoalsModel.onChange`.
    func observe(collection: CollectionRepository, wants: WantsRepository, uid: String) {
        guard streamTasks.isEmpty else { return }
        func watch<T>(_ stream: @escaping () -> AsyncStream<T>) -> Task<Void, Never> {
            Task { [weak self] in
                var first = true
                for await _ in stream() {
                    if first { first = false; continue }
                    self?.changed()
                }
            }
        }
        streamTasks = [watch(collection.groupsStream), watch(collection.entriesStream),
                       watch(collection.sealedStream), watch(collection.placesStream),
                       watch { wants.stream(uid: uid) }]
    }

    /// Something changed. Coalesced: a burst of edits is one run `debounce` after the last.
    func changed() {
        guard isOn else { return }
        pending?.cancel()
        pending = Task { [weak self, debounce] in
            guard (try? await Task.sleep(for: debounce)) != nil else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard isOn, !running, let root = keyStore.load() else { return }
        running = true
        defer { running = false }
        status = .syncing
        let engine = self.engine ?? makeEngine(root: root)
        self.engine = engine
        do {
            try await engine.run()
            // Turned off while it ran: this run's state and result belong to a sync that's over.
            guard self.engine === engine else { return resetState() }
            status = .idle(lastSynced: now())
        } catch {
            guard self.engine === engine else { return resetState() }
            status = .failed(Self.describe(error))
        }
    }

    private func makeEngine(root: Data) -> SyncEngine {
        let keys = SyncCrypto.derive(root: root)
        let url = stateURL
        let state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) }
            ?? SyncState.fresh()
        return SyncEngine(state: state, keys: keys, transport: makeTransport(keys), local: makeLocal(),
                          persist: { state in
                              try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                                       withIntermediateDirectories: true)
                              try? JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                          })
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SyncTransportError.quotaExceeded: return "Your synced tin is over the storage limit."
        case SyncTransportError.noAppCheck: return "Couldn't verify this app. Try again later."
        case SyncTransportError.status(503): return "Sync isn't available yet."
        case SyncTransportError.status(403): return "This device's sync key was replaced. Turn sync off and join again."
        case is SyncCrypto.SyncCryptoError, is CryptoKitError: return "Some synced data couldn't be decrypted."
        default: return "Couldn't reach the sync server. It will try again."
        }
    }
}

/// The switch for showing sync in Settings. Off until Tomas creates the `tin-sync` bucket and
/// binds it (ALERTS.md / SYNC.md); until then every request would get 503.
enum SyncFeature {
    static var available: Bool {
        true
    }
}
