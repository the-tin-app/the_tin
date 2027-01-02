import CoreML
import CryptoKit
import Foundation

/// Where the small scanner lives on the phone. Its own folder, so deleting it can never touch
/// today's pack and deleting today's pack can never touch it.
struct SmallScannerPaths {
    let directory: URL
    var installedURL: URL { directory.appendingPathComponent("installed", isDirectory: true) }
    var incomingURL: URL { directory.appendingPathComponent("incoming", isDirectory: true) }
    var stateURL: URL { directory.appendingPathComponent("state.json") }

    static func `default`() -> SmallScannerPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SmallScannerPaths(directory: base.appendingPathComponent("SmallScanner", isDirectory: true))
    }
}

enum SmallScannerError: Error, Equatable {
    /// Published for a recipe this app doesn't know.
    case needsNewerApp
    case badManifest
    case checksumMismatch(String)
    /// The files arrived whole but don't make a working scanner.
    case unusable(String)
}

/// Fetches, checks and installs the small scanner. Nothing is switched over until every file matches
/// its checksum, the models have been prepared for this phone and the result has opened.
final class SmallScannerUpdater {
    struct State: Codable, Equatable {
        var version: Int
        var format: Int
        /// What was downloaded, which is not what it takes up once the models are prepared.
        var downloadBytes: Int
    }

    private let remote: FingerprintRemote
    private let paths: SmallScannerPaths
    /// Core ML's own step: turns a downloaded model into the form this phone runs. Injected so tests
    /// can install without a model.
    private let compile: (URL) async throws -> URL
    /// Opens what was just put together, and throws if it isn't a working scanner.
    private let probe: (URL) throws -> Void
    private let fm = FileManager.default

    init(remote: FingerprintRemote, paths: SmallScannerPaths,
         compile: @escaping (URL) async throws -> URL = { try await MLModel.compileModel(at: $0) },
         probe: @escaping (URL) throws -> Void) {
        self.remote = remote; self.paths = paths
        self.compile = compile; self.probe = probe
    }

    func installed() -> State? {
        guard let data = try? Data(contentsOf: paths.stateURL),
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.format == SmallScannerManifest.supportedFormat,
              fm.fileExists(atPath: paths.installedURL.path) else { return nil }
        return state
    }

    func published() async throws -> SmallScannerManifest {
        let data = try await remote.fetchData(path: SmallScannerManifest.path)
        let manifest = try JSONDecoder().decode(SmallScannerManifest.self, from: data)
        guard manifest.format == SmallScannerManifest.supportedFormat else { throw SmallScannerError.needsNewerApp }
        guard !manifest.files.isEmpty,
              Set(manifest.files.map(\.name)).count == manifest.files.count,
              manifest.files.allSatisfy({ SmallScannerManifest.isSafeName($0.name) && $0.bytes >= 0
                  && $0.path.hasPrefix("fingerprint/small/") }) else { throw SmallScannerError.badManifest }
        return manifest
    }

    /// Downloads what is missing and installs it. Returns the version in place afterwards.
    @discardableResult
    func install(_ manifest: SmallScannerManifest,
                 onProgress: (@MainActor @Sendable (FingerprintDownloadProgress) -> Void)? = nil) async throws -> Int {
        if let have = installed(), have.version == manifest.version { return have.version }
        let total = manifest.totalBytes
        let report: @Sendable (Int) -> Void = { done in
            guard let onProgress else { return }
            let p = FingerprintDownloadProgress(bytesDone: min(done, total), totalBytes: total)
            Task { @MainActor in onProgress(p) }
        }
        try fm.createDirectory(at: paths.incomingURL, withIntermediateDirectories: true)
        // Files left by an interrupted download stay if this manifest still wants them as they are;
        // anything else in the folder goes, so an old version's file can't end up in the new one.
        let wanted = Set(manifest.files.map(\.name))
        for name in filesPresent(in: paths.incomingURL) where !wanted.contains(name) {
            try? fm.removeItem(at: paths.incomingURL.appendingPathComponent(name))
        }

        var done = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let url = paths.incomingURL.appendingPathComponent(file.name)
            if let have = try? Data(contentsOf: url), Self.sha256(have) == file.sha256.lowercased() {
                done += file.bytes; report(done); continue
            }
            let base = done
            let data = try await remote.fetchData(path: file.path) { report(base + $0) }
            guard data.count == file.bytes, Self.sha256(data) == file.sha256.lowercased() else {
                throw SmallScannerError.checksumMismatch(file.name)
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            done += file.bytes; report(done)
        }

        try await prepareModels(in: paths.incomingURL, files: manifest.files)
        do { try probe(paths.incomingURL) } catch {
            // Whole files that don't work would fail the same way again: start clean next time.
            try? fm.removeItem(at: paths.incomingURL)
            throw SmallScannerError.unusable(String(describing: error))
        }
        try? fm.removeItem(at: paths.installedURL)
        try fm.moveItem(at: paths.incomingURL, to: paths.installedURL)
        try JSONEncoder().encode(State(version: manifest.version, format: manifest.format, downloadBytes: total))
            .write(to: paths.stateURL, options: .atomic)
        // It can always be downloaded again, so it has no place in the phone's iCloud backup.
        var folder = paths.directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return manifest.version
    }

    func delete() { try? fm.removeItem(at: paths.directory) }

    /// Replaces each `x.mlpackage` with the `x.mlmodelc` this phone runs.
    private func prepareModels(in folder: URL, files: [SmallScannerManifest.File]) async throws {
        let packages = Set(files.compactMap { file -> String? in
            guard let top = file.name.split(separator: "/").first, top.hasSuffix(".mlpackage") else { return nil }
            return String(top)
        })
        for package in packages.sorted() {
            try Task.checkCancellation()
            let compiled = try await compile(folder.appendingPathComponent(package))
            let target = folder.appendingPathComponent(
                String(package.dropLast(".mlpackage".count)) + ".mlmodelc", isDirectory: true)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: compiled, to: target)
        }
        // After the last one, so a stop halfway keeps the downloaded files for the next try.
        for package in packages { try? fm.removeItem(at: folder.appendingPathComponent(package)) }
    }

    /// Names of the plain files under `folder`, relative to it.
    private func filesPresent(in folder: URL) -> [String] {
        guard let walk = fm.enumerator(atPath: folder.path) else { return [] }
        return walk.compactMap { entry in
            guard let name = entry as? String else { return nil }
            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDirectory)
            return isDirectory.boolValue ? nil : name
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
