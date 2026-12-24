import XCTest
@testable import TheTin

/// A card's life story, the grading round trip, slab valuation and the binder check.
final class CopyLifeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_577_232_000) // 2019-12-25

    private func entry(_ id: String = "e1", card: String = "base1-4") -> CollectionEntry {
        CollectionEntry(id: id, cardId: card, groupId: "", qty: 1, condition: "NM", grade: nil, pricePaid: 12,
                        acquiredAt: t0, acquiredFrom: "Shop", addedAt: t0)
    }

    func testMoveAndConditionChangeAreRecordedWithTheConditionThen() {
        var e = entry()
        e.acquiredVia = "pulled"
        var moved = e
        moved.place = PlaceRef(placeId: "binder1", page: 0, pocket: 4)
        let after1 = CopyHistory.recordingChanges(from: e, to: moved, at: t0.addingTimeInterval(86_400))
        XCTAssertEqual(after1.events?.count, 1)
        XCTAssertEqual(after1.events?.first?.kind, .moved)
        XCTAssertEqual(after1.events?.first?.placeId, "binder1")

        var worn = after1
        worn.condition = "LP"
        let after2 = CopyHistory.recordingChanges(from: after1, to: worn, at: t0.addingTimeInterval(400 * 86_400))
        XCTAssertEqual(after2.events?.last?.kind, .conditionChanged)
        XCTAssertEqual(after2.events?.last?.previousCondition, "NM")

        // The timeline still says it was pulled NM, though it's LP now.
        let items = CopyTimeline.items(for: after2)
        XCTAssertEqual(items.first?.title, "Pulled")
        XCTAssertEqual(items.first?.detail, "NM (owner's opinion)")
        XCTAssertEqual(items.first?.date, t0)
    }

    func testPocketChangeWithinTheSamePlaceIsNotAMoveAndStacksHaveNoHistory() {
        var a = entry(); a.place = PlaceRef(placeId: "b", page: 0, pocket: 1)
        var b = a; b.place = PlaceRef(placeId: "b", page: 0, pocket: 2)
        XCTAssertNil(CopyHistory.recordingChanges(from: a, to: b).events)
        var stack = entry(); stack.qty = 3
        var stackMoved = stack; stackMoved.place = PlaceRef(placeId: "x")
        XCTAssertNil(CopyHistory.recordingChanges(from: stack, to: stackMoved).events)
        XCTAssertNil(CopyHistory.recordingChanges(from: nil, to: entry()).events, "a new card starts its own story")
    }

    func testFullStoryPulledKeptGradedSold() {
        var e = entry()
        e.acquiredVia = "pulled"
        let sent = GradingTracker.send(e, to: .tag, fee: 25, predicted: .psa9, at: t0.addingTimeInterval(365 * 86_400))
        XCTAssertTrue(sent.isAwayForGrading)
        var back = GradingTracker.returned(sent, grade: .psa10, label: "Pristine 10 · 994", cert: "T123",
                                           place: nil, at: t0.addingTimeInterval(420 * 86_400))
        XCTAssertFalse(back.isAwayForGrading)
        XCTAssertEqual(back.grade, "psa10")
        XCTAssertEqual(back.grader, "tag")
        XCTAssertEqual(back.gradeLabel, "Pristine 10 · 994")
        XCTAssertEqual(back.certNumber, "T123")
        XCTAssertEqual(back.gradingFeeUsd, 25)
        back.soldAt = t0.addingTimeInterval(800 * 86_400)

        let titles = CopyTimeline.items(for: back).map(\.title)
        XCTAssertEqual(titles, ["Pulled", "Sent to TAG for grading", "Graded Pristine 10 · 994 by TAG", "Left the tin"])
        XCTAssertEqual(CopyTimeline.gap(from: t0, to: t0.addingTimeInterval(366 * 86_400),
                                        calendar: Calendar(identifier: .gregorian)), "1 yr later")

        let acc = GradingTracker.accuracy([back])
        XCTAssertEqual(acc.total, 1)
        XCTAssertEqual(acc.exact, 0)
        XCTAssertEqual(acc.withinOne, 1)
    }

    func testUnknownAcquisitionDateStaysBlankUnderPulled() {
        var e = entry(); e.acquiredAt = nil; e.acquiredVia = "pulled"
        XCTAssertNil(CopyTimeline.items(for: e).first?.date, "never guess a pull date from when it was typed in")
        var plain = entry(); plain.acquiredAt = nil
        XCTAssertEqual(CopyTimeline.items(for: plain).first?.title, "Added to the tin")
        XCTAssertEqual(CopyTimeline.items(for: plain).first?.date, t0)
    }

    func testPublishedHistoryLeavesOutMovesNotesAndFees() throws {
        var e = CopyPublishing.issueID(entry())
        e = CopyHistory.recordingChanges(from: e, to: { var x = e; x.place = PlaceRef(placeId: "safe"); return x }(), at: t0)
        var note = CopyHistory.newEvent(.note, at: t0); note.text = "hidden from my brother"
        e.events?.append(note)
        e = GradingTracker.send(e, to: .psa, fee: 75, predicted: nil, at: t0)
        e = GradingTracker.returned(e, grade: .psa9, label: nil, cert: nil, place: nil, at: t0)
        let r = try CopyPublishing.record(for: e, cardName: nil, setName: nil, pulledFrom: nil)
        XCTAssertEqual(r.h?.map(\.k), ["sent", "graded"])
        let json = String(decoding: try r.encoded().gunzipped(), as: UTF8.self)
        for secret in ["safe", "brother", "75"] { XCTAssertFalse(json.contains(secret), secret) }
    }

    func testNonPSASlabIsValuedAtRawNM() {
        let price = PriceRecord(cardId: "x", rawUsd: 100, rawEur: nil, psa10: 900, asOf: "2026-12-23")
        var tag = entry(card: "x"); tag.grade = "psa10"; tag.grader = "tag"
        XCTAssertTrue(tag.valuedAtRawPrice)
        XCTAssertEqual(tag.pricedAs.grade, nil)
        XCTAssertEqual(tag.pricedAs.condition, "NM")
        var psa = entry(card: "x"); psa.grade = "psa10"
        XCTAssertFalse(psa.valuedAtRawPrice)
        XCTAssertEqual(GroupStats.entryValue(tag, price: price), 100)
        XCTAssertEqual(GroupStats.entryValue(psa, price: price), 900)
    }

    func testBinderCheckFindsUnloggedMismatchedAndMissing() {
        let place = Place(id: "b", name: "Binder", kind: .binder, shape: BinderShape(rows: 3, cols: 3), sortOrder: 0, createdAt: t0)
        func at(_ id: String, _ card: String, _ pocket: Int) -> CollectionEntry {
            var e = entry(id, card: card); e.place = PlaceRef(placeId: "b", page: 0, pocket: pocket); return e
        }
        let entries = [at("1", "A", 0), at("2", "B", 1), at("3", "C", 2)]
        var scan = BinderScan(shape: BinderShape(rows: 3, cols: 3), createdAt: t0, pagesCaptured: 1)
        scan.entries = [
            BinderSlotEntry(slot: BinderSlot(page: 0, row: 0, col: 0), cardId: "A"),   // match
            BinderSlotEntry(slot: BinderSlot(page: 0, row: 0, col: 1), cardId: "Z"),   // mismatch
            BinderSlotEntry(slot: BinderSlot(page: 0, row: 1, col: 0), cardId: "N"),   // not logged (pocket 3)
            BinderSlotEntry(slot: BinderSlot(page: 1, row: 0, col: 0), cardId: "Q"),   // page not captured
        ]
        let rows = BinderCheck.compare(scan: scan, place: place, entries: entries)
        XCTAssertEqual(rows.map(\.result), [.match, .mismatch, .missing, .notLogged])
        XCTAssertEqual(rows.map(\.pocket), [0, 1, 2, 3])
    }
}
