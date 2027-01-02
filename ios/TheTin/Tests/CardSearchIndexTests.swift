import XCTest
@testable import TheTin

final class CardSearchIndexTests: XCTestCase {
    func testTokenMatch() {
        let hay = "swsh7-215 Umbreon VMAX swsh7 215 Evolving Skies"
        XCTAssertTrue(CardSearchIndex.tokenMatch(haystack: hay, query: "umbreon"))
        XCTAssertTrue(CardSearchIndex.tokenMatch(haystack: hay, query: "215"))
        XCTAssertTrue(CardSearchIndex.tokenMatch(haystack: hay, query: "evolving skies"))
        XCTAssertTrue(CardSearchIndex.tokenMatch(haystack: hay, query: "swsh7 umbreon"))   // any order
        XCTAssertFalse(CardSearchIndex.tokenMatch(haystack: hay, query: "umbreon 216"))    // all tokens must hit
        XCTAssertFalse(CardSearchIndex.tokenMatch(haystack: hay, query: "charizard"))
    }

    /// A German name finds an owned card, mixed with its set or number, whatever its language.
    func testTranslatedNameFindsAnOwnedCard() throws {
        let store = try FixtureCatalog.make()
        defer { try? store.close() }
        let names = TranslatedNameIndex(names: CardNames(names: ["swsh7-94": [.de: "Nachtara-V"]]))
        let entry = CollectionEntry(id: "e1", cardId: "swsh7-94", groupId: "", qty: 1, condition: nil,
                                    grade: nil, pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                    addedAt: Date(timeIntervalSince1970: 0))
        let index = CardSearchIndex()
        for query in ["nachtara", "Nachtara 94", "swsh7 nach", "umbreon"] {
            XCTAssertTrue(index.matches(entry, query: query, store: store, names: names), query)
        }
        for query in ["nachtara 95", "nac", "glurak"] {
            XCTAssertFalse(index.matches(entry, query: query, store: store, names: names), query)
        }
    }
}
