import XCTest
@testable import TheTin

/// German, Italian, French, Spanish and Portuguese cards: the bundled names, reading HP words,
/// the narrowing's second chance, telling the language, and what a copy's language changes.
final class CardLanguageTests: XCTestCase {
    private let umbreonDE = CardNames(names: ["swsh7-94": [.de: "Nachtara-V", .fr: "Noctali-V"]])

    // MARK: The table and the names file

    func testBundledNamesFileLoadsAndSkipsEnglishDuplicates() {
        let names = CardNames.bundled
        XCTAssertGreaterThan(names.names.count, 18_000)
        let toedscool = names.translations(of: "sv01-025")
        XCTAssertEqual(toedscool[.de], "Tentagra")
        XCTAssertEqual(toedscool[.fr], "Terracool")
        // Italian, Spanish and Portuguese print "Toedscool", the English name: not stored.
        XCTAssertNil(toedscool[.it])
        // TCG Pocket is a digital game and is left out.
        XCTAssertFalse(names.names.keys.contains { $0.hasPrefix("A1-") })
    }

    func testImportNamesAndStoredForm() {
        XCTAssertEqual(CardLanguage(importName: "German"), .de)
        XCTAssertEqual(CardLanguage(importName: "Deutsch"), .de)
        XCTAssertEqual(CardLanguage(importName: "Français"), .fr)
        XCTAssertEqual(CardLanguage(importName: "Brazilian Portuguese"), .pt)
        XCTAssertEqual(CardLanguage(importName: "english"), .en)
        XCTAssertNil(CardLanguage(importName: "Japanese"))
        XCTAssertNil(CardLanguage.en.stored)
        XCTAssertEqual(CardLanguage.it.stored, "it")
        XCTAssertEqual(CardLanguage(stored: nil), .en)
        XCTAssertEqual(CardLanguage(stored: "xx"), .en)
        XCTAssertEqual(CardLanguage.pickerOrder.first, .en)
        XCTAssertEqual(Set(CardLanguage.pickerOrder), Set(CardLanguage.allCases))
    }

    // MARK: OCR

    func testHPWordsOfOtherLanguagesReadAsHP() {
        XCTAssertEqual(OcrFields.from(text: "Nachtara-V KP 200").hp, 200)
        XCTAssertEqual(OcrFields.from(text: "Noctali-V PV200").hp, 200)
        XCTAssertEqual(OcrFields.from(text: "Pikachu PS 60").hp, 60)
        XCTAssertEqual(OcrFields.from(text: "Pikachu 60 PS").hp, 60)
        // HP wins over an earlier stray "PS": English reads exactly as before.
        XCTAssertEqual(OcrFields.from(text: "TOPS 30 Pikachu HP 60").hp, 60)
        XCTAssertEqual(OcrFields.from(text: "Pikachu HP 60").hp, 60)
        // A word merely ending in PS is not a PS reading.
        XCTAssertNil(OcrFields.from(text: "LAPS 30").hp)
    }

    // MARK: Narrowing

    func testTranslatedNamePassesTheNameCheckAndEntersThePool() throws {
        let store = try FixtureCatalog.make()
        let fields = OcrFields.from(text: "Nachtara-V KP 200 Schwäche Rückzug")
        let withNames = try CandidateIndex(store: store, names: umbreonDE)
        let without = try CandidateIndex(store: store, names: .empty)
        XCTAssertTrue(withNames.consistency(cardId: "swsh7-94", fields: fields, pool: []).nameAgrees)
        XCTAssertFalse(without.consistency(cardId: "swsh7-94", fields: fields, pool: []).nameAgrees)
        XCTAssertTrue(withNames.pool(fields: fields).contains("swsh7-94"))
        XCTAssertFalse(without.pool(fields: fields).contains("swsh7-94"))
        // OCR drops the accents as often as it keeps them; a long word cut short still finds it.
        XCTAssertTrue(withNames.pool(fields: OcrFields.from(text: "Nachta")).contains("swsh7-94"))
        XCTAssertFalse(withNames.pool(fields: OcrFields.from(text: "Nac")).contains("swsh7-94"))
    }

    func testNamesForCardsTheCatalogLacksAreIgnored() throws {
        let index = try CandidateIndex(store: try FixtureCatalog.make(),
                                       names: CardNames(names: ["nowhere-1": [.de: "Nachtara"]]))
        XCTAssertTrue(index.pool(fields: OcrFields.from(text: "Nachtara")).isEmpty)
    }

    // MARK: Telling the language

    func testReadsGermanFromPrintedWordsHPAndName() {
        let r = CardLanguageReading.read(text: "Nachtara-V KP 200 Schwache Resistenz Ruckzugskosten 094/203",
                                         cardId: "swsh7-94", englishName: "Umbreon V", names: umbreonDE)
        XCTAssertEqual(r, CardLanguageReading(language: .de, sure: true))
    }

    func testReadsEnglish() {
        let r = CardLanguageReading.read(text: "Umbreon V HP 200 Weakness Resistance Retreat 094/203",
                                         cardId: "swsh7-94", englishName: "Umbreon V", names: umbreonDE)
        XCTAssertEqual(r, CardLanguageReading(language: .en, sure: true))
    }

    func testEachLanguagesPrintedWord() {
        let cases: [(String, CardLanguage)] = [("Debolezza", .it), ("Faiblesse", .fr), ("Debilidad", .es),
                                               ("Fraqueza", .pt), ("Schwäche", .de)]
        for (word, lang) in cases {
            let r = CardLanguageReading.read(text: "Pikachu 60 \(word)", cardId: "sv1-25",
                                             englishName: "Pikachu", names: .empty)
            // "Pikachu" is the same in every language, so the printed word alone decides.
            XCTAssertEqual(r, CardLanguageReading(language: lang, sure: true), word)
        }
    }

    func testLanguageMarkBesideTheNumber() {
        let r = CardLanguageReading.read(text: "Pikachu SVI FR 025/198", cardId: "sv1-25",
                                         englishName: "Pikachu", names: .empty)
        XCTAssertEqual(r, CardLanguageReading(language: .fr, sure: true))
    }

    /// Each printed word must belong to one language: once folded and squashed, no word may be
    /// another language's word or sit inside one, or reading it would vote for both.
    func testPrintedWordsBelongToOneLanguage() {
        let squashed = CardLanguage.table.flatMap { lang, w in
            w.printed.map { (lang, CardLanguageReading.squash(CardLanguageReading.fold($0)), $0) }
        }
        for (a, wa, raw) in squashed {
            for (b, wb, other) in squashed where b != a {
                XCTAssertFalse(wa.contains(wb) || wb.contains(wa), "\(raw) (\(a)) vs \(other) (\(b))")
            }
        }
    }

    /// Trainers and worn cards often lose the bottom line. Their header and rules text still
    /// name the language — the Portuguese Ghetsis was read as English with confidence before this.
    func testATrainerWithoutTheBottomLineReadsItsLanguage() {
        let cases: [(String, CardLanguage)] = [
            ("TREINADOR Ghetsis APOIADOR Seu oponente revela a mão e embaralha todos os cards", .pt),
            ("ALLENATORE Tierno AIUTO Pesca tre carte. Puoi giocare una sola carta Aiuto", .it),
            ("ENTRENADOR Fantina Partidario Durante el próximo turno de tu rival", .es),
            ("TRAINER Cynthia Unterstützer Mische deine Handkarten in dein Deck", .de),
            ("DRESSEUR Cynthia Supporter Mélangez votre main avec votre deck", .fr),
            ("TRAINER Cynthia Supporter Shuffle your hand into your deck. Then, draw 6 cards", .en),
        ]
        for (text, lang) in cases {
            let r = CardLanguageReading.read(text: text, cardId: "x-1", englishName: "Cynthia", names: .empty)
            XCTAssertEqual(r, CardLanguageReading(language: lang, sure: true), text)
        }
    }

    /// "Pluméria" (pt) and "Umbreon-ex" (it) are in the names file but read exactly like the
    /// English names; they must not count as a Portuguese or Italian name.
    func testATranslationThatReadsLikeTheEnglishNameIsNotEvidence() {
        let names = CardNames(names: ["sm3-120": [.de: "Fran", .es: "Francine", .fr: "Apocyne", .pt: "Pluméria"]])
        let r = CardLanguageReading.read(text: "TRAINER Plumeria Supporter Discard 2 cards from your hand. If you do, discard an Energy from 1 of your opponent's Pokémon",
                                         cardId: "sm3-120", englishName: "Plumeria", names: names)
        XCTAssertEqual(r, CardLanguageReading(language: .en, sure: true))
    }

    /// A name that is the same in English and the scanned language says nothing. "Virizion" is
    /// Virizion in Portuguese; the file has no Portuguese entry for it, so its English name must
    /// not outvote nothing and read a Portuguese copy as English.
    func testTheEnglishNameCountsOnlyWhenEveryLanguageNamesItDifferently() {
        let partial = CardNames(names: ["bw3-97": [.de: "Virizion-X", .fr: "Virizion-Y"]])
        let r = CardLanguageReading.read(text: "BASICO Virizion Compra Dupla Compre 2 cards",
                                         cardId: "bw3-97", englishName: "Virizion", names: partial)
        XCTAssertNotEqual(r, CardLanguageReading(language: .en, sure: true))
        let all = CardNames(names: ["bw3-97": [.de: "A1", .fr: "B1", .it: "C1", .es: "D1", .pt: "E1"]])
        XCTAssertEqual(CardLanguageReading.read(text: "Virizion 110", cardId: "bw3-97",
                                                englishName: "Virizion", names: all),
                       CardLanguageReading(language: .en, sure: true))
    }

    func testNoEvidenceIsEnglishAndUnsure() {
        let r = CardLanguageReading.read(text: "PS 60 025/198", cardId: "sv1-25",
                                         englishName: "Pikachu", names: .empty)
        XCTAssertEqual(r, CardLanguageReading(language: .en, sure: false))
    }

    func testScreensMarkTheNewLanguagesBetaAndPaperDoesNot() {
        XCTAssertEqual(CardLanguage.en.appLabel, "English")
        XCTAssertNil(CardLanguage.betaNote(for: .en))
        for l in CardLanguage.allCases where l != .en {
            XCTAssertEqual(l.appLabel, "\(l.label) (beta)")
            XCTAssertFalse(l.label.contains("beta"))
            XCTAssertEqual(CardLanguage.betaNote(for: l),
                           "Languages other than English are in beta. Check the card and its language before you save.")
        }
        XCTAssertEqual(CardLanguage.de.appLabel, "German (beta)")
        // eBay searches carry the plain name.
        let url = MarketplaceLinks.ebaySold(name: "Pikachu", setName: "Base", number: "58", language: .de)
        XCTAssertFalse(url.absoluteString.lowercased().contains("beta"))
    }

    // MARK: The copy

    private func entry(_ language: String?, qty: Int = 1, paid: Double? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: UUID().uuidString, cardId: "swsh7-215", groupId: "", qty: qty,
                                condition: "NM", grade: nil, pricePaid: paid, acquiredAt: nil,
                                acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: 0))
        e.language = language
        return e
    }

    private let price = PriceRecord(cardId: "swsh7-215", rawUsd: 92.5, rawEur: 85, psa3: nil,
                                    psa7: nil, psa9: nil, psa10: 505, asOf: "2026-12-20")

    func testMissingLanguageDecodesAsEnglishAndEnglishIsNeverWritten() throws {
        let english = entry(nil)
        let json = String(decoding: try JSONEncoder().encode(english), as: UTF8.self)
        XCTAssertFalse(json.contains("language"))
        XCTAssertEqual(try JSONDecoder().decode(CollectionEntry.self, from: Data(json.utf8)).languageValue, .en)
        let german = try JSONDecoder().decode(CollectionEntry.self,
                                              from: try JSONEncoder().encode(entry("de")))
        XCTAssertEqual(german.languageValue, .de)
    }

    func testADifferentLanguageIsNotTheSameCopy() {
        XCTAssertFalse(entry("de").isSameCopy(as: entry(nil)))
        XCTAssertTrue(entry("de").isSameCopy(as: entry("de")))
        XCTAssertTrue(entry(nil).isSameCopy(as: entry("en")))
    }

    func testANonEnglishCopyHasNoDollarValueAndShowsTheEuroPrice() {
        XCTAssertNil(GroupStats.entryValue(entry("it", qty: 2), price: price))
        XCTAssertEqual(GroupStats.euroValue(entry("it", qty: 2), price: price), 170)
        XCTAssertEqual(GroupStats.entryValue(entry(nil, qty: 2), price: price), 185)
        XCTAssertNil(GroupStats.euroValue(entry(nil), price: price))
        let total = GroupStats.totalValue(entries: [entry(nil), entry("fr", qty: 3)],
                                          prices: ["swsh7-215": price])
        XCTAssertEqual(total.total, 92.5)
        XCTAssertEqual([entry(nil), entry("fr", qty: 3)].otherLanguageCardCount, 3)
        // The display total counts them: converted with a rate, kept apart without one.
        let rate = ExchangeRate(usdPerEur: 1.1, date: "2026-12-24", fetchedAt: Date())
        let withRate = GroupStats.totalMoney(entries: [entry(nil), entry("fr", qty: 3)],
                                             prices: ["swsh7-215": price],
                                             ctx: MoneyContext(display: .usd, rate: rate))
        XCTAssertEqual(withRate.total.only(.usd) ?? -1, 92.5 + 255 * 1.1, accuracy: 0.001)
        XCTAssertTrue(withRate.total.converted)
        let noRate = GroupStats.totalMoney(entries: [entry(nil), entry("fr", qty: 3)],
                                           prices: ["swsh7-215": price], ctx: .dollars)
        XCTAssertEqual(noRate.total.amount(in: .usd), 92.5)
        XCTAssertEqual(noRate.total.amount(in: .eur), 255)
    }

    func testPortfolioLeavesOtherLanguagesOutOfPaidToo() {
        let series = PortfolioHistory.series(entries: [entry("de", paid: 50)], histories: [:],
                                             prices: ["swsh7-215": price], variantsByCard: [:],
                                             conditionsByCard: [:])
        XCTAssertEqual(series.points.last?.costBasis ?? 0, 0)
    }

    func testCSVRoundTripsTheLanguage() throws {
        let store = try FixtureCatalog.make()
        let card = try XCTUnwrap(try store.card(id: "swsh7-215"))
        let set = try XCTUnwrap(try store.set(id: "swsh7"))
        let data = CollectionCSV.export(entries: [entry("pt"), entry(nil)], groups: [],
                                        cards: [card.id: card], sets: [set.id: set],
                                        prices: ["swsh7-215": price])
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        let rows = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(rows[0].components(separatedBy: ",").dropLast(5).suffix(5), ["language", "amounts_currency", "price_paid_typed", "sold_for_typed", "tags"])
        XCTAssertTrue(rows[1].hasSuffix(",pt,,,,,,,,,"))
        XCTAssertTrue(rows[1].contains(",,,"))        // no dollar current_value for the Portuguese copy
        XCTAssertTrue(rows[2].hasSuffix(",,,,,,,,,,"))      // English, dollars: blank
        let back = try CollectionCSVImport.importCSV(text, matcher: CardMatcher(store: store))
        XCTAssertEqual(back.entries.map(\.language), ["pt", nil])
    }

    func testCollectrKeepsTheFiveLanguagesAndMatchesTranslatedNames() throws {
        let matcher = CardMatcher(store: try FixtureCatalog.make(), names: umbreonDE)
        let header = "Portfolio Name,Category,Set,Product Name,Card Number,Rarity,Variance,"
            + "Grade,Card Condition,Average Cost Paid,Quantity,Market Price (2026-01-15),"
            + "Price Override,Watchlist,Date Added,Notes,Language"
        let csv = [header,
                   "Main,Pokemon,Evolving Skies,Nachtara-V,,,Normal,Ungraded,Near Mint,$5,1,$6,,No,2026-01-10,,German",
                   "Main,Pokemon,Evolving Skies,Rayquaza VMAX,215/203,,Normal,Ungraded,Near Mint,$5,1,$6,,No,2026-01-10,,Italiano",
                   "Main,Pokemon,Evolving Skies,Rayquaza VMAX,215/203,,Normal,Ungraded,Near Mint,$5,1,$6,,No,2026-01-10,,Korean",
        ].joined(separator: "\n") + "\n"
        let result = try CollectionCSVImport.importCSV(csv, matcher: matcher)
        // Row 1 has no number: Collectr reads that as sealed, so it can't land as a card. Rows 2-3:
        XCTAssertEqual(result.entries.map(\.language), ["it"])
        XCTAssertTrue(result.skipped.contains { $0.reason.contains("language not supported (Korean)") })
    }

    func testCardMatcherFindsACardByItsTranslatedName() throws {
        let matcher = CardMatcher(store: try FixtureCatalog.make(), names: umbreonDE)
        var row = ImportedRow()
        row.setName = "Evolving Skies"
        row.cardName = "Nachtara-V"
        guard case .matched(let card) = matcher.match(row) else { return XCTFail("no match") }
        XCTAssertEqual(card.id, "swsh7-94")
    }

    func testLabelCarriesANonEnglishLanguageOnly() throws {
        let german = LabelPayload.url(for: entry("de"))
        XCTAssertTrue(german.absoluteString.contains("l=de"))
        XCTAssertEqual(LabelPayload.parse(german)?.language, .de)
        let english = LabelPayload.url(for: entry(nil))
        XCTAssertFalse(english.absoluteString.contains("l="))
        XCTAssertNil(LabelPayload.parse(english)?.language)
    }

    func testEbaySearchNamesTheLanguage() {
        let de = MarketplaceLinks.ebaySold(name: "Pikachu", setName: "Scarlet & Violet", number: "25", language: .de)
        let query = URLComponents(url: de, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "_nkw" }?.value
        XCTAssertEqual(query, "German Pikachu Scarlet & Violet 25")
        let en = MarketplaceLinks.ebaySold(name: "Pikachu", setName: "Scarlet & Violet", number: "25")
        XCTAssertEqual(URLComponents(url: en, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "_nkw" }?.value,
                       "Pikachu Scarlet & Violet 25")
    }

    func testInsuranceReportValuesOtherLanguagesInEuros() {
        let rows = InsuranceReport.rows(entries: [entry("es")], cards: [:], setNames: [:],
                                        prices: ["swsh7-215": price], variantsByCard: [:], conditionsByCard: [:])
        XCTAssertNil(rows[0].currentValue)
        XCTAssertEqual(rows[0].euroValue, 85)
        XCTAssertTrue(rows[0].valueText(.usd).hasSuffix("†"))
        XCTAssertTrue(rows[0].detail.hasPrefix("Spanish"))
        let totals = InsuranceReport.totals(entries: [entry("es"), entry(nil)], prices: ["swsh7-215": price],
                                            variantsByCard: [:], conditionsByCard: [:])
        XCTAssertEqual(totals.totalValue, 92.5)
        XCTAssertEqual(totals.otherLanguageCards, 1)
    }

    @MainActor
    func testStagingLanguageEditSettlesTheGuess() {
        let staging = ScanStagingStore.inMemory()
        staging.append(ScanDraft(id: "d", cardId: "sv1-25", variant: .regular, condition: .nm, qty: 1,
                                 addedAt: Date(), priceUsdSnapshot: nil, languageUnsure: true))
        staging.updateLanguage(id: "d", .it)
        XCTAssertEqual(staging.drafts[0].language, "it")
        XCTAssertNil(staging.drafts[0].languageUnsure)
        staging.updateLanguage(id: "d", .en)
        XCTAssertNil(staging.drafts[0].language)
    }
}
