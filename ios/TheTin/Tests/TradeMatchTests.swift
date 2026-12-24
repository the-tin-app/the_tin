import XCTest
@testable import TheTin

final class TradeMatchTests: XCTestCase {
    func entry(_ id: String, _ card: String, forTrade: Bool = false, sold: Bool = false, at: TimeInterval = 0) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: "", qty: 1, condition: "nm", grade: nil,
                                pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                addedAt: Date(timeIntervalSince1970: at))
        if forTrade { e.forTrade = true }
        if sold { e.soldAt = Date(timeIntervalSince1970: 1) }
        return e
    }
    func item(_ c: String, d: String? = nil) -> ShareList.Item { ShareList.Item(c: c, d: d) }

    func testBothHalvesInTheirOrder() {
        let r = TradeMatch.compute(
            theirWants: [item("w2"), item("w1"), item("nope")],
            theirTrades: [item("t2", d: "LP"), item("t9"), item("t1")],
            myEntries: [entry("a", "w1"), entry("b", "w2")],
            myWants: ["t1", "t2"])
        XCTAssertEqual(r.theyHaveYouWant.map(\.c), ["t2", "t1"])
        XCTAssertEqual(r.youHaveTheyWant.map(\.item.c), ["w2", "w1"])
        XCTAssertEqual(r.proposedTheirs.k, .trade)
        XCTAssertEqual(r.proposedTheirs.i.first?.d, "LP", "their condition carries into the trade")
        XCTAssertEqual(r.proposedYours, ["b", "a"])
    }

    func testOffersTheTradeMarkedCopyFirstAndNeverASoldOne() {
        let r = TradeMatch.compute(
            theirWants: [item("x"), item("gone")],
            theirTrades: [],
            myEntries: [entry("newest", "x", at: 30), entry("marked", "x", forTrade: true, at: 10),
                        entry("sold", "x", forTrade: true, sold: true, at: 50), entry("s2", "gone", sold: true)],
            myWants: [])
        XCTAssertEqual(r.youHaveTheyWant.count, 1)
        XCTAssertEqual(r.youHaveTheyWant[0].copies.map(\.id), ["marked", "newest"])
        XCTAssertTrue(r.youHaveTheyWant[0].markedForTrade)
        XCTAssertEqual(r.proposedYours, ["marked"])
    }

    func testDuplicatesInALinkCountOnceAndEmptyListsMatchNothing() {
        let r = TradeMatch.compute(theirWants: [item("x"), item("x")], theirTrades: [item("y"), item("y")],
                                   myEntries: [entry("a", "x")], myWants: ["y"])
        XCTAssertEqual(r.youHaveTheyWant.count, 1)
        XCTAssertEqual(r.theyHaveYouWant.count, 1)
        XCTAssertTrue(TradeMatch.compute(theirWants: [], theirTrades: [], myEntries: [entry("a", "x")], myWants: ["x"]).isEmpty)
    }

    // MARK: Resolving pasted links

    func testResolvesASnapshotLink() async throws {
        let url = try ShareList.link(kind: .want, items: [item("base1-4")]).url
        let payload = try await SharedLinkResolver.resolve("  \(url.absoluteString)\n", fetch: { _ in XCTFail("no fetch"); return nil })
        XCTAssertEqual(payload.k, .want)
        XCTAssertEqual(payload.i.map(\.c), ["base1-4"])
    }

    func testResolvesALivingLinkByDecryptingOnTheDevice() async throws {
        let link = LiveShare.newLink(kind: .trade)
        let blob = try LiveShare.seal(try ShareList.encodeRaw(ShareList.Payload(k: .trade, i: [item("sv1-1")])), for: link)
        var asked: String?
        let payload = try await SharedLinkResolver.resolve(link.url().absoluteString, fetch: { asked = $0; return blob })
        XCTAssertEqual(asked, link.id, "only the id is sent; the key stays here")
        XCTAssertEqual(payload.k, .trade)
        XCTAssertEqual(payload.i.map(\.c), ["sv1-1"])
    }

    func testReportsRevokedAndGarbageLinksDistinctly() async {
        let link = LiveShare.newLink(kind: .want)
        await assertFails(link.url().absoluteString, fetch: { _ in nil }, .gone)
        await assertFails(link.url().absoluteString, fetch: { _ in Data([1] + Array(repeating: 0, count: 40)) }, .unreadable)
        await assertFails("https://thetinapp.com/c/base1-4", .notALink)
        await assertFails("hello", .notALink)
        await assertFails("https://thetinapp.com/l?d=%%%", .unreadable)
    }

    private func assertFails(_ text: String, fetch: @escaping (String) async throws -> Data? = { _ in nil },
                             _ expected: SharedLinkResolver.Failure, line: UInt = #line) async {
        do {
            _ = try await SharedLinkResolver.resolve(text, fetch: fetch)
            XCTFail("expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? SharedLinkResolver.Failure, expected, line: line)
        }
    }
}
