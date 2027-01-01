import XCTest
@testable import TheTin

/// "Did you mean": what a search that found nothing offers instead.
final class SearchSuggestionsTests: XCTestCase {
    private var store: CatalogStore!
    private let names = TranslatedNameIndex(names: CardNames(names: ["swsh7-TG20": [.de: "Glurak-V"]]))

    override func setUpWithError() throws { store = try FixtureCatalog.make() }
    override func tearDownWithError() throws { try store?.close() }

    private func close(_ text: String) async -> [String] {
        let names = names
        return await SearchSuggestions(store: store, names: { names }).close(to: text)
    }

    private func cost(_ a: String, _ b: String, _ allowed: Int = 2) -> Int? {
        SpellingWords.cost(a.unicodeScalars.map(\.value), b.unicodeScalars.map(\.value), allowed: allowed)
    }

    func testSlipsAreCounted() {
        XCTAssertEqual(cost("charizard", "charizard"), 0)
        XCTAssertEqual(cost("charzard", "charizard"), 1)
        XCTAssertEqual(cost("pikahcu", "pikachu"), 1, "two letters swapped is one slip")
        XCTAssertEqual(cost("pickachu", "pikachu"), 1)
        XCTAssertEqual(cost("charz", "charizard"), 2, "still being typed")
        XCTAssertNil(cost("gengar", "charizard"))
        XCTAssertNil(cost("mwe", "mewtwo", 1))
    }

    func testATypoFindsTheName() async {
        let charizard = await close("charzard"), pikachu = await close("Pikahcu"), glurak = await close("gluark")
        XCTAssertEqual(charizard, ["Charizard"])
        XCTAssertEqual(pikachu, ["Pikachu"])
        XCTAssertEqual(glurak, ["Glurak"])
    }

    func testASetNameCountsToo() async {
        let found = await close("evolvng skies")
        XCTAssertEqual(found, ["Evolving skies"])
    }

    func testTheOtherWordsNumbersAndFiltersStay() async {
        let found = await close("charzard v hp:220"), number = await close("pikahcu #25"), phrase = await close(#"raquaza "draw 3 cards""#)
        XCTAssertEqual(found, ["Charizard v hp:220"])
        XCTAssertEqual(number, ["Pikachu #25"])
        XCTAssertEqual(phrase, [#"Rayquaza "draw 3 cards""#])
    }

    /// Corrected or not, a Charizard with 10 HP isn't there, so it isn't offered.
    func testNothingThatFindsNothingIsOffered() async {
        for text in ["charzard hp:10", "charizard hp:10", "umbreon vmax", "zzzzzzz", "zz", "", "58/999"] {
            let found = await close(text)
            XCTAssertEqual(found, [], text)
        }
    }

    func testANameTypedInTwoPieces() async {
        let found = await close("char izard")
        XCTAssertEqual(found, ["Charizard"])
    }

    func testTheBetterKnownOfTwoEquallyCloseNamesLeads() {
        let words = SpellingWords(cards: [("Mewtwo", 30), ("Mew", 40), ("Charizard ex", 50), ("Charmander", 20), ("Dark Charizard", 3)],
                                  species: ["Mr. Mime", "Farfetch\u{2019}d"], sets: ["Team Up"])
        XCTAssertEqual(words.close(to: "charz", limit: 3).map(\.text), ["Charizard", "Charmander"])
        XCTAssertEqual(words.close(to: "mrmine", limit: 3).first?.text, "Mr. Mime")
        XCTAssertEqual(words.close(to: "farfetchd", limit: 3).first, .init(text: "Farfetch\u{2019}d", cost: 0))
        XCTAssertEqual(words.close(to: "teamup", limit: 3).first?.text, "Team Up")
        XCTAssertTrue(words.close(to: "qwertyu", limit: 3).isEmpty)
    }

    func testOnlyTheNamedWordsAreReplaced() {
        XCTAssertEqual(SearchQuery.replacing([nil, "Vmax"], in: #"ray  "draw 3" hp:10- vmaxx 4/5"#), #"ray "draw 3" hp:10- Vmax 4/5"#)
        XCTAssertEqual(SearchQuery.replacing(["Mewtwo", ""], in: "mew two #10"), "Mewtwo #10")
    }

    /// A catalog's worth of words, several times what one search compares.
    func testAWholeCatalogIsQuick() {
        let parts = ["char", "pika", "mew", "gen", "lu", "zard", "chu", "two", "gar", "cario", "saur", "bulba", "ivy", "venu", "dra", "go", "nite", "eve", "um", "bre", "on", "syl", "ve", "ra", "ty"]
        var cards: [(name: String, count: Int)] = []
        for a in parts { for b in parts { for c in parts { cards.append((a + b + c, 2)) } } }
        let words = SpellingWords(cards: cards, species: [], sets: [])
        let start = Date()
        _ = words.close(to: "charzadr", limit: 8)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        print("close in", Date().timeIntervalSince(start), "over", cards.count)
    }
}
