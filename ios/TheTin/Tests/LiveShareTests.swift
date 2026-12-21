import XCTest
import Gzip
@testable import TheTin

final class LiveShareTests: XCTestCase {
    // MARK: wire format

    /// Sealed by node:crypto (`site/tests/live-list.test.mjs` opens the same bytes with WebCrypto).
    /// If this fails, the app and the browser page no longer agree on the format.
    func testOpensTheCrossPlatformVector() throws {
        let link = LiveShare.Link(kind: .want, id: "dGhldGluLXZlY3Rvci0x00",
                                  key: "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc",
                                  writeSecret: String(repeating: "s", count: 43), createdAt: Date())
        let blob = try XCTUnwrap(Data(base64Encoded: "AQkJCQkJCQkJCQkJCTgOjJS+8MFhoGHe8Cfg45/A8LKs5bPIRbcSYzm1XYr9Gqmt8UCaldsmLSKWMjvAHhyFe/2bJAx6u5lxTGg3FqZSs5YvK/L6/gpaypX/Yq6OZoiKr8f6N/mOSFVH2F4XOANx1ALlygMyqJOojlCFb5JgAEg="))
        let payload = try JSONDecoder().decode(ShareList.Payload.self,
                                               from: try LiveShare.open(blob, for: link).gunzipped())
        // The vector was sealed as a v1 payload; spelled out, since the default is the CURRENT version.
        XCTAssertEqual(payload, ShareList.Payload(v: 1, k: .want, i: [
            ShareList.Item(c: "base1-4", n: "Charizard", s: "Base Set", t: 250, p: "high"),
        ]))
    }

    func testSealRoundTripsAndStartsWithTheVersionByte() throws {
        let link = LiveShare.newLink(kind: .trade)
        let plain = Data("hello".utf8)
        let blob = try LiveShare.seal(plain, for: link)
        XCTAssertEqual(blob.first, 0x01)
        XCTAssertEqual(blob.count, 1 + 12 + plain.count + 16)
        XCTAssertEqual(try LiveShare.open(blob, for: link), plain)
        // Fresh nonce every time: the server can't even tell an unchanged re-upload apart.
        XCTAssertNotEqual(try LiveShare.seal(plain, for: link), blob)
    }

    func testWrongKeyOrMovedIdDoesNotOpen() throws {
        let link = LiveShare.newLink(kind: .want)
        let blob = try LiveShare.seal(Data("x".utf8), for: link)
        var otherKey = link; otherKey.key = LiveShare.randomBase64URL(bytes: 32)
        var otherId = link; otherId.id = LiveShare.randomBase64URL(bytes: 16)
        XCTAssertThrowsError(try LiveShare.open(blob, for: otherKey))
        XCTAssertThrowsError(try LiveShare.open(blob, for: otherId))
    }

    /// THE privacy assertion for living links: the key is in the fragment, and the write secret
    /// is nowhere in the link at all.
    func testLinkCarriesKeyOnlyInTheFragment() throws {
        let link = LiveShare.newLink(kind: .want)
        XCTAssertEqual(link.id.count, 22)
        XCTAssertEqual(link.key.count, 43)
        let url = link.url()
        XCTAssertEqual(url.host, "thetinapp.com")
        XCTAssertEqual(url.path, "/l/\(link.id)")
        XCTAssertEqual(url.fragment, link.key)
        XCTAssertNil(url.query)
        XCTAssertFalse(url.absoluteString.contains(link.writeSecret))
    }

    func testEveryLinkIsFresh() {
        let a = LiveShare.newLink(kind: .want), b = LiveShare.newLink(kind: .want)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertNotEqual(a.key, b.key)
        XCTAssertNotEqual(a.writeSecret, b.writeSecret)
    }

    // MARK: lifecycle

    private final class MemoryStore: KeyValueStore {
        var values: [String: String] = [:]
        func get(_ key: String) -> String? { values[key] }
        func set(_ key: String, _ value: String) { values[key] = value }
        func delete(_ key: String) { values[key] = nil }
    }

    private final class FakeTransport: LiveShareTransport {
        var uploads: [(link: LiveShare.Link, blob: Data)] = []
        var revoked: [String] = []
        var failUploads = false
        var failRevokes = false
        func upload(_ blob: Data, for link: LiveShare.Link) async throws {
            if failUploads { throw LiveShareTransportError.status(500) }
            uploads.append((link, blob))
        }
        func revoke(_ link: LiveShare.Link) async throws {
            if failRevokes { throw LiveShareTransportError.status(500) }
            revoked.append(link.id)
        }
    }

    private let charizard = [ShareList.Item(c: "base1-4", n: "Charizard")]
    private let both = [ShareList.Item(c: "base1-4", n: "Charizard"), ShareList.Item(c: "base1-2", n: "Blastoise")]

    @MainActor
    func testStartUploadsPersistsAndReusesTheLink() async throws {
        let store = MemoryStore(), transport = FakeTransport()
        let model = LiveShareModel(store: store, transport: transport, debounce: .zero)
        let url = try await model.start(.want, items: charizard)
        XCTAssertEqual(transport.uploads.count, 1)
        let link = try XCTUnwrap(model.link(.want))
        XCTAssertEqual(url, link.url())
        // The uploaded blob is the list, encrypted for this link.
        let plain = try LiveShare.open(transport.uploads[0].blob, for: link)
        XCTAssertEqual(plain, try ShareList.encodeRaw(ShareList.Payload(k: .want, i: charizard)))
        // A second start hands out the same link — one already posted keeps working.
        let again = try await model.start(.want, items: both)
        XCTAssertEqual(again, url)
        // Survives a relaunch.
        let reloaded = LiveShareModel(store: store, transport: transport, debounce: .zero)
        XCTAssertEqual(reloaded.link(.want)?.id, link.id)
        XCTAssertNil(reloaded.link(.trade))
    }

    @MainActor
    func testSyncSkipsAnUnchangedListAndUploadsAChangedOne() async throws {
        let transport = FakeTransport()
        let model = LiveShareModel(store: MemoryStore(), transport: transport, debounce: .zero)
        _ = try await model.start(.want, items: charizard)
        await model.sync(.want, items: charizard)
        XCTAssertEqual(transport.uploads.count, 1, "unchanged list is not re-uploaded")
        await model.sync(.want, items: both)
        XCTAssertEqual(transport.uploads.count, 2)
        await model.sync(.trade, items: both)
        XCTAssertEqual(transport.uploads.count, 2, "no trade link, nothing to sync")
    }

    @MainActor
    func testAnUnchangedListIsRefreshedBeforeItWouldExpire() async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = FakeTransport()
        let model = LiveShareModel(store: MemoryStore(), transport: transport,
                                   now: { clock }, debounce: .zero)
        _ = try await model.start(.trade, items: charizard)
        clock += LiveShare.refreshAfter + 1
        await model.sync(.trade, items: charizard)
        XCTAssertEqual(transport.uploads.count, 2)
        XCTAssertEqual(model.link(.trade)?.uploadedAt, clock)
    }

    @MainActor
    func testAFailedFirstUploadKeepsNoLink() async {
        let transport = FakeTransport(); transport.failUploads = true
        let model = LiveShareModel(store: MemoryStore(), transport: transport, debounce: .zero)
        do { _ = try await model.start(.want, items: charizard); XCTFail("should throw") } catch {}
        XCTAssertNil(model.link(.want))
    }

    @MainActor
    func testStopRevokesAndForgets_butKeepsTheLinkIfTheDeleteFails() async throws {
        let store = MemoryStore(), transport = FakeTransport()
        let model = LiveShareModel(store: store, transport: transport, debounce: .zero)
        _ = try await model.start(.want, items: charizard)
        let id = try XCTUnwrap(model.link(.want)?.id)

        transport.failRevokes = true
        do { try await model.stop(.want); XCTFail("should throw") } catch {}
        XCTAssertEqual(model.link(.want)?.id, id, "still shared, so still listed")

        transport.failRevokes = false
        try await model.stop(.want)
        XCTAssertEqual(transport.revoked, [id])
        XCTAssertNil(model.link(.want))
        XCTAssertTrue(store.values.isEmpty)
        // Sharing again makes a NEW link; the revoked one stays dead.
        _ = try await model.start(.want, items: charizard)
        XCTAssertNotEqual(model.link(.want)?.id, id)
    }

    @MainActor
    func testListChangedDebouncesABurstIntoOneUpload() async throws {
        let transport = FakeTransport()
        let model = LiveShareModel(store: MemoryStore(), transport: transport, debounce: .milliseconds(50))
        _ = try await model.start(.want, items: charizard)
        for _ in 0..<5 { model.listChanged(.want) { self.both } }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(transport.uploads.count, 2)
    }
}

/// Opening someone else's living link in the app: fetch, decrypt on device, route by kind.
@MainActor
final class LiveLinkRoutingTests: XCTestCase {
    private struct Offline: Error {}

    /// A real sealed blob for a fresh link, and the URL a recipient would tap.
    private func shared(_ kind: ShareList.Kind, _ items: [ShareList.Item]) throws -> (url: URL, blob: Data) {
        let link = LiveShare.newLink(kind: kind)
        let blob = try LiveShare.seal(try ShareList.encodeRaw(ShareList.Payload(k: kind, i: items)), for: link)
        return (link.url(), blob)
    }

    func testParsesOnlyWellFormedLivingLinks() throws {
        let link = LiveShare.newLink(kind: .want)
        let parsed = try XCTUnwrap(LiveShare.parse(link.url()))
        XCTAssertEqual(parsed.id, link.id)
        XCTAssertEqual(parsed.key, link.key)
        XCTAssertNil(LiveShare.parse(URL(string: "https://thetinapp.com/l/\(link.id)")!), "no key")
        XCTAssertNil(LiveShare.parse(URL(string: "https://thetinapp.com/l/\(link.id)#abc")!), "cut short")
        XCTAssertNil(LiveShare.parse(URL(string: "https://thetinapp.com/c/base1-4")!))
    }

    func testALiveTradeLinkOpensATrade() async throws {
        let model = AppModel.makeDefault(skipFirebase: true)
        let (url, blob) = try shared(.trade, [ShareList.Item(c: "swsh7-215", q: 2, d: "LP")])
        model.fetchLiveShare = { _ in blob }
        let before = model.tradeRouteToken
        model.handleDeepLink(url)
        await model.liveLinkTask?.value
        XCTAssertEqual(model.tradeRouteToken, before + 1)
        XCTAssertEqual(model.pendingTradeOffer?.i.first?.c, "swsh7-215")
        XCTAssertNil(model.pendingExternalURL)
    }

    func testALiveWantLinkOpensTheSharedWantList() async throws {
        let model = AppModel.makeDefault(skipFirebase: true)
        let (url, blob) = try shared(.want, [ShareList.Item(c: "base1-4", n: "Charizard", t: 250)])
        var fetched: String?
        model.fetchLiveShare = { fetched = $0; return blob }
        model.handleDeepLink(url)
        await model.liveLinkTask?.value
        XCTAssertEqual(fetched, LiveShare.parse(url)?.id, "only the id is sent — never the key")
        XCTAssertEqual(model.pendingWantList?.i.first?.t, 250)
    }

    /// Revoked, offline, or the wrong key: the web page explains each of those, so go there
    /// rather than leaving the user on whatever screen they were on.
    func testFailuresGoToTheBrowser() async throws {
        let (url, blob) = try shared(.want, [ShareList.Item(c: "base1-4")])
        let (otherURL, _) = try shared(.want, [ShareList.Item(c: "base1-4")])
        let cases: [(URL, (String) async throws -> Data?)] = [
            (url, { _ in nil }),                 // 404: stopped sharing or expired
            (url, { _ in throw Offline() }),     // offline
            (otherURL, { _ in blob }),           // a blob this key doesn't open
        ]
        for (link, fetch) in cases {
            let model = AppModel.makeDefault(skipFirebase: true)
            model.fetchLiveShare = fetch
            model.handleDeepLink(link)
            await model.liveLinkTask?.value
            XCTAssertEqual(model.pendingExternalURL, link)
            XCTAssertNil(model.pendingWantList)
        }
    }

    func testALinkWithItsKeyCutOffGoesStraightToTheBrowser() {
        let model = AppModel.makeDefault(skipFirebase: true)
        let url = URL(string: "https://thetinapp.com/l/AAAAAAAAAAAAAAAAAAAAAA")!
        model.fetchLiveShare = { _ in XCTFail("nothing to fetch without a key"); return nil }
        model.handleDeepLink(url)
        XCTAssertNil(model.liveLinkTask)
        XCTAssertEqual(model.pendingExternalURL, url)
    }
}
