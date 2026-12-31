import XCTest
@testable import TheTin

@MainActor
final class BinderShareModelTests: XCTestCase {
    private final class MemoryStore: KeyValueStore {
        var values: [String: String] = [:]
        func get(_ key: String) -> String? { values[key] }
        func set(_ key: String, _ value: String) { values[key] = value }
        func delete(_ key: String) { values[key] = nil }
    }

    private final class FakeTransport: LiveShareTransport {
        var uploads: [(link: LiveShare.Link, blob: Data)] = []
        var revoked: [String] = []
        var fail = false
        func upload(_ blob: Data, for link: LiveShare.Link) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            uploads.append((link, blob))
        }
        func revoke(_ link: LiveShare.Link) async throws {
            if fail { throw LiveShareTransportError.status(500) }
            revoked.append(link.id)
        }
    }

    private func payload(_ name: String) -> ShareList.Payload {
        BinderList(name: name, shape: .default, plan: PocketPlan([PlannedCard(cardId: "sv1-1")]))
            .payload(cards: [:], setNames: [:], art: { _ in nil })
    }

    func testEachBinderHasItsOwnLinkAndItSurvivesARelaunch() async throws {
        let store = MemoryStore(), transport = FakeTransport()
        let model = BinderShareModel(store: store, transport: transport)
        let a = try await model.start("a", payload: payload("A"))
        let b = try await model.start("b", payload: payload("B"))
        let again = try await model.start("a", payload: payload("A"))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, again)
        XCTAssertEqual(transport.uploads.count, 2)
        XCTAssertEqual(BinderShareModel(store: store, transport: transport).link("a")?.url(), a)

        // What was uploaded opens with the key in the link, as the app and the page open it.
        let sent = transport.uploads[0]
        let opened = try LiveShare.openPayload(sent.blob, id: sent.link.id, key: sent.link.key)
        XCTAssertEqual(BinderList(payload: opened)?.name, "A")
    }

    func testOnlyAChangedBinderIsUploadedAgain() async throws {
        let transport = FakeTransport()
        let model = BinderShareModel(store: MemoryStore(), transport: transport)
        _ = try await model.start("a", payload: payload("A"))
        await model.sync("a", payload: payload("A"))
        XCTAssertEqual(transport.uploads.count, 1)
        await model.sync("a", payload: payload("A renamed"))
        await model.sync("not shared", payload: payload("C"))
        XCTAssertEqual(transport.uploads.count, 2)
    }

    func testAFailedStopKeepsTheLink() async throws {
        let store = MemoryStore(), transport = FakeTransport()
        let model = BinderShareModel(store: store, transport: transport)
        _ = try await model.start("a", payload: payload("A"))
        transport.fail = true
        do { try await model.stop("a"); XCTFail("should throw") } catch {}
        XCTAssertNotNil(model.link("a"))
        transport.fail = false
        try await model.stop("a")
        XCTAssertNil(model.link("a"))
        XCTAssertTrue(store.values.isEmpty)
        transport.fail = true
        do { _ = try await model.start("b", payload: payload("B")); XCTFail("should throw") } catch {}
        XCTAssertNil(model.link("b"), "no link to a list that isn't there")
    }
}
