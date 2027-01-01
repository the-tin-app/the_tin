import Foundation
import CryptoKit
import Gzip

struct CatalogPaths {
    let directory: URL
    var databaseURL: URL { directory.appendingPathComponent("catalog.sqlite") }
    var stateURL: URL { directory.appendingPathComponent("catalog-state.json") }

    static func `default`() -> CatalogPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CatalogPaths(directory: base.appendingPathComponent("Catalog", isDirectory: true))
    }
}

struct CatalogState: Codable, Equatable {
    var version: Int
    var priceAsOf: String?
    /// Community-funding snapshot, refreshed independently of `version` (see `ensureLatest`).
    var funding: FundingSnapshot? = nil
    /// Listed sponsors, refreshed on the same independent cadence as `funding`. Cached here so the
    /// Supporters screen still renders the last-known list offline.
    var supporters: [Supporter]? = nil
    /// Which tier is installed. Part of the install identity so a same-version tier switch still
    /// re-downloads. Nil for catalogs installed before tiering (compares equal to a nil manifest tier).
    var tier: String? = nil
}

enum CatalogUpdateOutcome: Equatable {
    case installed(version: Int)
    case alreadyCurrent(version: Int)
}

/// Download flow per handoff §3.1: manifest → version compare → download,
/// verify sha256 of the GZIPPED bytes, gunzip, sanity-probe, swap in atomically.
final class CatalogUpdater {
    let remote: CatalogRemote   // non-private: the Task 5 delta extension uses it
    private let paths: CatalogPaths
    private let fm = FileManager.default

    init(remote: CatalogRemote, paths: CatalogPaths) {
        self.remote = remote
        self.paths = paths
    }

    func installedState() -> CatalogState? {
        guard let data = try? Data(contentsOf: paths.stateURL) else { return nil }
        return try? JSONDecoder().decode(CatalogState.self, from: data)
    }

    func saveState(_ state: CatalogState) throws {
        try fm.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: paths.stateURL, options: .atomic)
    }

    /// `onProgress` fires only when a newer artifact will actually be fetched — never on the
    /// cheap already-current manifest check — so UI can show a download toast without flashing.
    /// Reports 0 as the download starts, then byte-accurate fractions against the manifest's
    /// published `sizeBytes`. Late main-actor hops can arrive out of order; the consumer keeps
    /// the value monotonic.
    ///
    /// `desiredTier` is the tier the user chose in Settings. A manifest tier that matches
    /// NEITHER the installed tier NOR the desired one means whichever remote answered wasn't
    /// actually asked for the right tier — a legacy pre-tiering manifest, or a remote whose
    /// captured `tier` went stale after a switch (see `AppModel.setTier`, which now rebuilds
    /// BOTH the NAS and R2 remotes for exactly this reason). Installing it anyway would silently
    /// downgrade a richer catalog (empty price history, missing grade columns), so it's ignored
    /// while a healthy catalog is on disk. 2026-07-18: a NAS timeout during the nightly publish
    /// window let a background refresh replace average-v14 with casual-v14 exactly this way.
    /// `onSize` is told how big the full catalog is just before it starts to download. Nothing is
    /// said for a handful of nightly changes, which are too small to be worth a number.
    func ensureLatest(desiredTier: String = AppConfig.catalogTier,
                      onSize: (@MainActor @Sendable (Int) -> Void)? = nil,
                      onProgress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws -> CatalogUpdateOutcome {
        let manifest = try await remote.fetchManifest()
        if let state = installedState(), fm.fileExists(atPath: paths.databaseURL.path) {
            let current = state.version >= manifest.version && state.tier == manifest.tier
            let unwantedTier = manifest.tier != state.tier && manifest.tier != desiredTier
            if current || unwantedTier {
                // Funding and the supporters list refresh far more often than the catalog version
                // does, so refresh them here even though no download is needed — preserving
                // version/priceAsOf.
                var updated = state
                if let manifestFunding = manifest.funding { updated.funding = manifestFunding }
                if let manifestSupporters = manifest.supporters { updated.supporters = manifestSupporters }
                if updated != state { try saveState(updated) }
                return .alreadyCurrent(version: state.version)
            }
        }

        // Tonight's changes instead of the whole catalog, when the installed copy is one the server
        // can bridge from. Anything wrong with them costs only the attempt: the full file follows.
        if let state = installedState(), state.tier == manifest.tier,
           fm.fileExists(atPath: paths.databaseURL.path),
           let chain = CatalogDelta.chain(manifest.deltas ?? [], from: state.version, to: manifest.version,
                                          fullSize: manifest.sizeBytes) {
            do {
                try await installDeltas(chain, manifest: manifest, onProgress: onProgress)
                return .installed(version: manifest.version)
            } catch let e where e is CancellationError || e is URLError {
                // This source stopped answering (or iOS stopped us). The full file from the same
                // place is a worse bet than the backup, which has the same deltas.
                throw e
            } catch {
                await CatalogActivity.record("changes only failed (\(String(String(describing: error).prefix(80)))), downloading everything")
            }
        }

        await onSize?(manifest.sizeBytes)
        await onProgress?(0)
        let gz: Data
        if let onProgress {
            let expected = max(manifest.sizeBytes, 1)
            gz = try await remote.fetchData(path: manifest.path) { received in
                let fraction = min(Double(received) / Double(expected), 1)
                Task { @MainActor in onProgress(fraction) }
            }
        } else {
            gz = try await remote.fetchData(path: manifest.path)
        }
        let digest = SHA256.hash(data: gz).map { String(format: "%02x", $0) }.joined()
        guard digest == manifest.sha256.lowercased() else { throw CatalogError.checksumMismatch }

        let sqlite: Data
        do { sqlite = try gz.gunzipped() } catch { throw CatalogError.corruptArtifact }

        try fm.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        let incoming = paths.directory.appendingPathComponent("catalog-incoming.sqlite")
        try sqlite.write(to: incoming, options: .atomic)

        try install(incoming, manifest: manifest)
        return .installed(version: manifest.version)
    }

    /// Download every link of `chain`, apply them in order to a COPY of the installed catalog, and
    /// swap the copy in. The live file is only read, so a kill at any point leaves it as it was.
    private func installDeltas(_ chain: [CatalogDelta], manifest: CatalogManifest,
                               onProgress: (@MainActor @Sendable (Double) -> Void)?) async throws {
        await onProgress?(0)
        let total = max(chain.reduce(0) { $0 + $1.sizeBytes }, 1)
        let incoming = paths.directory.appendingPathComponent("catalog-incoming.sqlite")
        let work = paths.directory.appendingPathComponent("deltas", isDirectory: true)
        try? fm.removeItem(at: work) // left by a kill mid-update
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var files: [URL] = []
        var before = 0
        for link in chain {
            let done = before
            let gz: Data
            if let onProgress {
                gz = try await remote.fetchData(path: link.path) { received in
                    let fraction = min(Double(done + received) / Double(total), 1)
                    Task { @MainActor in onProgress(fraction) }
                }
            } else {
                gz = try await remote.fetchData(path: link.path)
            }
            before += link.sizeBytes
            let digest = SHA256.hash(data: gz).map { String(format: "%02x", $0) }.joined()
            guard digest == link.sha256.lowercased() else { throw CatalogError.checksumMismatch }
            let file = work.appendingPathComponent("\(link.from)-\(link.to).sqlite")
            do { try gz.gunzipped().write(to: file) } catch { throw CatalogError.corruptArtifact }
            files.append(file)
        }

        for suffix in ["", "-wal", "-shm"] {
            try? fm.removeItem(at: URL(fileURLWithPath: incoming.path + suffix))
        }
        do {
            // APFS clones, so no bytes move. The log goes along because the open pool always holds a
            // non-empty one (GRDB writes to it on opening) and SQLite folds it in on first open.
            try fm.copyItem(at: paths.databaseURL, to: incoming)
            let wal = paths.databaseURL.path + "-wal"
            if fm.fileExists(atPath: wal) { try fm.copyItem(atPath: wal, toPath: incoming.path + "-wal") }
            try CatalogDelta.apply(files, to: incoming.path)
        } catch {
            for suffix in ["", "-wal", "-shm"] {
                try? fm.removeItem(at: URL(fileURLWithPath: incoming.path + suffix))
            }
            throw error
        }
        try install(incoming, manifest: manifest)
    }

    /// Prove `incoming` opens and has cards, swap it in, and record what is now installed.
    private func install(_ incoming: URL, manifest: CatalogManifest) throws {
        // Sanity probe: opens (WAL sidecars need this writable dir) and has cards.
        do {
            let probe = try CatalogStore(path: incoming.path)
            defer { try? probe.close() }
            guard try probe.cardCount() > 0 else { throw CatalogError.corruptArtifact }
        } catch let e as CatalogError { throw e } catch { throw CatalogError.corruptArtifact }

        // Drop stale WAL sidecars of the target, then swap.
        for suffix in ["-wal", "-shm"] {
            try? fm.removeItem(at: URL(fileURLWithPath: paths.databaseURL.path + suffix))
        }
        if fm.fileExists(atPath: paths.databaseURL.path) {
            _ = try fm.replaceItemAt(paths.databaseURL, withItemAt: incoming)
        } else {
            try fm.moveItem(at: incoming, to: paths.databaseURL)
        }
        for suffix in ["-wal", "-shm"] {
            try? fm.removeItem(at: URL(fileURLWithPath: incoming.path + suffix))
        }

        try saveState(CatalogState(version: manifest.version, priceAsOf: nil,
                                   funding: manifest.funding ?? installedState()?.funding,
                                   supporters: manifest.supporters ?? installedState()?.supporters,
                                   tier: manifest.tier))
    }
}
