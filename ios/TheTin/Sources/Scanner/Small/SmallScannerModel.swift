import Foundation
import Observation

/// Owns the small scanner being tried out in 1.0.9's test builds: whether this tester has it on, its
/// download, and the running models. Today's scanner is the default and nobody else ever gets here:
/// the switch lives in Settings → Testing, which the App Store build never shows, and the choice is
/// ignored unless that section is visible (`isInUse`).
@MainActor @Observable
final class SmallScannerModel {
    enum Phase: Equatable {
        case off
        case downloading(FingerprintDownloadProgress)
        /// Turning the download into what this phone runs, or opening it again after a launch.
        case preparing
        case ready
        case failed(String)
    }

    static let choiceKey = "testing.scanner"

    private(set) var phase: Phase = .off
    private(set) var isTester = false
    private(set) var choice: ScannerKind
    private(set) var reader: SmallCardLooking?
    private(set) var installedVersion: Int?
    private(set) var downloadBytes: Int?
    /// Whether this phone gives the training code's answer for the test picture in the download.
    private(set) var check: SmallScannerCheck.Outcome?
    /// How long answers took since the app was opened, by scanner.
    private(set) var times: [ScannerKind: [Double]] = [:]

    private let updater: SmallScannerUpdater
    private let open: @Sendable () throws -> (reader: SmallCardLooking, check: SmallScannerCheck.Outcome?)
    private let testerNow: () async -> Bool
    private let isExpensive: () -> Bool
    private let defaults: UserDefaults
    private var work: Task<Void, Never>?
    /// The latest start's number, so one that was stopped can't tidy up after the next.
    private var round = 0

    init(updater: SmallScannerUpdater,
         open: @escaping @Sendable () throws -> (reader: SmallCardLooking, check: SmallScannerCheck.Outcome?),
         testerNow: @escaping () async -> Bool, isExpensive: @escaping () -> Bool = { false },
         defaults: UserDefaults = .standard) {
        self.updater = updater; self.open = open; self.testerNow = testerNow
        self.isExpensive = isExpensive; self.defaults = defaults
        choice = ScannerKind(rawValue: defaults.string(forKey: Self.choiceKey) ?? "") ?? .standard
    }

    static func live(remote: FingerprintRemote, network: NetworkMonitor) -> SmallScannerModel {
        let paths = SmallScannerPaths.default()
        return SmallScannerModel(
            updater: SmallScannerUpdater(remote: remote, paths: paths, probe: { _ = try SmallCardReader(folder: $0) }),
            open: {
                let reader = try SmallCardReader(folder: paths.installedURL)
                return (reader, SmallScannerCheck.run(reader: reader, folder: paths.installedURL))
            },
            testerNow: { await TestingTools.isVisibleNow() },
            isExpensive: { network.isExpensive })
    }

    /// The small scanner is the one that should be looking.
    var isInUse: Bool { isTester && choice == .small }

    /// Re-reads whether this is a tester and, when the small scanner is on, gets it going. Cheap to
    /// call again: the Scan tab and Settings both do on arrival.
    func refresh() async {
        isTester = await testerNow()
        if isInUse { start() } else { stop() }
    }

    func choose(_ kind: ScannerKind) {
        guard kind != choice else { return }
        choice = kind
        defaults.set(kind.rawValue, forKey: Self.choiceKey)
        if isInUse { start() } else { stop() }
    }

    func retry() { if isInUse { start() } }

    /// Frees the space and goes back to today's scanner.
    func delete() {
        choose(.standard)
        stop()
        reader = nil; installedVersion = nil; check = nil
        updater.delete()
    }

    func record(_ reading: ScanReading) { times[reading.scanner, default: []].append(reading.scanSeconds) }

    /// "0.4 s over 12 cards": the middle one, so a single card held badly doesn't decide it.
    func timeSummary(_ kind: ScannerKind) -> String {
        guard let all = times[kind]?.sorted(), !all.isEmpty else { return "No cards yet" }
        return String(format: "%.1f s over %d %@", all[all.count / 2], all.count, all.count == 1 ? "card" : "cards")
    }

    /// Tests wait on this.
    func settled() async { await work?.value }

    // MARK: Getting it ready

    private func start() {
        guard work == nil else { return }
        round += 1
        let mine = round, stopped = stopping
        work = Task { [weak self] in
            // Two at once would write the same files: let the one that was stopped finish first.
            await stopped?.value
            await self?.run()
            if let self, self.round == mine { self.work = nil }
        }
    }

    private func stop() {
        if let work { work.cancel(); stopping = work }
        work = nil
        phase = .off
    }
    private var stopping: Task<Void, Never>?

    private func run() async {
        if reader == nil, updater.installed() != nil {
            phase = .preparing
            await openInstalled()
        }
        if Task.isCancelled { return }
        if reader != nil { phase = .ready }
        do {
            let manifest = try await updater.published()
            try Task.checkCancellation()
            guard reader == nil || manifest.version != installedVersion else { return }
            // One that already works is only replaced over Wi-Fi, and keeps working meanwhile.
            if reader != nil, isExpensive() { return }
            if reader == nil {
                phase = .downloading(FingerprintDownloadProgress(bytesDone: 0, totalBytes: manifest.totalBytes))
            }
            try await updater.install(manifest) { [weak self] progress in
                guard let self, case .downloading(let now) = self.phase,
                      progress.bytesDone > now.bytesDone else { return }
                self.phase = .downloading(progress)
            }
            try Task.checkCancellation()
            if reader == nil { phase = .preparing }
            await openInstalled()
            try Task.checkCancellation()
            phase = reader == nil ? .failed("The small scanner didn't start.") : .ready
        } catch {
            if Task.isCancelled || reader != nil { return }
            phase = .failed(Self.message(for: error))
        }
    }

    /// Off the main thread: opening the models can take seconds the first time.
    private func openInstalled() async {
        let open = self.open
        let opened = await Task.detached(priority: .userInitiated) { try? open() }.value
        guard !Task.isCancelled, let opened else { return }
        reader = opened.reader
        check = opened.check
        installedVersion = updater.installed()?.version
        downloadBytes = updater.installed()?.downloadBytes
    }

    private static func message(for error: Error) -> String {
        switch error {
        case SmallScannerError.needsNewerApp: return "The small scanner needs a newer test build."
        case SmallScannerError.unusable: return "The small scanner downloaded but doesn't run on this phone."
        case CatalogError.httpStatus(404): return "The small scanner isn't on the server yet."
        default: return "The small scanner didn't download. Check your connection and try again."
        }
    }
}
