import XCTest
import GRDB
@testable import TheTin

/// Typing a card's German, Italian, French, Spanish or Portuguese name finds it.
final class TranslatedSearchTests: XCTestCase {
    private var store: CatalogStore!
    private let names = TranslatedNameIndex(names: CardNames(names: [
        "swsh7-94": [.de: "Nachtara-V", .fr: "Noctali-V"],
        "swsh7-215": [.de: "Rayquaza-VMAX"],
        "swsh7-TG20": [.de: "Glurak-V", .fr: "Dracaufeu-V", .es: "Lagartoardiente-V", .it: "Lagartoardiente-V"],
        // Made up: a translated name that is also the start of an English card's attack.
        "sv1-25": [.fr: "Draco"],
        "gone-1": [.de: "Glurak"],
    ]))

    override func setUpWithError() throws { store = try FixtureCatalog.make() }
    override func tearDownWithError() throws { try store?.close() }

    private func search(_ text: String) throws -> CatalogSearchResult {
        try store.search(SearchQuery.parse(text), names: names)
    }

    func testGermanNameFindsTheCardAndSaysWhy() throws {
        let found = try search("glurak")
        XCTAssertEqual(found.cards.map(\.id), ["swsh7-TG20"])   // gone-1 isn't in the catalog
        XCTAssertEqual(found.translated, ["swsh7-TG20": "Glurak-V (German)"])
    }

    func testAnyOfTheFiveLanguagesAndAPrefixIsEnough() throws {
        XCTAssertEqual(try search("Dracauf").cards.map(\.id), ["swsh7-TG20"])
        XCTAssertEqual(try search("noct").cards.map(\.id), ["swsh7-94"])
    }

    func testOneNameInTwoLanguagesNamesBoth() throws {
        XCTAssertEqual(try search("lagarto").translated["swsh7-TG20"], "Lagartoardiente-V (Italian, Spanish)")
    }

    func testEveryWordMustBeInTheSameName() throws {
        XCTAssertEqual(try search("glurak v").cards.map(\.id), ["swsh7-TG20"])
        XCTAssertEqual(try search("glurak-v").cards.map(\.id), ["swsh7-TG20"])
        XCTAssertTrue(try search("glurak vmax").cards.isEmpty)
        XCTAssertTrue(try search("glurak nachtara").cards.isEmpty)
        XCTAssertTrue(try search("glurak dracaufeu").cards.isEmpty)
    }

    func testHPNumberAndTextFiltersStillApply() throws {
        XCTAssertEqual(try search("glurak hp:220").cards.map(\.id), ["swsh7-TG20"])
        XCTAssertTrue(try search("glurak hp:10").cards.isEmpty)
        XCTAssertEqual(try search("nachtara 94/203").cards.map(\.id), ["swsh7-94"])
        XCTAssertTrue(try search("nachtara 95/203").cards.isEmpty)
        XCTAssertTrue(try search(#"nachtara "draw 3 cards""#).cards.isEmpty)
    }

    func testEnglishSearchesAreUnchanged() throws {
        for text in ["ray", "pikachu", "umbreon v", "25", "hp:60", "94/203", #""draw 3 cards""#, ""] {
            let query = SearchQuery.parse(text)
            let found = try store.search(query, names: names)
            XCTAssertEqual(found.cards.map(\.id), try store.search(query).map(\.id), text)
            XCTAssertTrue(found.translated.isEmpty, text)
        }
    }

    /// "Draconic Zenith" is Rayquaza's attack: a card NAMED what was typed comes before it.
    func testTranslatedNameComesBeforeAnEnglishAttack() throws {
        XCTAssertEqual(try search("draco").cards.map(\.id), ["sv1-25", "swsh7-215"])
        XCTAssertEqual(try search("draconic").cards.map(\.id), ["swsh7-215"])
    }

    func testClosestNameComesFirst() {
        let index = TranslatedNameIndex(names: CardNames(names: [
            "a-1": [.de: "Team Rockets Glurak"], "a-2": [.de: "Glurak-VMAX"], "a-3": [.de: "Glurak"],
        ]))
        XCTAssertEqual(index.matches(["glurak"]).map(\.name), ["Glurak", "Glurak-VMAX", "Team Rockets Glurak"])
    }

    func testAccentsAndSpecialLettersMayBeLeftOut() {
        let index = TranslatedNameIndex(names: CardNames(names: [
            "a-1": [.fr: "Mélofée"], "a-2": [.de: "Weißes Kyurem"], "a-3": [.fr: "Nœufnœuf"], "a-4": [.fr: "Po’u"],
        ]))
        XCTAssertEqual(index.matches(["melofee"]).map(\.name), ["Mélofée"])
        XCTAssertEqual(index.matches(["MÉLO"]).map(\.name), ["Mélofée"])
        XCTAssertEqual(index.matches(["weisses"]).map(\.name), ["Weißes Kyurem"])
        XCTAssertEqual(index.matches(["weißes", "kyu"]).map(\.name), ["Weißes Kyurem"])
        XCTAssertEqual(index.matches(["noeuf"]).map(\.name), ["Nœufnœuf"])
        XCTAssertEqual(index.matches(["po'u"]).map(\.name), ["Po’u"])
    }

    func testALoneLetterOrNothingMatchesNothing() {
        XCTAssertTrue(names.matches([]).isEmpty)
        XCTAssertTrue(names.matches(["g"]).isEmpty)
        XCTAssertTrue(names.matches(["-"]).isEmpty)
        // …but a name printed as two lone letters is still found.
        let az = TranslatedNameIndex(names: CardNames(names: ["a-1": [.fr: "A.Z."]]))
        XCTAssertEqual(az.matches(["A.Z."]).map(\.name), ["A.Z."])
    }

    /// Lists of your own cards have no ranking, so a short piece of a translated name doesn't
    /// count there: "nac" is not enough, "nach" is.
    func testKnownCardNeedsAWordOrFourLetters() {
        XCTAssertTrue(names.card("swsh7-94", has: "nachtara"))
        XCTAssertTrue(names.card("swsh7-94", has: "Nach"))
        XCTAssertTrue(names.card("swsh7-94", has: "noctali-v"))
        XCTAssertFalse(names.card("swsh7-94", has: "nac"))
        XCTAssertFalse(names.card("swsh7-94", has: "glurak"))
        XCTAssertFalse(names.card("swsh7-94", has: ""))
        XCTAssertFalse(names.card("sv1-1", has: "nachtara"))
    }

    func testDexFindsASpeciesByItsTranslatedName() throws {
        let path = try FixtureCatalog.copyToTemp()
        try DatabaseQueue(path: path).write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO pokemon(dex_id, name) VALUES (25, 'Pikachu');
                INSERT OR REPLACE INTO pokemon(dex_id, name) VALUES (109, 'Koffing');
                INSERT OR IGNORE INTO card_dex VALUES ('sv1-25', 25);
                DELETE FROM card_dex WHERE card_id = 'sv1-1';
                INSERT INTO card_dex VALUES ('sv1-1', 109);
                """)
        }
        let store = try CatalogStore(path: path)
        defer { try? store.close() }
        // sv1-1 is not a card named "Koffing", so its translated name says nothing about the species.
        let index = TranslatedNameIndex(names: CardNames(names: [
            "sv1-25": [.fr: "Souris"], "sv1-1": [.fr: "Smogo de la Team Rocket"],
        ]))
        XCTAssertEqual(try store.dexIds(translatedName: "souris", names: index), [25])
        XCTAssertEqual(try store.dexIds(translatedName: "smogo", names: index), [])
        XCTAssertEqual(try store.dexIds(translatedName: "", names: index), [])
    }

    func testBundledNamesFindCharizardInEveryLanguage() {
        // Italian, Spanish and Portuguese cards print "Charizard", which the English search finds.
        XCTAssertEqual(TranslatedNameIndex.bundled.matches(["glurak"]).first?.name, "Glurak")
        XCTAssertEqual(TranslatedNameIndex.bundled.matches(["dracaufeu"]).first?.name, "Dracaufeu")
    }
}
