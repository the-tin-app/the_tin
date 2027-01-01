import XCTest
@testable import TheTin

final class CSVRecordIteratorTests: XCTestCase {
    private func records(_ text: String) -> [[String]] {
        var it = CSVRecordIterator(text)
        var out: [[String]] = []
        while let r = it.next() { out.append(r) }
        return out
    }

    func testPlainRecordsLFAndCRLF() {
        XCTAssertEqual(records("a,b\r\nc,d\ne,f"), [["a", "b"], ["c", "d"], ["e", "f"]])
    }

    func testQuotedCommaAndEscapedQuotes() {
        XCTAssertEqual(records("\"a,b\",c\n\"say \"\"hi\"\"\",d"),
                       [["a,b", "c"], ["say \"hi\"", "d"]])
    }

    func testQuotedNewlineStaysInsideField() {
        XCTAssertEqual(records("\"line1\nline2\",x\n"), [["line1\nline2", "x"]])
    }

    func testBOMStripped() {
        XCTAssertEqual(records("\u{FEFF}a,b\n"), [["a", "b"]])
    }

    func testBlankLinesSkippedAndEmptyFieldsKept() {
        XCTAssertEqual(records("a,,c\n\n\nd,e,\n"), [["a", "", "c"], ["d", "e", ""]])
    }

    func testTrailingRecordWithoutNewline() {
        XCTAssertEqual(records("a,b"), [["a", "b"]])
    }

    func testDanglingQuoteSwallowsRemainderAsOneBadRecord() {
        // Malformed input: an unterminated quote makes the rest one field — one bad record
        // (reported by the importer's field-count check), not corruption of every later row.
        XCTAssertEqual(records("a,b\nc,\"oops\nd,e"), [["a", "b"], ["c", "oops\nd,e"]])
    }

    func testBareCRSeparatedRecords() {
        // Lone CR (not followed by LF) should be treated as a record separator
        XCTAssertEqual(records("a,b\rc,d\r"), [["a", "b"], ["c", "d"]])
    }

    func testBareCRFollowedByQuotedField() {
        // Lone CR immediately followed by a quoted field should preserve quote detection
        XCTAssertEqual(records("a,b\r\"c,c\",d"), [["a", "b"], ["c,c", "d"]])
    }
}

final class CatalogStoreTcgplayerIdTests: XCTestCase {
    func testCardByTcgplayerId() throws {
        let store = try FixtureCatalog.make()
        XCTAssertEqual(try store.card(tcgplayerId: 4)?.id, "sv1-25")   // fixture: Pikachu
        XCTAssertNil(try store.card(tcgplayerId: 424_242))
    }
}

final class CardMatcherTests: XCTestCase {
    private var matcher: CardMatcher!

    override func setUpWithError() throws {
        matcher = CardMatcher(store: try FixtureCatalog.make())
    }

    private func matchedId(_ row: ImportedRow) -> String? {
        if case .matched(let card) = matcher.match(row) { return card.id }
        return nil
    }

    private func reason(_ row: ImportedRow) -> String {
        if case .unmatched(let r) = matcher.match(row) { return r }
        return ""
    }

    func testCardIdAuthoritativeAndUnknownRejected() {
        XCTAssertEqual(matchedId(ImportedRow(cardId: "sv1-25")), "sv1-25")
        XCTAssertTrue(reason(ImportedRow(cardId: "nope-1")).contains("unknown card_id"))
    }

    func testTcgplayerIdPathThenSetNumberFallback() {
        var row = ImportedRow()
        row.tcgplayerId = 4                      // fixture: sv1-25 Pikachu
        XCTAssertEqual(matchedId(row), "sv1-25")

        var fallback = ImportedRow()
        fallback.tcgplayerId = 99_999            // unknown id → set+number rescue
        fallback.setName = "Evolving Skies"
        fallback.number = "215/203"
        XCTAssertEqual(matchedId(fallback), "swsh7-215")
    }

    func testSetNameNormalizationAndZeroPaddedPrintedNumber() {
        var row = ImportedRow()
        row.setName = "scarlet & violet"         // case + punctuation insensitive
        row.number = "025/198"                   // zero-padded printed form
        XCTAssertEqual(matchedId(row), "sv1-25")
    }

    func testPromoNumberKeepsLetters() {
        var row = ImportedRow()
        row.setName = "Evolving Skies"
        row.number = "TG20"
        XCTAssertEqual(matchedId(row), "swsh7-TG20")
    }

    func testNameFallbackWhenNumberMissing() {
        var row = ImportedRow()
        row.setName = "Evolving Skies"
        row.cardName = "Umbreon V"
        XCTAssertEqual(matchedId(row), "swsh7-94")
    }

    func testSetCodeTriedAgainstOurSetIds() {
        var row = ImportedRow()
        row.setCode = "SWSH7"                    // matches our set id, case-insensitively
        row.number = "94"
        XCTAssertEqual(matchedId(row), "swsh7-94")
    }

    func testUnknownSetAndNoMatchGiveReadableReasons() {
        var row = ImportedRow()
        row.setName = "Base Set"
        row.number = "4/102"
        XCTAssertTrue(reason(row).contains("set not found"))

        var miss = ImportedRow()
        miss.setName = "Evolving Skies"
        miss.number = "999"
        miss.cardName = "Missingno"
        XCTAssertTrue(reason(miss).contains("no match"))
    }
}

final class CSVImportCoreTests: XCTestCase {
    private var matcher: CardMatcher!

    override func setUpWithError() throws {
        matcher = CardMatcher(store: try FixtureCatalog.make())
    }

    func testEmptyFileThrows() {
        XCTAssertThrowsError(try CollectionCSVImport.importCSV("", matcher: matcher)) {
            XCTAssertEqual($0 as? CollectionCSVImport.ImportError, .emptyFile)
        }
    }

    func testUnrecognizedHeaderThrows() {
        XCTAssertThrowsError(try CollectionCSVImport.importCSV("foo,bar\n1,2\n", matcher: matcher)) {
            XCTAssertEqual($0 as? CollectionCSVImport.ImportError, .unrecognizedFormat)
        }
    }

    func testWishlistExportIsNotImportableAsOwnedCards() {
        // Wishlist header has card_id but no qty — must NOT be swallowed by the Tin format.
        let csv = CollectionCSV.wishlistHeader.joined(separator: ",") + "\nsv1-25,Pikachu,sv1,S,25,1.00,2026-07-13\n"
        XCTAssertThrowsError(try CollectionCSVImport.importCSV(csv, matcher: matcher)) {
            XCTAssertEqual($0 as? CollectionCSVImport.ImportError, .unrecognizedFormat)
        }
    }

    func testRowCapThrowsClearError() {
        // Rows are "," (2 empty fields) — skipped cheaply without touching the catalog.
        let csv = "card_id,qty\n" + String(repeating: ",\n", count: CollectionCSVImport.rowCap + 1)
        XCTAssertThrowsError(try CollectionCSVImport.importCSV(csv, matcher: matcher)) {
            XCTAssertEqual($0 as? CollectionCSVImport.ImportError, .tooManyRows)
        }
    }

    func testTinRoundTripExportThenImport() throws {
        let original = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "g1", qty: 2,
                                       condition: "LP", grade: "psa10", pricePaid: 1234.5,
                                       acquiredAt: Date(timeIntervalSince1970: 1_700_000_000),
                                       acquiredFrom: "trade, local show",
                                       addedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                       variant: "reverseHolo", forTrade: true)
        let store = try FixtureCatalog.make()
        let cards = Dictionary(uniqueKeysWithValues: try store.cards(ids: ["swsh7-215"]).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        let group = CardGroup(id: "g1", name: "Binder", sortOrder: 0, createdAt: Date())
        let csv = CollectionCSV.export(entries: [original], groups: [group],
                                       cards: cards, sets: sets, prices: [:])
        // Feed the exported bytes straight back (BOM included — the iterator strips it).
        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: matcher)
        XCTAssertEqual(result.formatName, "The Tin")
        XCTAssertFalse(result.experimental)
        XCTAssertTrue(result.skipped.isEmpty)
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, original.cardId)
        XCTAssertEqual(e.qty, original.qty)
        XCTAssertEqual(e.condition, original.condition)
        XCTAssertEqual(e.grade, original.grade)
        XCTAssertEqual(e.variant, original.variant)
        XCTAssertEqual(e.pricePaid, original.pricePaid)
        XCTAssertEqual(e.acquiredAt, original.acquiredAt)
        XCTAssertEqual(e.acquiredFrom, original.acquiredFrom)
        XCTAssertEqual(e.addedAt, original.addedAt)
        XCTAssertEqual(e.isForTrade, true, "the trade flag must survive a round trip")
        XCTAssertEqual(e.groupId, "")   // caller re-homes into the "Imported …" divider
    }

    /// A SOLD copy must come back sold.
    ///
    /// The Tin's own format is headed "lossless round-trip", and a card returning as owned has
    /// silently undone a sale: the copy re-enters the tin, re-enters the portfolio total, and the
    /// price it realised is gone. Export has always written `sold_at`/`sold_for`; the card
    /// importer simply never read them back.
    ///
    /// Found on a device 2026-07-29, not by this suite — re-importing a real export and diffing
    /// against a second device showed 111 of 112 rows were exact copies and the sold one was not.
    /// Deliberately Tin-format only: a TCGplayer or Dex export has no sold concept, so those
    /// paths still leave the fields nil.
    func testTinRoundTripKeepsACardSold() throws {
        let original = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "g1", qty: 1,
                                       condition: "NM", grade: nil, pricePaid: 300,
                                       acquiredAt: nil, acquiredFrom: nil,
                                       addedAt: Date(timeIntervalSince1970: 0), variant: "holo",
                                       soldAt: Date(timeIntervalSince1970: 86_400), soldFor: 420)
        let store = try FixtureCatalog.make()
        let cards = Dictionary(uniqueKeysWithValues: try store.cards(ids: ["swsh7-215"]).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        let group = CardGroup(id: "g1", name: "Binder", sortOrder: 0, createdAt: Date())
        let csv = CollectionCSV.export(entries: [original], groups: [group],
                                       cards: cards, sets: sets, prices: [:])

        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: matcher)

        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.soldAt, original.soldAt, "a sold copy must not come back owned")
        XCTAssertEqual(e.soldFor, original.soldFor, "the sale price must survive the round trip")
        XCTAssertTrue(e.isSold)
        // The cost basis rides along, so profit on the re-imported row is still computable.
        XCTAssertEqual(e.pricePaid, 300)
    }

    // MARK: What's on the slab

    /// Three graders with their own words for a 10, one of them paid for in euros, plus a PSA slab
    /// saved before graders were recorded.
    private func slabs() -> [CollectionEntry] {
        func slab(_ id: String, _ grade: String, _ grader: String?, _ label: String?, _ cert: String?,
                  fee: Double?, paid: Double? = nil, currency: Currency = .usd) -> CollectionEntry {
            CollectionEntry(id: id, cardId: "swsh7-215", groupId: "", qty: 1, condition: nil, grade: grade,
                            pricePaid: paid, gradingFeeUsd: fee, acquiredAt: nil, acquiredFrom: nil,
                            addedAt: Date(timeIntervalSince1970: 0), variant: "holo", grader: grader,
                            gradeLabel: label, certNumber: cert, currency: currency.stored)
        }
        return [slab("cgc", "psa10", "cgc", "Pristine 10", "0042-118, A", fee: 25.5, paid: 1234.56),
                slab("bgs", "psa9", "bgs", "9.5", "0011223344", fee: nil),
                slab("tag", "psa10", "tag", "Pristine 10 \u{00B7} 994", "T1234", fee: 19.99, paid: 1200.5, currency: .eur),
                slab("fee", "psa8", "ace", nil, nil, fee: 15, currency: .eur),
                slab("psa", "psa10", nil, nil, nil, fee: nil)]
    }

    private func exported(_ entries: [CollectionEntry], usdPerEur: Double? = 1.1) throws -> String {
        let store = try FixtureCatalog.make()
        let cards = Dictionary(uniqueKeysWithValues: try store.cards(ids: ["swsh7-215"]).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        return String(decoding: CollectionCSV.export(entries: entries, groups: [], cards: cards, sets: sets,
                                                     prices: [:], usdPerEur: usdPerEur), as: UTF8.self)
    }

    /// A CGC 10 used to come back as a PSA 10, at a PSA 10's price.
    func testTinRoundTripKeepsTheSlab() throws {
        // With no rate the dollar columns of a euro copy are blank; what was typed still comes back.
        for rate in [1.1, nil] as [Double?] {
            let result = try CollectionCSVImport.importCSV(try exported(slabs(), usdPerEur: rate), matcher: matcher)
            XCTAssertTrue(result.skipped.isEmpty)
            XCTAssertEqual(result.entries.count, slabs().count)
            for (back, original) in zip(result.entries, slabs()) {
                var same = back
                (same.id, same.groupId) = (original.id, original.groupId)
                XCTAssertEqual(same, original)
            }
        }
    }

    func testExportNamesTheGraderAndWritesAmountsTheSameInEveryLanguage() throws {
        var records = CSVRecordIterator(try exported(slabs()))
        let header = HeaderIndex(try XCTUnwrap(records.next()))
        var rows: [[String]] = []
        while let r = records.next() { rows.append(r) }
        func column(_ name: String) -> [String?] { rows.map { header.value(name, in: $0) } }
        XCTAssertEqual(column("grader"), ["cgc", "bgs", "tag", "ace", "psa"])
        XCTAssertEqual(column("grading_fee"), ["25.50", nil, "21.99", "16.50", nil])
        XCTAssertEqual(column("grading_fee_typed"), [nil, nil, "19.99", "15.00", nil])
        XCTAssertEqual(column("amounts_currency"), [nil, nil, "EUR", "EUR", nil])
    }

    /// An app before these columns looks its own up by name and never at one it doesn't know. To
    /// that app the new file is the old file with five strangers at the end, so the same rows must
    /// come in as if the strangers weren't there.
    func testAnAppThatDoesNotKnowTheSlabColumnsReadsTheFileAsBefore() throws {
        var records = CSVRecordIterator(try exported(slabs()))
        var strangers: [[String]] = [], cut: [[String]] = []
        while let r = records.next() {
            strangers.append(strangers.isEmpty ? r.dropLast(5) + (1...5).map { "unknown_\($0)" } : r)
            cut.append(Array(r.dropLast(5)))
        }
        let now = Date(timeIntervalSince1970: 0)
        let read = try [strangers, cut].map {
            try CollectionCSVImport.importCSV(CollectionCSV.write($0), matcher: matcher, now: now)
        }
        for result in read {
            XCTAssertEqual(result.formatName, "The Tin")
            XCTAssertTrue(result.skipped.isEmpty)
            XCTAssertEqual(result.entries.map(\.grade), slabs().map(\.grade))
            XCTAssertEqual(result.entries.map(\.pricePaid), slabs().map(\.pricePaid))
            // An older file says nothing about the slab, and reads as it always did.
            XCTAssertTrue(result.entries.allSatisfy {
                $0.grader == nil && $0.gradeLabel == nil && $0.certNumber == nil && $0.gradingFeeUsd == nil
            })
        }
    }

    func testAGraderTypedByHandIsRead() {
        XCTAssertEqual(CSVField.grader("CGC"), "cgc")
        XCTAssertNil(CSVField.grader("PSA"))
        XCTAssertNil(CSVField.grader(nil))
        XCTAssertEqual(CSVField.grader("Somebody New"), "other", "never PSA, whose prices it would take")
    }

    /// The round trip the importer used to apologise for. Export a sealed product, feed the bytes
    /// straight back, and quantity, cost basis, provenance and sold state all survive — matched by
    /// `tcgplayer_id`, so it's exact rather than a name guess.
    func testTinRoundTripCarriesSealedProducts() throws {
        let store = try FixtureCatalog.makeWithSealed()
        let sealedMatcher = CardMatcher(store: store)
        let products = Dictionary(uniqueKeysWithValues:
            try store.allSealedProducts().map { ($0.tcgplayerId, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        let original = SealedEntry(id: "s1", productId: FixtureCatalog.sealedBoosterBoxId, qty: 3,
                                   pricePaid: 1350,
                                   acquiredAt: Date(timeIntervalSince1970: 1_700_000_000),
                                   acquiredFrom: "trade, local show",
                                   acquiredVia: AcquiredVia.bought.rawValue,
                                   addedAt: Date(timeIntervalSince1970: 1_750_000_000))
        let sold = SealedEntry(id: "s2", productId: FixtureCatalog.sealedETBId, qty: 1,
                               pricePaid: 50, addedAt: Date(timeIntervalSince1970: 0),
                               soldAt: Date(timeIntervalSince1970: 1_760_000_000), soldFor: 80)

        let csv = CollectionCSV.export(entries: [], groups: [], cards: [:], sets: sets, prices: [:],
                                       sealed: [original, sold], sealedProducts: products)
        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: sealedMatcher)

        XCTAssertEqual(result.formatName, "The Tin")
        XCTAssertTrue(result.skipped.isEmpty)
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertEqual(result.sealed.count, 2)

        let box = try XCTUnwrap(result.sealed.first { $0.productId == original.productId })
        XCTAssertEqual(box.qty, original.qty)
        XCTAssertEqual(box.pricePaid, original.pricePaid)
        XCTAssertEqual(box.acquiredAt, original.acquiredAt)
        XCTAssertEqual(box.acquiredFrom, original.acquiredFrom)   // survives the comma + quoting
        XCTAssertEqual(box.acquiredVia, original.acquiredVia)
        XCTAssertEqual(box.addedAt, original.addedAt)
        XCTAssertFalse(box.isSold)

        // A box you've already flipped keeps what it cost AND what it realised — the whole reason
        // the row survives the sale instead of being deleted.
        let gone = try XCTUnwrap(result.sealed.first { $0.productId == sold.productId })
        XCTAssertEqual(gone.soldAt, sold.soldAt)
        XCTAssertEqual(gone.soldFor, 80)
        XCTAssertEqual(gone.pricePaid, 50)
        XCTAssertTrue(gone.isSold)
    }

    /// A sealed row whose product this catalog doesn't carry must not take the card path and be
    /// reported as a missing card_id — it's a sealed product we can't place, and says so.
    func testSealedRowWithUnknownProductIdIsReportedAsSealed() throws {
        let csv = "card_id,name,qty,tcgplayer_id\n,Mystery Box,1,999999\n"
        let result = try CollectionCSVImport.importCSV(
            csv, matcher: CardMatcher(store: try FixtureCatalog.makeWithSealed()))
        XCTAssertTrue(result.sealed.isEmpty)
        XCTAssertTrue(try XCTUnwrap(result.skipped.first).reason.contains("not in the catalog"))
    }

    /// Files exported before `for_trade` existed have no such column. They must import exactly as
    /// they always did — unflagged, not rejected.
    func testTinImportWithoutForTradeColumnDefaultsToUnflagged() throws {
        let csv = "card_id,name,number,set_name,qty\nswsh7-215,,,,1\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        XCTAssertEqual(result.formatName, "The Tin")
        XCTAssertEqual(result.entries.first?.forTrade, nil)
        XCTAssertEqual(result.entries.first?.isForTrade, false)
    }

    func testUnknownCardIdAndMalformedRowSkippedWithReasons() throws {
        let csv = "card_id,qty\nsv1-25,1\nbogus-9,1\nsv1-1\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        XCTAssertEqual(result.entries.map(\.cardId), ["sv1-25"])
        XCTAssertEqual(result.skipped.count, 2)
        XCTAssertTrue(result.skipped[0].reason.contains("unknown card_id"))
        XCTAssertTrue(result.skipped[1].reason.contains("malformed"))   // 1 of 2 columns
        XCTAssertEqual(result.summary, "1 cards imported, 2 rows skipped.")
    }

    func testSkippedRowsCSVHasOriginalRowPlusReason() throws {
        let result = try CollectionCSVImport.importCSV("card_id,qty\nbogus-9,1\n", matcher: matcher)
        let out = String(decoding: CollectionCSVImport.skippedRowsCSV(result).dropFirst(3),
                         as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(out[0], "card_id,qty,skip_reason")
        XCTAssertTrue(out[1].hasPrefix("bogus-9,1,"))
    }

    /// The source survives export → import, like every other recorded fact about a copy.
    func testAcquisitionSourceRoundTrips() throws {
        let original = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "", qty: 1,
                                       condition: "NM", grade: nil, pricePaid: nil,
                                       acquiredAt: nil, acquiredFrom: nil,
                                       addedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                       variant: "regular",
                                       acquiredVia: AcquiredVia.pulled.rawValue)
        let store = try FixtureCatalog.make()
        let cards = Dictionary(uniqueKeysWithValues: try store.cards(ids: ["swsh7-215"]).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        let csv = CollectionCSV.export(entries: [original], groups: [],
                                       cards: cards, sets: sets, prices: [:])
        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: matcher)
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.acquiredViaValue, .pulled)
    }

    /// An unrecognised value reads as "not recorded" and the row is KEPT. A provenance label is
    /// not worth failing an import over — the card is the point.
    func testUnknownAcquisitionSourceKeepsTheRow() throws {
        let csv = "card_id,qty,condition,acquired_via\r\nswsh7-215,1,NM,inherited-from-an-uncle\r\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        XCTAssertEqual(result.entries.count, 1, "the card must survive an unreadable source")
        XCTAssertNil(try XCTUnwrap(result.entries.first).acquiredVia)
        XCTAssertTrue(result.skipped.isEmpty)
    }

    /// A file exported before the column existed imports unchanged.

    /// Our own export must come back as the SAME tin, dividers and all — that is what makes an
    /// export/import a device migration rather than a card dump. The `divider` column has always
    /// been written and was never read (fixed 2026-07-27, after a phone→iPad move landed every
    /// card in one "Imported" pile).
    func testTinExportRoundTripsDividerNames() throws {
        let inBinder = CollectionEntry(id: "e1", cardId: "swsh7-215", groupId: "g1", qty: 1,
                                       condition: "NM", grade: nil, pricePaid: nil, acquiredAt: nil,
                                       acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                       variant: "regular")
        let loose = CollectionEntry(id: "e2", cardId: "swsh7-215", groupId: "", qty: 1,
                                    condition: "LP", grade: nil, pricePaid: nil, acquiredAt: nil,
                                    acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                    variant: "regular")
        let store = try FixtureCatalog.make()
        let cards = Dictionary(uniqueKeysWithValues: try store.cards(ids: ["swsh7-215"]).map { ($0.id, $0) })
        let sets = Dictionary(uniqueKeysWithValues: try store.sets().map { ($0.id, $0) })
        let group = CardGroup(id: "g1", name: "Binder", sortOrder: 0, createdAt: Date())
        let csv = CollectionCSV.export(entries: [inBinder, loose], groups: [group],
                                       cards: cards, sets: sets, prices: [:])

        let result = try CollectionCSVImport.importCSV(String(decoding: csv, as: UTF8.self),
                                                       matcher: matcher)
        XCTAssertTrue(result.carriesDividers, "our own format records dividers")
        XCTAssertEqual(result.entries.count, 2)
        let names = result.entries.map { result.dividerByEntryId[$0.id] }
        XCTAssertEqual(Set(names.compactMap { $0 }), ["Binder", ""],
                       "a filed card keeps its divider; an unfiled one stays unfiled")
    }

    /// A third-party CSV has no divider column, and must NOT be mistaken for one of ours — those
    /// still land in a single dated divider for the user to re-file.
    func testForeignCSVCarriesNoDividers() throws {
        let csv = "card_id,qty,condition\r\nswsh7-215,1,NM\r\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        XCTAssertFalse(result.carriesDividers, "no divider column means no divider information")
        XCTAssertTrue(result.dividerByEntryId.isEmpty)
    }

    func testImportWithoutTheAcquisitionSourceColumn() throws {
        let csv = "card_id,qty,condition\r\nswsh7-215,1,NM\r\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        XCTAssertNil(try XCTUnwrap(result.entries.first).acquiredVia)
    }
}

final class CollectrImportTests: XCTestCase {
    private var matcher: CardMatcher!

    override func setUpWithError() throws {
        matcher = CardMatcher(store: try FixtureCatalog.make())
    }

    /// Verbatim 16-column Collectr header, WITH the dated Market Price quirk baked in.
    private let header = "Portfolio Name,Category,Set,Product Name,Card Number,Rarity,Variance,"
        + "Grade,Card Condition,Average Cost Paid,Quantity,Market Price (2026-01-15),"
        + "Price Override,Watchlist,Date Added,Notes"

    private func run(_ rows: [String], header: String? = nil) throws -> CollectionCSVImport.Result {
        let text = ([header ?? self.header] + rows).joined(separator: "\n") + "\n"
        return try CollectionCSVImport.importCSV(text, matcher: matcher)
    }

    func testDetectionAndFullRowWithMoneyAndDateQuirks() throws {
        let result = try run([#"Main,Pokemon,Evolving Skies,Rayquaza VMAX,215/203,Secret Rare,Holofoil,Ungraded,Near Mint,"$1,234.56",2,$505.00,,No,2026-01-10,from grandma"#])
        XCTAssertEqual(result.formatName, "Collectr")
        XCTAssertFalse(result.experimental)
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, "swsh7-215")            // set name + printed number, no IDs
        XCTAssertEqual(e.qty, 2)
        XCTAssertEqual(e.variant, CardVariant.holo.rawValue)
        XCTAssertEqual(e.condition, "NM")
        XCTAssertNil(e.grade)                            // Ungraded
        XCTAssertEqual(e.pricePaid, 1234.56)             // "$1,234.56"
        XCTAssertEqual(e.acquiredFrom, "from grandma")   // Notes column
        // Date Added "2026-01-10" parsed as a UTC day.
        var comps = DateComponents(year: 2026, month: 1, day: 10)
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(identifier: "UTC")
        XCTAssertEqual(e.addedAt, comps.date)
    }

    func testPSAGradeMapsAndCGCBecomesNote() throws {
        // Second row's Category uses the accented "Pokémon" — must still pass the filter.
        let result = try run([
            "Main,Pokemon,Evolving Skies,Rayquaza VMAX,215/203,,Holofoil,PSA 10,Near Mint,$400,1,$505,,No,2026-01-10,",
            "Main,Pokémon,Scarlet & Violet,Pikachu,25/198,,Normal,CGC 9.5,Near Mint,$50,1,$60,,No,2026-01-10,",
        ])
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(result.entries[0].grade, "psa10")
        XCTAssertNil(result.entries[1].grade)
        XCTAssertEqual(result.entries[1].acquiredFrom, "Grade: CGC 9.5")   // preserved, not dropped
        XCTAssertEqual(result.entries[1].variant, CardVariant.regular.rawValue)
    }

    /// Runs against a fixture that HAS a `sealed_product` table — the shipped one doesn't, so a
    /// matcher over it could never resolve a sealed row.
    private func runSealed(_ rows: [String]) throws -> CollectionCSVImport.Result {
        let text = ([header] + rows).joined(separator: "\n") + "\n"
        return try CollectionCSVImport.importCSV(
            text, matcher: CardMatcher(store: try FixtureCatalog.makeWithSealed()))
    }

    /// A Collectr row with no Card Number is a sealed product. It used to be skipped with an
    /// apology; it now imports, matched on the product name because Collectr carries no ids.
    func testSealedEmptyNumberImportsByName() throws {
        let result = try runSealed([
            "Main,Pokemon,Evolving Skies,Evolving Skies Booster Box,,,Normal,Ungraded,Near Mint,$400,2,$150,,No,2026-01-10,from grandma",
        ])
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertTrue(result.skipped.isEmpty)
        let box = try XCTUnwrap(result.sealed.first)
        XCTAssertEqual(box.productId, FixtureCatalog.sealedBoosterBoxId)
        XCTAssertEqual(box.qty, 2)
        XCTAssertEqual(box.pricePaid, 400)
        XCTAssertEqual(box.acquiredFrom, "from grandma")
        XCTAssertEqual(result.summary, "0 cards imported, 0 rows skipped. 1 sealed product imported.")
    }

    /// An unrecognised sealed product is still skipped — with a reason you can read in
    /// skipped-rows.csv, rather than being quietly matched to something else.
    func testUnknownSealedProductIsSkippedWithAReason() throws {
        let result = try runSealed([
            "Main,Pokemon,Evolving Skies,Nonexistent Mega Box,,,Normal,Ungraded,Near Mint,$1,1,$2,,No,2026-01-10,",
        ])
        XCTAssertTrue(result.sealed.isEmpty)
        XCTAssertTrue(try XCTUnwrap(result.skipped.first).reason.contains("not in the catalog"))
    }

    /// Two sets sell a product under the same name. The set narrows it; with no usable set the
    /// matcher refuses rather than guessing — the wrong booster box is worse than a visible skip.
    func testAmbiguousSealedNameIsNarrowedBySetAndOtherwiseRefused() throws {
        let name = FixtureCatalog.sealedAmbiguousName
        let result = try runSealed([
            "Main,Pokemon,Evolving Skies,\(name),,,Normal,Ungraded,Near Mint,$40,1,$40,,No,2026-01-10,",
            "Main,Pokemon,Not A Real Set,\(name),,,Normal,Ungraded,Near Mint,$40,1,$40,,No,2026-01-10,",
        ])
        XCTAssertEqual(result.sealed.map(\.productId), [600_001])   // narrowed to swsh7
        XCTAssertTrue(try XCTUnwrap(result.skipped.first).reason.contains("ambiguous"))
    }

    func testNonPokemonCategorySkipped() throws {
        let result = try run(["Main,Magic,Alpha,Black Lotus,1/100,,Normal,Ungraded,Near Mint,$1,1,$2,,No,2026-01-10,"])
        XCTAssertTrue(result.skipped[0].reason.contains("non-Pokémon"))
    }

    func testJPMarkerSkippedWhenNoLanguageColumn() throws {
        let result = try run(["Main,Pokemon,Scarlet & Violet (JP),Pikachu (JP),25/102,,Normal,Ungraded,Near Mint,$10,1,$20,,No,2026-01-10,"])
        XCTAssertTrue(result.skipped[0].reason.contains("Japanese"))
    }

    func testOptionalLanguageColumnReadByNameAndMasterBallVariance() throws {
        // Newer exports append Language — columns MUST be read by name, not position.
        let result = try run([
            "Main,Pokemon,Scarlet & Violet,Pikachu,25/198,,Reverse Holofoil,Ungraded,Lightly Played,$5,1,$6,,No,2026-01-10,,Japanese",
            "Main,Pokemon,Scarlet & Violet,Pikachu,25/198,,Master Ball Reverse Holo,Ungraded,Lightly Played,$5,3,$6,,No,2026-01-10,,English",
        ], header: header + ",Language")
        // Japanese is still a language the app can't show or price, so it still skips, by name.
        XCTAssertTrue(result.skipped[0].reason.contains("language not supported (Japanese)"))
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.qty, 3)
        XCTAssertNil(e.language)   // English is never written
        XCTAssertEqual(e.variant, CardVariant.reverseHolo.rawValue)   // Master Ball → reverse holo
        XCTAssertEqual(e.condition, "LP")
    }
}

final class TCGplayerImportTests: XCTestCase {
    private var matcher: CardMatcher!

    override func setUpWithError() throws {
        matcher = CardMatcher(store: try FixtureCatalog.make())
    }

    /// Verbatim header + first data row of the public sample
    /// (github.com/pmerrild/ptcg_collection fixtures/TCGplayerCardList.csv).
    private let header = "Quantity,Name,Simple Name,Set,Card Number,Set Code,Printing,Condition,"
        + "Language,Rarity,Product ID,SKU,Price,Price Each"
    private let publicRow = "5,Water Energy,Water Energy,Base Set,102/102,BS,Normal,Near Mint,"
        + "English,Common,42350,460401,$1.65,$0.33"

    private func run(_ rows: [String]) throws -> CollectionCSVImport.Result {
        try CollectionCSVImport.importCSV(([header] + rows).joined(separator: "\n") + "\n",
                                          matcher: matcher)
    }

    func testVerbatimPublicSampleRowParses() throws {
        // The verbatim public row: Base Set / product 42350 aren't in the test catalog, so it
        // must land in skipped with a set-not-found reason — proving the row itself parses.
        let result = try run([publicRow])
        XCTAssertEqual(result.formatName, "TCGplayer Card List")
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertTrue(result.skipped[0].reason.contains("set not found"))
    }

    func testProductIdMatchesTcgplayerIdDirectly() throws {
        // Same shape as the public row, Product ID pointed at fixture card sv1-25 (id 4).
        let result = try run(["3,Pikachu,Pikachu,Scarlet & Violet,025/198,SVI,Reverse Holofoil,Lightly Played,English,Common,4,460401,$1.65,$0.33"])
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, "sv1-25")
        XCTAssertEqual(e.qty, 3)
        XCTAssertEqual(e.variant, CardVariant.reverseHolo.rawValue)   // full-word Printing
        XCTAssertEqual(e.condition, "LP")                             // full-word Condition
        XCTAssertNil(e.pricePaid)   // Price/Price Each are market prices, never cost paid
    }

    func testMissingProductIdFallsBackToSetPlusZeroPaddedNumber() throws {
        let result = try run(["1,Rayquaza VMAX,Rayquaza VMAX,Evolving Skies,215/203,EVS,Holofoil,Near Mint,English,Secret Rare,,999,$505.00,$505.00"])
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, "swsh7-215")
        XCTAssertEqual(e.variant, CardVariant.holo.rawValue)
        XCTAssertEqual(e.condition, "NM")
    }

    /// German, Italian, French, Spanish and Portuguese copies import and keep their language.
    func testSupportedLanguageRowImportsWithItsLanguage() throws {
        let result = try run(["2,Pikachu,Pikachu,Scarlet & Violet,025/198,SVI,Normal,Near Mint,German,Common,4,1,$1,$1"])
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, "sv1-25")
        XCTAssertEqual(e.language, "de")
        XCTAssertTrue(result.skipped.isEmpty)
    }

    func testNonEnglishRowSkipped() throws {
        let result = try run(["1,Pikachu,Pikachu,Scarlet & Violet,025/198,SVI,Normal,Near Mint,Japanese,Common,4,1,$1,$1"])
        XCTAssertTrue(result.skipped[0].reason.contains("language not supported (Japanese)"))
    }
}

final class TCGCollectorImportTests: XCTestCase {
    private var matcher: CardMatcher!

    override func setUpWithError() throws {
        matcher = CardMatcher(store: try FixtureCatalog.make())
    }

    func testHeaderSniffingMapsColumnsAndFlagsExperimental() throws {
        // Synthetic header at the evidenced positions (name@1, number@2, expansion@4,
        // rarity@5, variant@6, quantity@9) — exact names unknown, keywords must carry it.
        let header = "Id,Name,Number,Foo,Expansion,Rarity,Variant,Bar,Baz,Quantity"
        let row = "7,Umbreon V,94,x,Evolving Skies,Rare,Reverse Holo,y,z,2"
        let result = try CollectionCSVImport.importCSV(header + "\n" + row + "\n", matcher: matcher)
        XCTAssertEqual(result.formatName, "TCG Collector")
        XCTAssertTrue(result.experimental)
        let e = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(e.cardId, "swsh7-94")
        XCTAssertEqual(e.qty, 2)
        XCTAssertEqual(e.variant, CardVariant.reverseHolo.rawValue)
    }

    func testCardNameColumnBeatsExpansionNameColumn() throws {
        // "Card Name" + "Expansion Name" both contain "name" — exact/most-specific must win.
        let header = "Card Name,Card Number,Expansion Name,Quantity"
        let row = "Pikachu,25,Scarlet & Violet,1"
        let result = try CollectionCSVImport.importCSV(header + "\n" + row + "\n", matcher: matcher)
        XCTAssertEqual(result.formatName, "TCG Collector")
        XCTAssertEqual(result.entries.first?.cardId, "sv1-25")
    }

    func testExactFormatsNeverFallThroughToSniffer() throws {
        // A Tin header also contains name/number/set/qty keywords — order must keep it Tin.
        let tin = try CollectionCSVImport.importCSV("card_id,name,number,set_name,qty\nsv1-25,,,,1\n",
                                                    matcher: matcher)
        XCTAssertEqual(tin.formatName, "The Tin")
    }
}
