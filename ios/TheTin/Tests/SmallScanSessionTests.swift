import XCTest
@testable import TheTin

/// When the small scanner takes a card, and when it asks. Rows stand for cards.
final class SmallScanSessionTests: XCTestCase {
    private var config = SmallLockConfig(steadyLooks: 3, minScore: 1.1, minMargin: 0.15, askAfterLooks: 6, graceMisses: 4)

    /// Ten cards at 0.5, with the ones given on top.
    private func look(_ scores: [Int: Float]) -> [Float] { (0..<10).map { scores[$0] ?? 0.5 } }

    func testAClearCardIsTakenAfterThreeLooks() {
        let s = SmallScanSession(config: config)
        XCTAssertEqual(s.ingest(look([4: 1.5])), .guide(4))
        XCTAssertEqual(s.confirmations, 1)
        XCTAssertEqual(s.ingest(look([4: 1.4])), .guide(4))
        XCTAssertEqual(s.ingest(look([4: 1.5])), .lock(4))
        XCTAssertEqual(s.ingest(look([4: 1.5])), .idle, "the same card is not taken twice")
    }

    func testTwoCardsTooCloseToCallAreAsked() {
        let s = SmallScanSession(config: config)
        var events: [SmallScanSession.Event] = []
        for _ in 0..<6 { events.append(s.ingest(look([4: 1.4, 7: 1.35, 2: 0.9, 1: 0.8]))) }
        XCTAssertEqual(events.last, .ambiguous([4, 7, 2, 1]))
        XCTAssertFalse(events.contains(.lock(4)))
    }

    func testAPoorLikenessIsAskedHoweverFarAhead() {
        let s = SmallScanSession(config: config)
        var last = SmallScanSession.Event.idle
        for _ in 0..<6 { last = s.ingest(look([4: 1.0])) }
        guard case .ambiguous(let shown) = last else { return XCTFail("\(last)") }
        XCTAssertEqual(shown.first, 4)
        XCTAssertEqual(shown.count, 4)
    }

    /// Two printings with one picture: the scanner can't know which, whatever the score.
    func testAReprintOfTheSamePictureIsAlwaysAsked() {
        let s = SmallScanSession(config: config, twins: { $0 == 4 ? [9] : [] })
        _ = s.ingest(look([4: 1.6, 9: 1.59, 2: 0.9]))
        _ = s.ingest(look([4: 1.6, 9: 1.59, 2: 0.9]))
        guard case .ambiguous(let shown) = s.ingest(look([4: 1.6, 9: 1.59, 2: 0.9])) else { return XCTFail("took a reprint") }
        XCTAssertEqual(Array(shown.prefix(3)), [4, 9, 2])
    }

    func testOneBlurredLookDoesNotWin() {
        let s = SmallScanSession(config: config)
        _ = s.ingest(look([4: 1.5]))
        XCTAssertEqual(s.ingest(look([7: 1.3])), .guide(4), "the average still says card 4")
        XCTAssertEqual(s.confirmations, 0, "but the looks have to agree again")
        _ = s.ingest(look([4: 1.5]))
        _ = s.ingest(look([4: 1.5]))
        XCTAssertEqual(s.ingest(look([4: 1.5])), .lock(4))
    }

    func testAChooserStaysUntilItIsAnswered() {
        let s = SmallScanSession(config: config)
        for _ in 0..<6 { _ = s.ingest(look([4: 1.4, 7: 1.39])) }
        for _ in 0..<20 {
            XCTAssertEqual(s.ingestEmpty(), .idle)
            XCTAssertEqual(s.ingest(look([1: 1.6])), .idle)
        }
        s.acknowledge(7)
        XCTAssertEqual(s.ingest(look([7: 1.5])), .idle, "the card just picked is still in the picture")
    }

    /// The reprint that wasn't picked keeps winning looks while the card lies there.
    func testPickingOneOfTwoReprintsIsNotAskedAgain() {
        let s = SmallScanSession(config: config, twins: { $0 == 4 ? [9] : $0 == 9 ? [4] : [] })
        for _ in 0..<3 { _ = s.ingest(look([4: 1.6, 9: 1.59])) }
        s.acknowledge(9)
        for _ in 0..<10 { XCTAssertEqual(s.ingest(look([4: 1.6, 9: 1.59])), .idle) }
    }

    func testNoneOfTheseLooksAgainWithoutTheFour() {
        let s = SmallScanSession(config: config)
        for _ in 0..<6 { _ = s.ingest(look([4: 1.4, 7: 1.39, 2: 1.0, 1: 0.9])) }
        s.dismissChooser()
        XCTAssertEqual(s.ingest(look([4: 1.4, 7: 1.39, 2: 1.0, 1: 0.9, 8: 0.8])), .guide(8))
    }

    func testTheNextCardCanSlideInWithoutAGap() {
        let s = SmallScanSession(config: config)
        for _ in 0..<3 { _ = s.ingest(look([4: 1.5])) }
        XCTAssertEqual(s.ingest(look([6: 1.5])), .idle)
        XCTAssertEqual(s.ingest(look([6: 1.5])), .idle)
        XCTAssertFalse(s.isAnswered, "someone is waiting again")
        XCTAssertEqual(s.ingest(look([6: 1.5])), .lock(6))
    }

    func testAPassingGlimpseOfAnotherCardChangesNothing() {
        let s = SmallScanSession(config: config)
        for _ in 0..<3 { _ = s.ingest(look([4: 1.5])) }
        for _ in 0..<4 {
            XCTAssertEqual(s.ingest(look([6: 1.5])), .idle)
            XCTAssertEqual(s.ingest(look([6: 1.5])), .idle)
            XCTAssertEqual(s.ingest(look([4: 1.5])), .idle)
        }
        XCTAssertTrue(s.isResting)
    }

    func testACardThisPhoneCannotShowIsNeverNamed() {
        let s = SmallScanSession(config: config, hidden: [4])
        XCTAssertEqual(s.ingest(look([4: 1.6, 6: 1.5])), .guide(6))
        s.reset()
        XCTAssertEqual(s.ingest(look([4: 1.6, 6: 1.5])), .guide(6))
    }

    func testTheSameCardAgainAfterItLeft() {
        let s = SmallScanSession(config: config)
        for _ in 0..<3 { _ = s.ingest(look([4: 1.5])) }
        for _ in 0..<3 { _ = s.ingestEmpty() }
        XCTAssertTrue(s.isLatched, "a flicker is not a card leaving")
        _ = s.ingestEmpty()
        XCTAssertFalse(s.isLatched)
        for _ in 0..<2 { _ = s.ingest(look([4: 1.5])) }
        XCTAssertEqual(s.ingest(look([4: 1.5])), .lock(4))
    }

    func testBestKeepsTheOrderAndSkips() {
        XCTAssertEqual(SmallScanSession.best([1, 5, 3, 5, 2], count: 3), [1, 3, 2])
        XCTAssertEqual(SmallScanSession.best([1, 5, 3, 5, 2], count: 3, skipping: [1]), [3, 2, 4])
        XCTAssertEqual(SmallScanSession.best([1], count: 4), [0])
    }

    // MARK: The clock testers see

    func testTheClockRunsFromTheFirstPictureOfTheCard() {
        var watch = ScanStopwatch()
        let t0 = ContinuousClock.now
        func at(_ s: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(s * 1000)) }
        func note(_ from: Double, _ to: Double, noCard: Bool = false, event: ScanEvent? = nil, latched: Bool = false) -> FrameOutcome {
            var out = FrameOutcome(coverage: 0, noCard: noCard, event: event)
            watch.note(&out, start: at(from), end: at(to), latched: latched)
            return out
        }
        XCTAssertNil(note(0, 0.1, noCard: true).scanSeconds)
        XCTAssertNil(note(1, 1.1).scanSeconds)
        XCTAssertNil(note(1.2, 1.3, noCard: true).scanSeconds, "a flicker")
        let answer = note(2, 2.5, event: .lock(cardId: "a"), latched: true)
        XCTAssertEqual(answer.scanSeconds ?? 0, 1.5, accuracy: 0.01)
        XCTAssertEqual(answer.lookSeconds, 0.5, accuracy: 0.01)
        // Resting on the card it has answered for is not waiting.
        _ = note(5, 5.1, latched: true)
        XCTAssertNil(note(8, 8.1).scanSeconds)
        XCTAssertEqual(note(9, 9.1, event: .ambiguous(["b"]), latched: true).scanSeconds ?? 0, 1.1, accuracy: 0.01)
        // Gone long enough, and the next card starts its own clock.
        _ = note(10, 10.1)
        for i in 0..<ScanStopwatch.goneAfter { _ = note(11 + Double(i), 11.1 + Double(i), noCard: true) }
        XCTAssertEqual(note(40, 40.2, event: .lock(cardId: "c"), latched: true).scanSeconds ?? 0, 0.2, accuracy: 0.01)
    }
}
