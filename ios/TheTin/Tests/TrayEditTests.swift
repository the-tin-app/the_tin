import XCTest
@testable import TheTin

/// Editing a card in the scan tray: the right card in place of a wrong scan, its count, its grade.
@MainActor
final class TrayEditTests: XCTestCase {
    private func card(_ id: String, rarity: String? = nil) -> CardRecord {
        CardRecord(id: id, setId: "ex6", number: "1", name: "Card \(id)", hp: nil, types: [], rarity: rarity,
                   artist: nil, imageBase: nil, imageUrl: nil, tcgplayerId: nil)
    }

    private func draft(_ id: String = "d", variant: CardVariant = .regular, qty: Int = 1,
                       price: Double? = 10) -> ScanDraft {
        ScanDraft(id: id, cardId: "ex6-58", variant: variant, condition: .nm, qty: qty,
                  addedAt: Date(timeIntervalSince1970: 1_000), priceUsdSnapshot: price)
    }

    // MARK: Wrong card

    func testChangingTheCardKeepsWhatIsAboutTheCardboard() {
        var d = draft(variant: .reverseHolo, qty: 3)
        d.condition = .lp
        d.acquiredVia = .pulled
        d.centering = Centering(left: 40, right: 20, top: 30, bottom: 60)
        d.plateFile = "d.jpg"
        d.language = "de"
        d.languageUnsure = true
        let before = d
        d.changeCard(to: card("ex6-59"), offered: [.regular, .reverseHolo])
        XCTAssertEqual(d.cardId, "ex6-59")
        XCTAssertNil(d.priceUsdSnapshot, "the old card's price must not sit under the new one")
        var expected = before
        expected.cardId = "ex6-59"
        expected.priceUsdSnapshot = nil
        XCTAssertEqual(d, expected)
    }

    func testAPrintingTheNewCardDoesNotComeInGoesBackToTheUsualOne() {
        var d = draft(variant: .reverseHolo)
        d.changeCard(to: card("a", rarity: "Rare Holo"), offered: [.regular, .holo])
        XCTAssertEqual(d.variant, .holo, "a holo rare's usual printing")

        var onlyHolo = draft(variant: .regular)
        onlyHolo.changeCard(to: card("b"), offered: [.holo])
        XCTAssertEqual(onlyHolo.variant, .holo, "the usual guess isn't sold either, so the one that is")
    }

    func testPickingTheSameCardChangesNothing() {
        var d = draft()
        d.changeCard(to: card("ex6-58"), offered: [.holo])
        XCTAssertEqual(d, draft())
    }

    /// The fixture lists no printings for a card, which is not the same as listing none it comes in.
    func testACardWithNoListedPrintingsKeepsTheOneChosen() throws {
        let store = try FixtureCatalog.make()
        var d = draft(variant: .firstEdition)
        d.changeCard(to: try XCTUnwrap(store.card(id: "sv1-25")), in: store)
        XCTAssertEqual(d.cardId, "sv1-25")
        XCTAssertEqual(d.variant, .firstEdition)
    }

    /// The swap happens on the row where it was, and the picture the centering lines sit on stays.
    func testUpdatingADraftKeepsItsPlaceAndItsPlate() {
        let store = ScanStagingStore.inMemory()
        var deleted: [String] = []
        store.deletePlate = { deleted.append($0) }
        var b = draft("b"); b.plateFile = "b.jpg"
        store.append(draft("a")); store.append(b); store.append(draft("c"))
        b.changeCard(to: card("x"), offered: [.regular])
        store.update(b)
        XCTAssertEqual(store.drafts.map(\.id), ["c", "b", "a"])
        XCTAssertEqual(store.drafts[1].cardId, "x")
        XCTAssertEqual(store.drafts[1].plateFile, "b.jpg")
        XCTAssertTrue(deleted.isEmpty)

        store.remove(id: "b")
        store.update(b)
        XCTAssertEqual(store.drafts.map(\.id), ["c", "a"], "a card that left the tray stays gone")
    }

    // MARK: Count and grade

    /// Raw 92.50, PSA 9 400, CGC 9.5 300. Nothing for PSA 7 or TAG.
    private var tables: TradePrices {
        var p = PriceRecord(cardId: "ex6-58", rawUsd: 92.5, rawEur: 85, psa9: 400,
                            rawPrinting: "Normal", asOf: "2026-12-26")
        p.slabs = [SlabPrice(key: "cgc9_5", label: "", usd: 300, salesCount: 4, lastSale: nil)]
        return TradePrices(prices: ["ex6-58": p])
    }

    private func slab(_ grade: Grade, _ grader: GradingCompany = .psa, label: String? = nil,
                      cert: String? = nil) -> ScanDraft {
        var d = draft()
        d.gradeValue = grade
        d.graderValue = grader
        d.gradeLabel = label
        d.certNumber = cert
        return d.settled
    }

    func testASlabCountsOnceAndARawCardCarriesNothingFromOne() {
        var d = draft(qty: 3)
        d.gradeValue = .psa9
        d.graderValue = .cgc
        d.gradeLabel = " 9.5 "
        d.certNumber = "  "
        XCTAssertEqual(d.settled.qty, 1)
        XCTAssertEqual(d.settled.gradeLabel, "9.5")
        XCTAssertNil(d.settled.certNumber)
        // Back to Raw before saving: the count typed earlier is still there, the slab isn't.
        d.gradeValue = nil
        XCTAssertEqual(d.settled, draft(qty: 3))
        // PSA is what no grader means, so it isn't written.
        XCTAssertNil(slab(.psa10).grader)
    }

    func testAMeasuredCardCountsOnce() {
        var d = draft(qty: 2)
        d.centering = Centering(left: 40, right: 20, top: 30, bottom: 60)
        XCTAssertTrue(d.isOneCard)
        XCTAssertEqual(d.settled.qty, 1)
    }

    func testTheTrayTotalAndCountAreOfCardsNotRows() {
        let store = ScanStagingStore.inMemory()
        store.append(draft("a", qty: 3, price: 10))
        store.append(draft("b", price: 2.5))
        XCTAssertEqual(store.cardCount, 4)
        XCTAssertEqual(store.totalUsd, 32.5, accuracy: 0.001)
    }

    func testTheTrayPricesASlabAsASlabAndACountAsACount() throws {
        func value(_ d: ScanDraft) -> Double? { tables.trayValue(d)?.only(.usd) }
        XCTAssertEqual(value(draft(qty: 3)), 277.5)
        XCTAssertEqual(tables.unitUsd(draft(qty: 3)), 92.5, "the snapshot is one copy's price")
        XCTAssertEqual(value(slab(.psa9)), 400)
        XCTAssertEqual(value(slab(.psa9, .cgc, label: "9.5")), 300)
        // No price for the grade: the same raw estimate the tin makes.
        XCTAssertEqual(value(slab(.psa9, .tag)), 92.5)
    }

    /// Said across a table, so nothing stands in for a grade that has no sale.
    func testShowModeAndTheTradeTableNeverPriceASlabAsARawCard() {
        XCTAssertEqual(tables.market(slab(.psa9))?.only(.usd), 400)
        XCTAssertEqual(tables.market(slab(.psa9, .cgc, label: "9.5"))?.only(.usd), 300)
        XCTAssertNil(tables.market(slab(.psa9, .tag)))
        XCTAssertNil(tables.market(slab(.psa7)))
        XCTAssertEqual(tables.market(draft(qty: 3))?.only(.usd), 92.5, "one of the three")
        XCTAssertNil(tables.lineValue(TradeLine(entry: slab(.psa7).entry(), copies: 1)))
    }

    /// Two slabs are two cards, each with its own row; raw copies keep their count.
    func testSlabsTakenInATradeLandInTheTrayAsSlabs() throws {
        let session = TradeSession(store: try FixtureCatalog.make())
        session.seedTheirSide(from: ShareList.Payload(k: .trade, i: [
            ShareList.Item(c: "swsh7-215", q: 2, g: "BGS 9.5"),
            ShareList.Item(c: "swsh7-215", q: 3, d: "LP")]))
        let drafts = session.plan().incomingDrafts
        XCTAssertEqual(drafts.map(\.qty), [1, 1, 3])
        XCTAssertEqual(Set(drafts.map(\.id)).count, 3)
        XCTAssertEqual(drafts[0].gradeValue, .psa9)
        XCTAssertEqual(drafts[1].graderValue, .bgs)
        XCTAssertEqual(drafts[1].gradeLabel, "9.5")
        XCTAssertNil(drafts[2].grade)
        XCTAssertEqual(drafts[2].condition, .lp)
    }

    // MARK: Filing

    func testASlabIsFiledAsASlabWithNoRawCondition() async throws {
        let repo = InMemoryCollectionRepository()
        let model = CollectionModel(repository: repo, store: try FixtureCatalog.make())
        let ok = await model.commitScan(slab(.psa9, .cgc, label: "9.5", cert: "4012345"), to: .tin)
        XCTAssertTrue(ok)
        let e = try XCTUnwrap(repo.entries.first)
        XCTAssertNil(e.condition)
        XCTAssertEqual(e.grade, "psa9")
        XCTAssertEqual(e.graderValue, .cgc)
        XCTAssertEqual(e.gradeLabel, "9.5")
        XCTAssertEqual(e.certNumber, "4012345")
        XCTAssertEqual(e.qty, 1)
    }

    func testARawCardIsFiledAsBeforeAtItsCount() async throws {
        let repo = InMemoryCollectionRepository()
        let model = CollectionModel(repository: repo, store: try FixtureCatalog.make())
        var d = draft(variant: .holo, qty: 3)
        d.acquiredVia = .pulled
        d.language = "de"
        _ = await model.commitScan(d, to: .tin)
        let e = try XCTUnwrap(repo.entries.first)
        var expected = CollectionEntry(id: e.id, cardId: "ex6-58", groupId: "", qty: 3, condition: "NM",
                                       grade: nil, pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                       addedAt: e.addedAt, variant: "holo", acquiredVia: "pulled")
        expected.language = "de"
        XCTAssertEqual(e, expected)
    }

    /// A CGC 9.5 is stored as a 9 whose label says 9.5, so beside a CGC 9 it must stay its own row.
    func testTwoSlabsWithDifferentLabelsAreNotTheSameCopy() {
        let nine = slab(.psa9, .cgc).entry(), half = slab(.psa9, .cgc, label: "9.5").entry()
        XCTAssertFalse(nine.isSameCopy(as: half))
        XCTAssertTrue(nine.isSameCopy(as: nine))
    }

    // MARK: The tray file

    func testATrayFromBeforeGradesStillLoads() throws {
        let json = """
        [{"id":"x","cardId":"ex6-58","variant":"holo","condition":"LP","qty":1,"addedAt":700000000,
          "priceUsdSnapshot":3,"acquiredVia":"pulled"}]
        """
        let d = try XCTUnwrap(JSONDecoder().decode([ScanDraft].self, from: Data(json.utf8)).first)
        XCTAssertEqual(d.condition, .lp)
        XCTAssertNil(d.gradeValue)
        XCTAssertFalse(d.isOneCard)
    }

    func testARawCardWritesNothingAboutSlabs() throws {
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft())) as? [String: Any])
        XCTAssertEqual(Set(raw.keys), ["id", "cardId", "variant", "condition", "qty", "addedAt", "priceUsdSnapshot"])
        let back = try JSONDecoder().decode(ScanDraft.self, from: JSONEncoder().encode(slab(.psa10, .tag, cert: "A1")))
        XCTAssertEqual(back, slab(.psa10, .tag, cert: "A1"))
    }
}
