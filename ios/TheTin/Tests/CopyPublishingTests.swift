import XCTest
@testable import TheTin

/// Per-card publishing (COPIES.md §4): off by default, per card, undoable, and a label printed
/// before publishing works after it without a reprint.
final class CopyPublishingTests: XCTestCase {
    private func entry() -> CollectionEntry {
        var e = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "", qty: 1, condition: "NM", grade: "psa10",
                                pricePaid: 420, acquiredAt: Date(timeIntervalSince1970: 1_700_000_000),
                                acquiredFrom: "Dave at the LGS", addedAt: Date(timeIntervalSince1970: 0))
        e.grader = GradingCompany.tag.rawValue
        e.gradeLabel = "Pristine 10"
        e.certNumber = "C123"
        e.note = "keep away from Sam"
        e.place = PlaceRef(placeId: "safe", page: nil, pocket: nil)
        e.acquiredVia = "pulled"
        return e
    }

    private final class FakeTransport: CopyPublishTransport, @unchecked Sendable {
        var uploads: [(Data, CopyLink)] = []
        var removals: [CopyLink] = []
        var fail = false
        func upload(_ blob: Data, link: CopyLink) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            uploads.append((blob, link))
        }
        func remove(_ link: CopyLink) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            removals.append(link)
        }
    }

    func testOffByDefault() {
        let e = entry()
        XCTAssertNil(e.copyLink)
        XCTAssertFalse(CopyPublishing.issueID(e).copyLink!.isPublished, "issuing an ID never publishes")
    }

    func testIssueIDIsIdempotentAndMintsLink() {
        let a = CopyPublishing.issueID(entry())
        let b = CopyPublishing.issueID(a)
        XCTAssertEqual(a.copyId, b.copyId)
        XCTAssertEqual(a.copyLink, b.copyLink)
        XCTAssertEqual(a.copyLink!.id.count, 22)
        XCTAssertEqual(a.copyLink!.key.count, 43)
        XCTAssertNotNil(CopyLink.parse(fragment: a.copyLink!.fragment))
    }

    func testRecordLeavesOutPrivateFields() throws {
        let e = CopyPublishing.issueID(entry())
        let r = try CopyPublishing.record(for: e, cardName: "Umbreon VMAX", setName: "Evolving Skies",
                                          pulledFrom: "Evolving Skies booster box", now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(r.g, "10")
        XCTAssertEqual(r.gr, "tag")
        XCTAssertEqual(r.gl, "Pristine 10")
        XCTAssertEqual(r.from, "Evolving Skies booster box")
        let json = String(decoding: try r.encoded().gunzipped(), as: UTF8.self)
        for secret in ["420", "Dave", "Sam", "safe"] {
            XCTAssertFalse(json.contains(secret), "\(secret) must never be published: \(json)")
        }
    }

    func testSealOpenRoundTripAndWrongKeyFails() throws {
        let e = CopyPublishing.issueID(entry())
        let link = e.copyLink!
        let r = try CopyPublishing.record(for: e, cardName: "Umbreon", setName: nil, pulledFrom: nil)
        let blob = try CopyPublishing.seal(r, link: link)
        XCTAssertEqual(try CopyPublishing.open(blob, id: link.id, key: link.key), r)
        let other = CopyPublishing.issueID(entry()).copyLink!
        XCTAssertThrowsError(try CopyPublishing.open(blob, id: link.id, key: other.key))
        XCTAssertThrowsError(try CopyPublishing.open(blob, id: other.id, key: link.key), "AAD binds the object id")
    }

    func testPublishSkipsUnchangedAndUnpublishUndoes() async throws {
        let t = FakeTransport()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let p = CopyPublisher(transport: t, now: { clock })
        let published = try await p.publish(entry(), cardName: "Umbreon", setName: nil, pulledFrom: nil)
        XCTAssertTrue(published.copyLink!.isPublished)
        XCTAssertEqual(t.uploads.count, 1)

        clock += 60
        _ = try await p.publish(published, cardName: "Umbreon", setName: nil, pulledFrom: nil)
        XCTAssertEqual(t.uploads.count, 1, "unchanged record isn't re-uploaded")

        var changed = published; changed.condition = "LP"
        _ = try await p.publish(changed, cardName: "Umbreon", setName: nil, pulledFrom: nil)
        XCTAssertEqual(t.uploads.count, 2)

        clock += CopyPublishing.refreshAfter + 1
        _ = try await p.publish(published, cardName: "Umbreon", setName: nil, pulledFrom: nil)
        XCTAssertEqual(t.uploads.count, 3, "an old record is refreshed before it expires")

        let off = try await p.unpublish(published)
        XCTAssertFalse(off.copyLink!.isPublished)
        XCTAssertEqual(off.copyLink!.id, published.copyLink!.id, "the label's link survives unpublishing")
        XCTAssertEqual(t.removals.count, 1)
    }

    func testFailedPublishChangesNothing() async {
        let t = FakeTransport(); t.fail = true
        let p = CopyPublisher(transport: t)
        do {
            _ = try await p.publish(entry(), cardName: nil, setName: nil, pulledFrom: nil)
            XCTFail("should throw")
        } catch {}
    }

    func testLabelCarriesIDAndFragmentAndParsesBack() {
        let e = CopyPublishing.issueID(entry())
        let url = LabelPayload.url(cardId: e.cardId, printing: nil, condition: .nm, entryId: e.id,
                                   copyId: e.copyId, recordFragment: e.copyLink!.fragment)
        XCTAssertEqual(url.fragment, e.copyLink!.fragment)
        let parsed = LabelPayload.parse(url)!
        XCTAssertEqual(parsed.copyId, e.copyId)
        XCTAssertEqual(parsed.record?.id, e.copyLink!.id)
        XCTAssertEqual(parsed.record?.key, e.copyLink!.key)
        XCTAssertFalse(url.query!.contains(e.copyLink!.key), "the key is never in the part sent to a server")
    }

    func testOldLabelStillParses() {
        let url = URL(string: "https://thetinapp.com/c/swsh7-215?v=1&p=holo&c=NM&e=abc")!
        let parsed = LabelPayload.parse(url)!
        XCTAssertNil(parsed.copyId)
        XCTAssertNil(parsed.record)
        XCTAssertEqual(parsed.entryId, "abc")
    }

    func testOldEntryDecodesWithoutCopyLink() throws {
        let json = #"{"id":"e1","cardId":"x","groupId":"","qty":1,"addedAt":0}"#
        let e = try JSONDecoder().decode(CollectionEntry.self, from: Data(json.utf8))
        XCTAssertNil(e.copyLink)
    }

    /// Before the Worker with `/copy` is deployed, the live server answers PUT with 405 (its
    /// catalog rule: anything but GET). Publish must fail cleanly and say why — not "your connection".
    @MainActor
    func testPublishAgainstAServerWithoutTheRouteFailsWithAClearMessage() async {
        let http = RecordingHTTPClient(status: 405, body: Data())
        let p = CopyPublisher(transport: WorkerCopyPublishTransport(baseURL: URL(string: "https://api.example")!,
                                                                    http: http, appCheckToken: { _ in "tok" }))
        do {
            _ = try await p.publish(entry(), cardName: nil, setName: nil, pulledFrom: nil)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? LiveShareTransportError, .status(405))
            XCTAssertTrue(CollectionModel.publishFailureMessage(error).hasPrefix("Publishing isn't available yet"))
        }
        // A stranger's scan of such a label: the live GET needs App Check, so it fails → plain card page.
        let none = await CopyPublishing.lookUp(LabelPayload.parse(LabelPayload.url(for: CopyPublishing.issueID(entry())))!,
                                               fetch: { _ in throw LiveShareTransportError.status(401) })
        XCTAssertNil(none)
    }

    func testWorkerTransportSendsWriteSecretAndAppCheck() async throws {
        let http = RecordingHTTPClient(status: 200, body: Data())
        let t = WorkerCopyPublishTransport(baseURL: URL(string: "https://api.example")!, http: http,
                                           appCheckToken: { _ in "tok" })
        let link = CopyPublishing.issueID(entry()).copyLink!
        try await t.upload(Data([1, 2]), link: link)
        XCTAssertEqual(http.lastRequest?.url?.path, "/copy/\(link.id)")
        XCTAssertEqual(http.lastRequest?.httpMethod, "PUT")
        XCTAssertEqual(http.lastRequest?.value(forHTTPHeaderField: "X-Share-Write"), link.writeSecret)
        XCTAssertEqual(http.lastRequest?.value(forHTTPHeaderField: "X-Firebase-AppCheck"), "tok")
        XCTAssertFalse(http.lastRequest!.url!.absoluteString.contains(link.key))
        try await t.remove(link)
        XCTAssertEqual(http.lastRequest?.httpMethod, "DELETE")
        XCTAssertNil(http.lastRequest?.value(forHTTPHeaderField: "X-Firebase-AppCheck"))
    }

    func testOnlySingleUnsoldCopiesWithoutAnIDGetOne() {
        var stack = entry(); stack.id = "stack"; stack.qty = 3
        var sold = entry(); sold.id = "sold"; sold.soldAt = Date()
        let has = CopyPublishing.issueID(entry())
        var fresh = entry(); fresh.id = "fresh"
        XCTAssertEqual(CopyPublishing.needingID([stack, sold, has, fresh]).map(\.id), ["fresh"])
    }

    func testLabelSaysOwnersConditionAndCarriesTheID() {
        var raw = CopyPublishing.issueID(entry()); raw.grade = nil; raw.grader = nil
        let item = LabelSheet.items(entries: [raw], cards: [:], setNames: [:])[0]
        XCTAssertTrue(item.detail.contains("NM (owner's)"), item.detail)
        XCTAssertTrue(item.detail.contains("ID \(raw.copyId!)"))
        XCTAssertEqual(item.url.fragment, raw.copyLink!.fragment)

        let slab = CopyPublishing.issueID(entry())  // TAG Pristine 10
        XCTAssertTrue(LabelSheet.items(entries: [slab], cards: [:], setNames: [:])[0].detail.contains("TAG Pristine 10"))

        var plain = entry(); plain.grade = nil
        XCTAssertEqual(LabelSheet.items(entries: [plain], cards: [:], setNames: [:])[0].detail, "NM",
                       "labels without an ID print exactly as before")
    }
}
