import XCTest
@testable import TheTin

/// Tomas's real-card check (2026-12-23): "I want to see that the card's history can really show
/// that and if someone looks up that card it can show that if the card is public."
///
/// The path, end to end, without a server: a card added to the app today whose past is written
/// in by hand → the owner's timeline → publish → a stranger scans the label printed BEFORE it
/// was published → reads the story → the owner unpublishes → the same scan shows nothing.
final class CopyRecordStoryTests: XCTestCase {
    private func day(_ s: String) -> Date { CopyRecordText.parseDay(s)! }

    /// What the Worker's `/copy/<id>` does, in memory: PUT stores, DELETE removes, GET 404s after.
    private final class Server: CopyPublishTransport, @unchecked Sendable {
        var objects: [String: Data] = [:]
        func upload(_ blob: Data, link: CopyLink) async throws { objects[link.id] = blob }
        func remove(_ link: CopyLink) async throws { objects[link.id] = nil }
        func get(_ id: String) async throws -> Data? { objects[id] }
    }

    /// A card that went through it all, added to the app long after it was pulled.
    private func realCard() -> CollectionEntry {
        var e = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "", qty: 1, condition: "NM", grade: "psa10",
                                pricePaid: 4.99, acquiredAt: nil, acquiredFrom: "Target on 5th", addedAt: day("2026-12-20"))
        e.grader = GradingCompany.psa.rawValue
        e.gradeLabel = "GEM MT 10"
        e.certNumber = "12345678"
        e.place = PlaceRef(placeId: "safe", page: nil, pocket: nil)
        e.note = "insured with the rest of the slabs"
        var acquired = CopyEvent(kind: .acquired, at: day("2021-08-27"))
        acquired.via = AcquiredVia.pulled.rawValue
        acquired.condition = "NM"
        acquired.text = "From a booster at Target, $4.99"
        acquired.id = "a"
        var sent = CopyEvent(kind: .sentForGrading, at: day("2025-02-10"))
        sent.grader = "psa"; sent.condition = "NM"; sent.feeUsd = 25; sent.predicted = "psa9"; sent.id = "s"
        var back = CopyEvent(kind: .returnedFromGrading, at: day("2025-05-02"))
        back.grader = "psa"; back.result = "psa10"; back.text = "GEM MT 10"; back.id = "b"
        var moved = CopyEvent(kind: .moved, at: day("2025-05-03"))
        moved.placeId = "safe"; moved.id = "m"
        var note = CopyEvent(kind: .note, at: day("2025-05-04"))
        note.text = "showed it to Sam"; note.id = "n"
        e.events = [back, note, acquired, moved, sent]   // out of order on purpose
        return e
    }

    func testOwnerSeesTheWholeStoryInOrder() {
        let items = CopyTimeline.items(for: realCard())
        XCTAssertEqual(items.count, 5, "the moves and notes stay in the owner's own timeline")
        XCTAssertEqual([0, 1, 2, 4].map { items[$0].title }, [
            "From a booster at Target, $4.99",   // the owner's own words, on their own phone
            "Sent to PSA for grading",
            "Graded GEM MT 10 by PSA",
            "showed it to Sam",
        ])
        XCTAssertEqual(items.first?.date, day("2021-08-27"))
        XCTAssertEqual(items.first?.detail, "NM (owner's opinion)")
        XCTAssertEqual(CopyTimeline.gap(from: items[0].date, to: items[1].date, calendar: {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()),
                       "3 yr 5 mo later", "\"kept until\" reads as a gap")
    }

    func testStrangerReadsItFromTheLabelThenNotAfterUnpublishing() async throws {
        let server = Server()
        let publisher = CopyPublisher(transport: server, now: { self.day("2026-12-23") })
        var card = CopyPublishing.issueID(realCard())

        // The label is printed before anything is published.
        let label = LabelPayload.url(for: card, name: "Umbreon VMAX")
        let scanned = try XCTUnwrap(LabelPayload.parse(label))
        XCTAssertEqual(label.fragment, card.copyLink!.fragment)
        XCTAssertFalse(label.query?.contains(card.copyLink!.key) ?? false, "the key is never in the part a server sees")
        let none = await CopyPublishing.lookUp(scanned, fetch: server.get)
        XCTAssertNil(none, "not published: the label opens the plain card page")

        card = try await publisher.publish(card, cardName: "Umbreon VMAX", setName: "Evolving Skies", pulledFrom: nil)
        let record = await CopyPublishing.lookUp(scanned, fetch: server.get)
        let seen = try XCTUnwrap(record, "published: the same sticker now shows the record")

        XCTAssertEqual(CopyRecordText.history(seen).map(\.text),
                       ["Pulled", "Sent to PSA for grading", "Graded GEM MT 10 by PSA"])
        XCTAssertEqual(CopyRecordText.history(seen).map(\.day), ["2021-08-27", "2025-02-10", "2025-05-02"])
        XCTAssertEqual(CopyRecordText.history(seen)[0].detail, "Near Mint (owner's opinion)")
        XCTAssertEqual(CopyRecordText.history(seen)[1].gap, "3 yr 5 mo later")
        XCTAssertEqual(seen.on, "2021-08-27", "the summary follows the hand-written acquisition")
        XCTAssertEqual(seen.via, "pulled")
        XCTAssertEqual(seen.cert, "12345678")
        XCTAssertEqual(CopyRecordText.certHint(seen), "Check this number on PSA's website.")
        XCTAssertEqual(CopyRecordText.rows(seen).map(\.label), ["Copy ID", "Grade", "Cert", "Condition"])

        let json = String(decoding: try seen.encoded().gunzipped(), as: UTF8.self)
        for secret in ["Target", "4.99", "safe", "Sam", "insured", "psa9", "2026-12-20"] {
            XCTAssertFalse(json.contains(secret), "\(secret) must never reach the public record: \(json)")
        }

        // The owner unpublishes; the same scan goes back to nothing.
        card = try await publisher.unpublish(card)
        let after = await CopyPublishing.lookUp(scanned, fetch: server.get)
        XCTAssertNil(after)
        XCTAssertTrue(server.objects.isEmpty)
    }

    func testARecordForAnotherCardIsNotShown() async throws {
        let server = Server()
        let publisher = CopyPublisher(transport: server)
        let card = try await publisher.publish(CopyPublishing.issueID(realCard()), cardName: nil, setName: nil, pulledFrom: nil)
        var other = card; other.cardId = "base1-4"
        let forged = try XCTUnwrap(LabelPayload.parse(LabelPayload.url(for: other)))
        let shown = await CopyPublishing.lookUp(forged, fetch: server.get)
        XCTAssertNil(shown, "a label for Charizard must not show Umbreon's record")
    }

    func testNoHandAcquisitionUsesTheEntryAndNoDateMeansNoLine() throws {
        var e = CopyPublishing.issueID(realCard())
        e.events = e.events?.filter { $0.kind != .acquired }
        XCTAssertEqual(try CopyPublishing.record(for: e, cardName: nil, setName: nil, pulledFrom: nil).h?.first?.k, "sent",
                       "no date known: the story starts at the first dated thing")
        e.acquiredAt = day("2022-01-01"); e.acquiredVia = "bought"
        let h = try CopyPublishing.record(for: e, cardName: nil, setName: nil, pulledFrom: nil).h
        XCTAssertEqual(h?.first, CopyRecord.Event(k: "acquired", at: "2022-01-01", d: "NM", via: "bought"))
    }

    // MARK: The shared fixture — the web page reads the same file (site/tests/copy-record.test.mjs)

    private struct Fixture: Decodable {
        struct Sealed: Decodable { let id: String; let key: String; let blob: String }
        struct Row: Decodable { let label: String; let value: String }
        struct Line: Decodable { let day: String; let text: String; let detail: String?; let gap: String? }
        struct Expected: Decodable { let rows: [Row]; let certHint: String; let history: [Line] }
        let record: CopyRecord
        let sealed: Sealed
        let expected: Expected
    }

    private func fixture() throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath)        // …/ios/TheTin/Tests/CopyRecordStoryTests.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("site/tests/fixtures/copy-record-story.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func testAppReadsTheFixtureExactlyAsTheWebPageDoes() throws {
        let f = try fixture()
        XCTAssertEqual(CopyRecordText.rows(f.record).map { [$0.label, $0.value] }, f.expected.rows.map { [$0.label, $0.value] })
        XCTAssertEqual(CopyRecordText.certHint(f.record), f.expected.certHint)
        let lines = CopyRecordText.history(f.record)
        XCTAssertEqual(lines.map(\.day), f.expected.history.map(\.day))
        XCTAssertEqual(lines.map(\.text), f.expected.history.map(\.text))
        XCTAssertEqual(lines.map(\.detail), f.expected.history.map(\.detail))
        XCTAssertEqual(lines.map(\.gap), f.expected.history.map(\.gap))
    }

    func testCryptoKitOpensABlobSealedByNode() throws {
        let f = try fixture()
        let blob = try XCTUnwrap(Data(base64Encoded: f.sealed.blob))
        XCTAssertEqual(try CopyPublishing.open(blob, id: f.sealed.id, key: f.sealed.key), f.record)
    }
}
