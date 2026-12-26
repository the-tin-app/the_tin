import XCTest
@testable import TheTin

/// `SameNameCheck`: an unread collector number must not let a same-name printing win by the
/// matcher's early exit. The logic tests below use a stub catalog; `SameNameRegressionTests`
/// replays the two real worn frames that locked wrong.
final class SameNameCheckTests: XCTestCase {
    /// A tiny catalog: Mina (sm8-183, sm8-211), Voltorb (bw9-32, xy12-39) and a one-off Pikachu.
    struct Catalog: CandidateNarrowing {
        var names = ["sm8-183": "Mina", "sm8-211": "Mina", "bw9-32": "Voltorb", "xy12-39": "Voltorb", "sv1-1": "Pikachu"]
        var numbers = ["sm8-183": "183", "sm8-211": "211", "bw9-32": "32", "xy12-39": "39", "sv1-1": "1"]
        func pool(fields: OcrFields) -> [String] { [] }
        func consistency(cardId: String, fields: OcrFields, pool: Set<String>) -> CandidateConsistency {
            .init(nameAgrees: true, denomOk: true, hasTwinInPool: false)
        }
        func sameNameCards(as cardId: String) -> [String] {
            names.filter { $0.value == names[cardId] && $0.key != cardId }.map(\.key).sorted()
        }
        func numberAgrees(cardId: String, fields: OcrFields) -> Bool {
            numbers[cardId].map { fields.numerators.contains($0) } ?? false
        }
    }

    let noNumber = OcrFields.from(text: "TRAINER Mina Supporter Search your deck")
    let query = CardFingerprint(keypoints: [], descriptors: Data())
    func m(_ id: String, _ n: Int) -> MatchCandidate { MatchCandidate(cardId: id, cosine: 0, inliers: n) }

    func testAnUnreadNumberComparesTheSameNamePrintingTheMatcherSkipped() {
        var asked: [String] = []
        let out = SameNameCheck.resolve(results: [m("sm8-183", 44)], query: query, fields: noNumber,
                                        pool: ["sm8-183", "sm8-211"], narrowing: Catalog()) { ids in
            asked += ids; return ids.map { self.m($0, $0 == "sm8-211" ? 160 : 0) }
        }
        XCTAssertEqual(asked, ["sm8-211"])
        XCTAssertEqual(out.results.first?.cardId, "sm8-211", "the real card now leads")
        XCTAssertTrue(out.unresolved.isEmpty)
    }

    func testAReadNumberThatMatchesTheLeaderKeepsTodaysPath() {
        var called = false
        let read = OcrFields.from(text: "Mina 183/214")
        let out = SameNameCheck.resolve(results: [m("sm8-183", 44)], query: query, fields: read,
                                        pool: ["sm8-183", "sm8-211"], narrowing: Catalog()) { _ in called = true; return [] }
        XCTAssertFalse(called)
        XCTAssertEqual(out.results.map(\.cardId), ["sm8-183"])
    }

    func testANumberReadForAnotherPrintingStillCompares() {
        let read = OcrFields.from(text: "Mina 211/214")
        let out = SameNameCheck.resolve(results: [m("sm8-183", 44)], query: query, fields: read,
                                        pool: ["sm8-183", "sm8-211"], narrowing: Catalog()) { $0.map { self.m($0, 90) } }
        XCTAssertEqual(out.results.first?.cardId, "sm8-211")
    }

    func testANameNoOtherCardSharesIsLeftAlone() {
        var called = false
        let out = SameNameCheck.resolve(results: [m("sv1-1", 80)], query: query, fields: noNumber,
                                        pool: ["sv1-1"], narrowing: Catalog()) { _ in called = true; return [] }
        XCTAssertFalse(called)
        XCTAssertTrue(out.unresolved.isEmpty)
    }

    func testASiblingOutsideThePoolIsComparedWhileTheBudgetLasts() {
        let out = SameNameCheck.resolve(results: [m("bw9-32", 33)], query: query, fields: noNumber,
                                        pool: ["bw9-32"], narrowing: Catalog()) { $0.map { self.m($0, 120) } }
        XCTAssertEqual(out.results.first?.cardId, "xy12-39", "compared even though the pool left it out")
        XCTAssertTrue(out.unresolved.isEmpty)
    }

    func testMoreSiblingsThanTheBudgetMarksTheGroupUnresolved() {
        var cat = Catalog()
        for i in 0..<(SameNameCheck.outsideBudget + 1) { cat.names["x-\(i)"] = "Voltorb"; cat.numbers["x-\(i)"] = "\(100 + i)" }
        var asked: [String] = []
        let out = SameNameCheck.resolve(results: [m("bw9-32", 33)], query: query, fields: noNumber,
                                        pool: ["bw9-32"], narrowing: cat) { ids in asked += ids; return [] }
        XCTAssertEqual(asked.count, SameNameCheck.outsideBudget)
        XCTAssertTrue(out.unresolved.contains("bw9-32"))
    }

    func testAnUnresolvedLeaderGetsTheChooserNotALock() {
        let session = ScanSession()
        var cons = CandidateConsistency(nameAgrees: true, denomOk: true, hasTwinInPool: false)
        cons.sameNameUnresolved = true
        let obs = FrameObservation(candidates: [("bw9-32", 60), ("other", 5)], coverage: 1, cardPresent: true,
                                   gated: true, consistency: ["bw9-32": cons])
        var events: [ScanEvent] = []
        for _ in 0..<4 { events.append(session.ingest(obs)) }
        XCTAssertFalse(events.contains(.lock(cardId: "bw9-32")))
        XCTAssertTrue(events.contains { if case .ambiguous(let ids) = $0 { return ids.contains("bw9-32") }; return false })
    }

    func testTheRealCatalogIndexAnswersBothQuestions() throws {
        let store = try FixtureCatalog.make()
        defer { try? store.close() }
        let index = try CandidateIndex(store: store)
        XCTAssertEqual(index.sameNameCards(as: "sv1-25"), ["svp-025"], "Pikachu's other printing, never itself")
        XCTAssertEqual(index.sameNameCards(as: "swsh7-215"), [])
        XCTAssertTrue(index.numberAgrees(cardId: "sv1-25", fields: OcrFields.from(text: "025/198")))
        XCTAssertFalse(index.numberAgrees(cardId: "sv1-25", fields: OcrFields.from(text: "no number here")))
    }
}
