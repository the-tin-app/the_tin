import XCTest
import GRDB
@testable import TheTin

/// Slabs valued at their own grader's price (`graded_price`, COPIES.md §3).
final class SlabPriceTests: XCTestCase {
    private func slab(_ key: String, _ usd: Double, label: String = "", sales: Int = 5,
                      last: String? = "2026-12-20") -> SlabPrice {
        SlabPrice(key: key, label: label, usd: usd, salesCount: sales, lastSale: last)
    }

    /// Raw 92.50 on the main printing "Holofoil"; PSA 9 400, PSA 10 505.
    private func price(_ slabs: [SlabPrice], rawPrinting: String? = "Holofoil") -> PriceRecord {
        var p = PriceRecord(cardId: "swsh7-215", rawUsd: 92.5, rawEur: 85, psa9: 400, psa10: 505,
                            rawPrinting: rawPrinting, asOf: "2026-12-26")
        p.slabs = slabs
        return p
    }

    private func copy(_ grader: GradingCompany, _ grade: Int, label: String? = nil, qty: Int = 1,
                      variant: CardVariant? = .holo) -> CollectionEntry {
        var e = CollectionEntry(id: UUID().uuidString, cardId: "swsh7-215", groupId: "", qty: qty,
                                condition: nil, grade: "psa\(grade)", pricePaid: nil, acquiredAt: nil,
                                acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0),
                                variant: variant?.rawValue)
        e.grader = grader == .psa ? nil : grader.rawValue
        e.gradeLabel = label
        return e
    }

    private func value(_ e: CollectionEntry, _ p: PriceRecord) -> Double? { GroupStats.entryValue(e, price: p) }

    // MARK: Own company, own grade

    func testATag10TakesTag10() {
        let p = price([slab("tag10", 700), slab("cgc10", 650)])
        XCTAssertEqual(value(copy(.tag, 10, qty: 2), p), 1400)
        XCTAssertTrue(GroupStats.isPricedExactly(copy(.tag, 10), price: p))
        XCTAssertEqual(copy(.tag, 10).slabPriceNote(p), "Valued at the TAG 10 price.")
    }

    func testCgc95WithAndWithoutItsRow() {
        let with = price([slab("cgc9_5", 300), slab("cgc9", 200), slab("cgc10", 650)])
        XCTAssertEqual(value(copy(.cgc, 9, label: "9.5"), with), 300)
        // No 9.5 row: never the 9, the 10 or PSA's — raw Near Mint.
        let without = price([slab("cgc9", 200), slab("cgc10", 650)])
        XCTAssertEqual(value(copy(.cgc, 9, label: "9.5"), without), 92.5)
        XCTAssertNil(copy(.cgc, 9, label: "9.5").slabPrice(in: without))
        XCTAssertEqual(copy(.cgc, 9, label: "9.5").slabPriceNote(without),
                       "Valued as a raw Near Mint copy: no CGC 9.5 sales yet.")
    }

    func testPristine10With994ReadsAsATenOfThatTier() {
        let e = copy(.tag, 10, label: "Pristine 10 · 994")
        XCTAssertEqual(e.slabGrade, 10)
        let own = price([slab("tag10", 700), slab("tag10", 900, label: "pristine")])
        XCTAssertEqual(value(e, own), 900)
        XCTAssertNil(e.slabPrice(in: own)?.standInFor)
        // No Pristine row: TAG's ordinary 10, marked.
        let ordinary = price([slab("tag10", 700)])
        XCTAssertEqual(value(e, ordinary), 700)
        XCTAssertEqual(e.slabPrice(in: ordinary)?.source, "TAG 10 price, no Pristine sales yet")
    }

    func testBlackLabelWithItsPriceOnlyTheOrdinaryTenAndNeither() {
        let e = copy(.bgs, 10, label: "Black Label 10")
        XCTAssertEqual(value(e, price([slab("bgs10", 1000), slab("bgs10", 5000, label: "blackLabel")])), 5000)
        let ordinary = price([slab("bgs10", 1000)])
        XCTAssertEqual(value(e, ordinary), 1000)
        XCTAssertEqual(e.slabPriceNote(ordinary), "Valued at the BGS 10 price, no Black Label sales yet.")
        // Neither: raw Near Mint, never PSA 10.
        let neither = price([slab("bgs9_5", 400)])
        XCTAssertEqual(value(e, neither), 92.5)
        XCTAssertTrue(e.slabPriceNote(neither)?.contains("raw Near Mint") == true)
    }

    func testGemMintIsTheOrdinaryTenNotAStandIn() {
        let e = copy(.cgc, 10, label: "Gem Mint 10")
        let p = price([slab("cgc10", 650)])
        XCTAssertEqual(value(e, p), 650)
        XCTAssertNil(e.slabPrice(in: p)?.standInFor)
        XCTAssertEqual(value(e, price([slab("cgc10", 650), slab("cgc10", 600, label: "gemMint")])), 600)
    }

    func testAReverseHoloCopyIsNotTheMainPrinting() {
        let p = price([slab("tag10", 700)])
        let reverse = copy(.tag, 10, variant: .reverseHolo)
        XCTAssertNil(reverse.slabPrice(in: p))
        XCTAssertEqual(value(reverse, p), 92.5)
        XCTAssertTrue(reverse.slabPriceNote(p)?.contains("main printing") == true)
        // No printing recorded, or a catalog that doesn't label one: the main printing.
        XCTAssertEqual(value(copy(.tag, 10, variant: nil), p), 700)
        XCTAssertEqual(value(copy(.tag, 10, variant: .reverseHolo), price([slab("tag10", 700)], rawPrinting: nil)), 700)
    }

    func testOtherStaysRawAndAceIsAGrader() {
        let p = price([slab("ace10", 300)])
        XCTAssertEqual(value(copy(.other, 10), p), 92.5)
        XCTAssertEqual(value(copy(.ace, 10), p), 300)
        XCTAssertEqual(GradingCompany.ace.label, "ACE")
        // A build before ACE reads it as Other: the decoder's fallback.
        XCTAssertEqual(try JSONDecoder().decode(GradingCompany.self, from: Data(#""zzz""#.utf8)), .other)
    }

    // MARK: PSA

    func testPsaWholeGradesAreUnchanged() {
        let p = price([slab("tag9", 999), slab("psa9_5", 450)])
        XCTAssertEqual(value(copy(.psa, 9), p), 400)
        XCTAssertEqual(value(copy(.psa, 10, qty: 2), p), 1010)
        XCTAssertNil(copy(.psa, 9).slabPrice(in: p))
        // A reverse holo PSA slab is still PSA's columns, as before.
        XCTAssertEqual(value(copy(.psa, 9, variant: .reverseHolo), p), 400)
    }

    func testPsaHalfGradesUseTheirRowElsePsaAsToday() {
        XCTAssertEqual(value(copy(.psa, 9, label: "9.5"), price([slab("psa9_5", 450)])), 450)
        XCTAssertEqual(value(copy(.psa, 9, label: "9.5"), price([])), 400)
    }

    // MARK: Changes

    func testChangeArrowsFollowThePriceTheSlabIsValuedAt() {
        let records = [DeltaRecord(kind: .raw, key: "", pct1d: 0.05, pct7d: nil, pct30d: nil),
                       DeltaRecord(kind: .psa, key: "9", pct1d: 0.30, pct7d: nil, pct30d: nil)]
        // Own price: no arrow (price_delta has PSA grades only).
        XCTAssertNil(GroupStats.unitDelta(copy(.tag, 9), records: records, price: price([slab("tag9", 250)])))
        // Raw-valued TAG 9: the raw copy's change, never PSA 9's.
        XCTAssertEqual(GroupStats.unitDelta(copy(.tag, 9), records: records, price: price([]))?.kind, .raw)
        // PSA 9 as always.
        XCTAssertEqual(GroupStats.unitDelta(copy(.psa, 9), records: records, price: price([]))?.key, "9")
    }

    func testMoversDoesNotShowPsasChangeForAnotherGrader() {
        let records = ["swsh7-215": [DeltaRecord(kind: .raw, key: "", pct1d: 0.10, pct7d: nil, pct30d: nil),
                                     DeltaRecord(kind: .psa, key: "9", pct1d: 0.50, pct7d: nil, pct30d: nil)]]
        let owned = price([slab("tag9", 250)])
        let s = Movers.summary(entries: [copy(.tag, 9)], prices: ["swsh7-215": owned],
                               deltasByCard: records, period: .d1)
        XCTAssertTrue(s.rows.isEmpty, "an own-priced TAG 9 has no change to report")
        let rawValued = Movers.summary(entries: [copy(.tag, 9)], prices: ["swsh7-215": price([])],
                                       deltasByCard: records, period: .d1)
        XCTAssertEqual(rawValued.rows.first?.impact ?? -1, 92.5 - 92.5 / 1.10, accuracy: 0.01)
    }

    // MARK: Totals, sold, euros

    func testTheTotalIsTheSumOfTheRows() {
        let p = price([slab("tag10", 700), slab("cgc9_5", 300), slab("bgs10", 1000)])
        let entries = [copy(.tag, 10, qty: 2), copy(.cgc, 9, label: "9.5"), copy(.bgs, 10, label: "Black Label"),
                       copy(.psa, 9), copy(.other, 8), copy(.tag, 10, variant: .reverseHolo)]
        let total = GroupStats.totalValue(entries: entries, prices: ["swsh7-215": p])
        let rows = entries.compactMap { value($0, p) }.reduce(0, +)
        XCTAssertEqual(total.total, rows, accuracy: 0.001)
        XCTAssertEqual(total.total, 1400 + 300 + 1000 + 400 + 92.5 + 92.5, accuracy: 0.001)
        let money = GroupStats.totalMoney(entries: entries, prices: ["swsh7-215": p], ctx: .dollars)
        XCTAssertEqual(money.total.only(.usd) ?? -1, rows, accuracy: 0.001)
    }

    func testASoldSlabIsValuedButNotHeld() {
        var sold = copy(.tag, 10)
        sold.soldAt = Date(timeIntervalSince1970: 100)
        sold.soldFor = 800
        let p = price([slab("tag10", 700)])
        // The value lookup works for a sold slab (the portfolio prices it until the sale)…
        XCTAssertEqual(value(sold, p), 700)
        let series = PortfolioHistory.series(entries: [sold], histories: [:], prices: ["swsh7-215": p],
                                             variantsByCard: [:], conditionsByCard: [:])
        // …but once sold it isn't held: what it went for is realised instead.
        XCTAssertEqual(series.points.last?.value, 0)
        XCTAssertEqual(series.points.last?.realised, 800)
    }

    func testEuroModeConvertsAndMarksSlabPrices() {
        let rate = ExchangeRate(usdPerEur: 1.25, date: "2026-12-24", fetchedAt: Date())
        let m = GroupStats.entryMoney(copy(.tag, 10), price: price([slab("tag10", 700)]),
                                      ctx: MoneyContext(display: .eur, rate: rate))
        XCTAssertEqual(m?.only(.eur), 560)
        XCTAssertEqual(m?.converted, true)
    }

    // MARK: The card page

    func testOldLastSalesAreDated() {
        let now = Date(timeIntervalSince1970: 1_798_243_200)   // 2026-12-26
        XCTAssertEqual(CardDetailView.slabFootnote(slab("tag10", 700, sales: 12, last: "2026-12-01"), now: now), "12 sales")
        let old = CardDetailView.slabFootnote(slab("tag10", 700, sales: 1, last: "2025-03-14"), now: now)
        XCTAssertTrue(old.hasPrefix("1 sale · last sale "), old)
        XCTAssertTrue(old.contains("2025"), old)
    }

    func testTheCardPageListsCompaniesWithPricesPsaFirst() {
        let p = price([slab("tag10", 700), slab("cgc9_5", 300), slab("psa8_5", 120), slab("zzz10", 1)])
        XCTAssertEqual(CardDetailView.gradedCompanies(p), [.psa, .cgc, .tag])
        XCTAssertEqual(CardDetailView.slabTiles(p, .psa).map(\.label), ["Grade 8.5"])
        let tiers = price([slab("tag10", 900, label: "pristine"), slab("tag10", 700), slab("tag9", 200)])
        XCTAssertEqual(CardDetailView.slabTiles(tiers, .tag).map(\.label), ["Grade 9", "Grade 10", "Grade 10 Pristine"])
    }

    func testPsaHalfGradesStandBetweenTheWholeOnes() {
        var p = PriceRecord(cardId: "swsh7-215", rawUsd: 92.5, rawEur: 85, psa2: 100, psa3: 150,
                            psa7: 300, psa8: 380, psa9: 400, psa10: 505, asOf: "2026-12-26")
        p.slabs = [slab("psa9_5", 450), slab("psa7_5", 350), slab("tag9_5", 1), slab("psa2_5", 120)]
        XCTAssertEqual(CardDetailView.gradedTiles(p, .psa).map(\.label),
                       ["Grade 2", "Grade 2.5", "Grade 3", "Grade 7", "Grade 7.5", "Grade 8",
                        "Grade 9", "Grade 9.5", "Grade 10"])
        XCTAssertEqual(CardDetailView.gradedTiles(p, .tag).map(\.label), ["Grade 9.5"])
    }

    // MARK: The catalog

    func testACatalogWithoutTheTableHasNoSlabPrices() throws {
        let store = try FixtureCatalog.make()
        XCTAssertEqual(try store.price(cardId: "swsh7-215")?.slabs, [])
        XCTAssertEqual(try store.prices(cardIds: ["swsh7-215"])["swsh7-215"]?.slabs, [])
    }

    func testTheCatalogReadsGradedPrice() throws {
        let path = try FixtureCatalog.copyToTemp()
        let q = try DatabaseQueue(path: path)
        try q.write { db in
            try db.execute(sql: """
            CREATE TABLE graded_price(card_id TEXT NOT NULL, grade TEXT NOT NULL, label TEXT NOT NULL,
              usd REAL NOT NULL, sales_count INTEGER NOT NULL, last_sale TEXT, PRIMARY KEY(card_id, grade, label)) WITHOUT ROWID;
            INSERT INTO graded_price VALUES ('swsh7-215','tag10','',700,4,'2026-12-20'),
                                            ('swsh7-215','tag10','pristine',900,2,NULL);
            """)
        }
        try q.close()
        let store = try CatalogStore(path: path)
        let one = try XCTUnwrap(try store.price(cardId: "swsh7-215"))
        XCTAssertEqual(Set(one.slabs.map(\.label)), ["", "pristine"])
        XCTAssertEqual(one.slabs.first { $0.label == "" }?.salesCount, 4)
        let many = try store.prices(cardIds: ["swsh7-215"])
        XCTAssertEqual(many["swsh7-215"]?.slabs.count, 2)
    }
}
