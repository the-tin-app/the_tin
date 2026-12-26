import XCTest
@testable import TheTin

/// The two worn frames that locked the wrong card before `SameNameCheck` (langscan, 2026-12-26):
/// Mina sm8-211 as sm8-183, Voltorb xy12-39 as bw9-32. Each fixture holds the frame's recorded
/// fingerprint and OCR text; `samename-catalog.sqlite` is the 160-card catalog its pool came
/// from, and `samename-pack.sqlite` the reference rows of the same-name cards. Other pool cards
/// have no pack row, which the matcher skips while they still take their batch slots, so the
/// early exit plays out exactly as it did.
final class SameNameRegressionTests: XCTestCase {
    struct Frame: Decodable { let truth: String; let ocr: String; let pool: [String]; let n: Int; let kp: String; let desc: String }

    func testMinaIsNoLongerTakenForTheOtherMina() throws { try replay("samename-mina-worn", wrong: "sm8-183") }
    func testVoltorbIsNoLongerTakenForThePlasmaFreezeVoltorb() throws { try replay("samename-voltorb-worn", wrong: "bw9-32") }

    private func replay(_ name: String, wrong: String) throws {
        let bundle = Bundle(for: Self.self)
        let frame = try JSONDecoder().decode(Frame.self, from: Data(contentsOf: try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))))
        let kp = try XCTUnwrap(Data(base64Encoded: frame.kp))
        let query = CardFingerprint(keypoints: kp.withUnsafeBytes { raw in
            let f = raw.bindMemory(to: Float.self); return (0..<frame.n).map { SIMD2(f[$0 * 2], f[$0 * 2 + 1]) } },
                                    descriptors: try XCTUnwrap(Data(base64Encoded: frame.desc)))

        let catURL = FileManager.default.temporaryDirectory.appendingPathComponent("samename-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: try XCTUnwrap(bundle.url(forResource: "samename-catalog", withExtension: "sqlite")), to: catURL)
        let catalog = try CatalogStore(path: catURL.path)
        defer { try? catalog.close() }
        let narrowing = try CandidateIndex(store: catalog)
        let fpStore = try FingerprintStore(path: try XCTUnwrap(bundle.url(forResource: "samename-pack", withExtension: "sqlite")).path)
        defer { try? fpStore.close() }
        let matcher = try Matcher(store: fpStore, codebook: try Codebook.bundled(in: bundle))

        let fields = OcrFields.from(text: frame.ocr)
        XCTAssertFalse(narrowing.numberAgrees(cardId: frame.truth, fields: fields), "the worn frame's number was not read")
        // The recorded pool, batch order included: recomputing it from this 160-card subset would
        // not reproduce it, since the full test catalog's text search capped some of these cards.
        let pool = frame.pool

        // The bug: the early exit stops on the other printing before the real card is compared.
        let ranked = try matcher.matchRanked(query: query, rankedIds: pool)
        XCTAssertEqual(ranked.first?.cardId, wrong)
        XCTAssertFalse(ranked.contains { $0.cardId == frame.truth })

        // The fix: the same-name card is compared, and the session accepts the real one.
        let (results, cons) = SameNameCheck.confirm(results: ranked, query: query, fields: fields, pool: pool,
                                                    narrowing: narrowing, matcher: matcher)
        XCTAssertEqual(results.first?.cardId, frame.truth)
        let session = ScanSession()
        let obs = FrameObservation(candidates: results.map { (id: $0.cardId, inliers: $0.inliers) },
                                   coverage: 1, cardPresent: true, gated: true, consistency: cons)
        var event: ScanEvent = .idle
        for _ in 0...LockConfig().chooserDeadlineFrames { let e = session.ingest(obs); if e != .idle { event = e } }
        XCTAssertEqual(event, .lock(cardId: frame.truth))
    }
}
