import CoreImage
import CoreVideo
import Foundation
import os

/// The small scanner behind the same interface as today's `ScanPipeline`: a picture in, what the
/// viewfinder should say and do out.
actor SmallScanPipeline: ScanEngine {
    nonisolated var kind: ScannerKind { .small }
    private static let log = Logger(subsystem: "ai.reyes.thetin", category: "scan")

    private let reader: SmallCardLooking
    private let session: SmallScanSession
    private var watch = ScanStopwatch()
    private var frames = 0
    private var plate: Data?
    private var unread: CanonicalFrame?
    private let editorContext = CIContext()
    /// Once a card has been answered for, the only question left is whether it has gone. Looking at
    /// every third picture is enough for that and lets the phone rest.
    static let restingStride = 3

    /// `twins` gives the ids printed with the same picture as a card. `catalog` is every card this
    /// phone can show; nil when that isn't known. One it can't show is never named.
    init(reader: SmallCardLooking, config: SmallLockConfig = SmallLockConfig(), catalog: Set<String>? = nil,
         twins: @escaping (String) -> Set<String> = { _ in [] }) {
        self.reader = reader
        let ids = reader.ids
        let row = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        rowOf = row
        // Asked for each look's winner, and the winner rarely changes: remember the answers.
        var known: [Int: [Int]] = [:]
        let hidden = catalog.map { have in Set(ids.indices.filter { !have.contains(ids[$0]) }) } ?? []
        session = SmallScanSession(config: config, hidden: hidden) { r in
            if let have = known[r] { return have }
            let same = twins(ids[r]).compactMap { row[$0] }.sorted()
            known[r] = same
            return same
        }
    }
    private let rowOf: [String: Int]

    func process(_ pb: CVPixelBuffer) -> FrameOutcome {
        let start = ContinuousClock.now
        var out = examine(pb)
        watch.note(&out, start: start, end: ContinuousClock.now, latched: session.isAnswered)
        if let seconds = out.scanSeconds {
            Self.log.info("small scanner answered in \(seconds, format: .fixed(precision: 2)) s")
        }
        return out
    }

    private func examine(_ pb: CVPixelBuffer) -> FrameOutcome {
        frames += 1
        if session.isResting, frames % Self.restingStride != 0 {
            return outcome(coverage: 0, noCard: false, event: nil)
        }
        let look: SmallLook
        do { look = try reader.look(pb) } catch {
            Self.log.error("small scanner look failed: \(String(describing: error))")
            return outcome(coverage: 0, noCard: false, event: .guide(bestGuess: nil))
        }
        guard look.presence >= SmallScannerFormat.presenceFloor else {
            _ = session.ingestEmpty()
            return outcome(coverage: 0, noCard: true, event: nil)
        }
        guard let scores = look.scores, let corners = look.corners else {
            // There is a card, but not one whose edges make sense yet.
            return outcome(coverage: 0, noCard: false, event: .guide(bestGuess: nil))
        }
        let event: ScanEvent
        switch session.ingest(scores) {
        case .idle: event = .idle
        case .guide(let r): event = .guide(bestGuess: r.map { reader.ids[$0] })
        case .ambiguous(let rows):
            plate = nil
            keepUnread()
            event = .ambiguous(rows.map { reader.ids[$0] })
        case .lock(let r):
            plate = editorPicture(pb, corners)
            keepUnread()
            event = .lock(cardId: reader.ids[r])
        }
        return outcome(coverage: 1, noCard: false, event: event)
    }

    private func outcome(coverage: Double, noCard: Bool, event: ScanEvent?) -> FrameOutcome {
        FrameOutcome(coverage: coverage, noCard: noCard, event: event,
                     confirmations: session.confirmations, confirmationsNeeded: session.confirmationsNeeded)
    }

    /// The same picture a lock makes in today's scanner. Core Image counts from the bottom.
    private func editorPicture(_ pb: CVPixelBuffer, _ c: [CGPoint]) -> Data? {
        let h = CGFloat(CVPixelBufferGetHeight(pb))
        func up(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: h - p.y) }
        let quad = CardQuad(topLeft: up(c[0]), topRight: up(c[1]), bottomLeft: up(c[3]), bottomRight: up(c[2]))
        return EditorPlate.jpeg(pixelBuffer: pb, quad: quad, degrees: 0, context: editorContext)
    }

    private func keepUnread() {
        let w = SmallScannerFormat.cardWidth, h = SmallScannerFormat.cardHeight
        unread = reader.lastCard().map {
            CanonicalFrame(pixels: $0, width: w, height: h, bytesPerRow: w * 4, focus: 0, glareCoverage: 0,
                           quadConfidence: 1, skew: 0, quad: nil, degrees: 0)
        }
    }

    func currentPlate() -> Data? { plate }
    func currentFields() -> OcrFields? { nil }
    func unreadPlate() -> CanonicalFrame? { unread }

    func acknowledgeChoice(cardId: String) { session.acknowledge(rowOf[cardId]); forget() }
    func dismissChooser() { session.dismissChooser(); forget() }
    func reset() { session.reset(); forget() }
    func reject(cardId: String) { session.reject(rowOf[cardId]); forget() }

    private func forget() { plate = nil; unread = nil; watch.reset() }
}
