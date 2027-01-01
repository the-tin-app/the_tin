import XCTest
@testable import TheTin

/// One swipe back used to throw a whole trade away. It is kept now, so what matters is that it comes
/// back exactly as it was left, except where the tin has changed underneath it: a card you no longer
/// have must never be offered again.
@MainActor
final class UnfinishedTradeTests: XCTestCase {
    private let ray = "swsh7-215"
    private var store: CatalogStore!
    private var url: URL!

    override func setUpWithError() throws {
        store = try FixtureCatalog.make()
        url = FileManager.default.temporaryDirectory.appendingPathComponent("trade-\(UUID().uuidString)/unfinished.json")
    }
    override func tearDownWithError() throws {
        try store?.close()
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func owned(_ id: String, qty: Int = 1, sold: Bool = false) -> CollectionEntry {
        CollectionEntry(id: id, cardId: ray, groupId: "g1", qty: qty, condition: "NM", grade: nil,
                        pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                        addedAt: Date(timeIntervalSince1970: 0), soldAt: sold ? Date() : nil)
    }

    /// A session as a screen opened after a relaunch has it: the file read again, nothing in memory.
    private func reopened() -> TradeSession { TradeSession(store: store, drafts: UnfinishedTradeStore(url: url)) }

    /// Two of a ×3 and a single from you, a played reverse holo and a slab from them, cash both ways.
    private func build() -> TradeSession {
        let s = reopened()
        s.startOver()
        s.offer(owned("stack", qty: 3)); s.offer(owned("stack", qty: 3))
        s.offer(owned("one"))
        s.seedTheirSide(from: ShareList.Payload(k: .trade, i: [.init(c: ray, g: "CGC 10")]))
        s.request(cardId: ray, rarity: nil)
        let raw = s.theirs.lines[1].id
        s.setCondition(.lp, forTheirLine: raw)
        s.setVariant(.reverseHolo, forTheirLine: raw)
        s.setCopies(4, forTheirLine: raw)
        s.yours.cashUsd = 5
        s.theirs.cashUsd = 12.5
        return s
    }

    func testTheTradeComesBackAsItWasLeft() {
        let before = build()
        XCTAssertEqual(before.theirs.lines.count, 2)
        XCTAssertNotNil(before.theirs.lines[0].entry.gradeValue)

        let after = reopened()
        let kept = after.pickUp(owned: [owned("stack", qty: 3), owned("one")])
        XCTAssertNil(kept.changes)
        XCTAssertEqual(after.yours, before.yours)
        XCTAssertEqual(after.theirs, before.theirs)
        XCTAssertEqual(after.balance, before.balance, "priced again, not just listed")
    }

    func testCardsThatLeftTheTinComeOffAndAStackIsCapped() {
        _ = build()
        let s = reopened()
        // The single was sold; only one of the three is left.
        let kept = s.pickUp(owned: [owned("stack", qty: 1), owned("one", sold: true)])
        XCTAssertEqual(s.yours.lines.map(\.id), ["stack"])
        XCTAssertEqual(s.yours.lines.map(\.copies), [1])
        XCTAssertEqual([kept.gone, kept.fewer], [1, 1])
        XCTAssertEqual(kept.changes, "1 of your cards isn't in your tin any more, so it's off the table. "
                       + "You have fewer copies of 1 card now, so fewer are on the table.")
        XCTAssertEqual(s.theirs.cardCount, 5, "their side is theirs")
        XCTAssertEqual(s.plan().updatedEntries.map(\.qty), [1], "nothing more can leave than is there")
    }

    /// The reduced trade is not written back by looking at it: a tin that hasn't been read yet, or a
    /// restore halfway through, would otherwise empty your side for good.
    func testPickingUpDoesNotWrite() {
        let before = build()
        _ = reopened().pickUp(owned: [])
        let again = reopened()
        again.pickUp(owned: [owned("stack", qty: 3), owned("one")])
        XCTAssertEqual(again.yours, before.yours)
    }

    func testRemovingTheLastCardOrStartingOverClearsIt() {
        let s = build()
        s.startOver()
        XCTAssertTrue(s.yours.isEmpty && s.theirs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        s.offer(owned("one"))
        XCTAssertNotNil(UnfinishedTradeStore(url: url).trade)
        s.yours.remove(id: "one")
        XCTAssertNil(UnfinishedTradeStore(url: url).trade)
    }

    func testACompletedTradeIsNotOfferedAgainUnlessItIsUndone() {
        let s = build()
        s.finish()
        XCTAssertNil(UnfinishedTradeStore(url: url).trade)
        XCTAssertFalse(s.yours.isEmpty, "undoing shows the table as it was")
        s.keep()
        XCTAssertEqual(UnfinishedTradeStore(url: url).trade?.yours.count, 2)
    }

    /// A friend's link opens a second trade screen over the first. They share the kept trade, so the
    /// one underneath shows what happened on top rather than writing its own version back.
    func testAScreenUnderneathReadsWhatReplacedItsTrade() {
        let drafts = UnfinishedTradeStore(url: url)
        let below = TradeSession(store: store, drafts: drafts)
        below.offer(owned("one"))
        let above = TradeSession(store: store, drafts: drafts)
        above.startOver()
        above.seedTheirSide(from: ShareList.Payload(k: .trade, i: [.init(c: ray)]))
        below.pickUp(owned: [owned("one")])
        XCTAssertTrue(below.yours.isEmpty)
        XCTAssertEqual(below.theirs, above.theirs)
        above.finish()
        below.pickUp(owned: [owned("one")])
        XCTAssertTrue(below.theirs.isEmpty)
    }

    func testCashFollowsTheCurrencyItWasTypedIn() {
        var side = TradeSide(); side.cashUsd = 20
        let kept = UnfinishedTrade(yours: side, theirs: TradeSide(), currency: .eur)
        let rate = ExchangeRate(usdPerEur: 1.1, date: "2026-12-31", fetchedAt: Date())

        let same = kept.restored(owned: [], ctx: MoneyContext(display: .eur, rate: nil))
        XCTAssertEqual(same.yours.cashUsd, 20)
        XCTAssertNil(same.changes)
        let converted = kept.restored(owned: [], ctx: MoneyContext(display: .usd, rate: rate))
        XCTAssertEqual(converted.yours.cashUsd, 22, accuracy: 0.001)
        XCTAssertEqual(converted.changes, "The cash was typed in euros and is converted.")
        let unknown = kept.restored(owned: [], ctx: MoneyContext(display: .usd, rate: nil))
        XCTAssertEqual(unknown.yours.cashUsd, 0, "20 euros is not 20 dollars")
        XCTAssertEqual(unknown.changes, "The cash was typed in euros, so type it again.")
    }

    func testAnUnreadableFileIsNoTrade() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"yours\":3}".utf8).write(to: url)
        XCTAssertNil(UnfinishedTradeStore(url: url).trade)
    }
}
