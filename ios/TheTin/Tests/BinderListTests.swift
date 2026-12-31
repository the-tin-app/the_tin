import XCTest
@testable import TheTin

final class BinderListTests: XCTestCase {
    private func matcher() throws -> CardMatcher { CardMatcher(store: try FixtureCatalog.make()) }

    private let list = BinderList(name: "Ray, and friends", shape: BinderShape(rows: 2, cols: 2), color: 4,
                                  plan: PocketPlan([PlannedCard(cardId: "swsh7-215"), nil,
                                                    PlannedCard(cardId: "swsh7-94", variant: "Cosmos Holo"), nil, nil,
                                                    PlannedCard(cardId: "sv1-1", variant: "reverseHolo")]))

    // MARK: As a file

    func testOurFilePutsEveryCardBackInItsPocket() throws {
        let names = ["swsh7": "Evolving Skies"]
        let data = BinderListText.csv(list, cards: [:], setNames: names)
        let back = BinderListText.read(try XCTUnwrap(String(data: data, encoding: .utf8)), matcher: try matcher())
        XCTAssertEqual(back.unmatched, [])
        XCTAssertEqual(back.list.plan, list.plan)
        XCTAssertEqual(back.list.shape, list.shape)
        XCTAssertEqual(back.list.name, list.name)
    }

    func testPlainLinesGoInInOrder() throws {
        let text = """
        Rayquaza VMAX, Evolving Skies, 215/203
        94, Evolving Skies

        sv1-25
        Missingno, Evolving Skies, 999
        """
        let back = BinderListText.read(text, matcher: try matcher())
        XCTAssertEqual(back.list.plan.slots.map { $0?.cardId }, ["swsh7-215", "swsh7-94", "sv1-25"])
        XCTAssertEqual(back.unmatched, ["Missingno, Evolving Skies, 999"])
    }

    func testSpreadsheetsFromOtherApps() throws {
        let tcg = "Quantity,Name,Set,Card Number,Printing\n2,Umbreon V,Evolving Skies,094/203,Reverse Holofoil\n"
        XCTAssertEqual(BinderListText.read(tcg, matcher: try matcher()).list.plan.slots,
                       [PlannedCard(cardId: "swsh7-94", variant: "reverseHolo")])
        let pasted = "Name\tSet\tNumber\nUmbreon V\tEvolving Skies\t94\n"
        XCTAssertEqual(BinderListText.read(pasted, matcher: try matcher()).list.plan.slots, [PlannedCard(cardId: "swsh7-94")])
    }

    func testPositionsOutsideTheBinderAreKeptAtTheEnd() throws {
        let text = """
        binder,rows,columns,page,pocket,card_id,name,set_name,number,printing
        B,2,2,1,1,swsh7-94,,,,
        B,2,2,1,9,sv1-1,,,,
        B,2,2,999999999999,1,sv1-25,,,,
        B,2,2,1,1,swsh7-215,,,,
        """
        let back = BinderListText.read(text, matcher: try matcher())
        XCTAssertEqual(back.list.plan.slots.map { $0?.cardId }, ["swsh7-94", "sv1-1", "sv1-25", "swsh7-215"])
    }

    func testNothingInIt() throws {
        XCTAssertTrue(BinderListText.read("", matcher: try matcher()).list.plan.isEmpty)
        XCTAssertTrue(BinderListText.read("\n\n", matcher: try matcher()).list.plan.isEmpty)
    }

    /// Opened from Files it lands in the card importer, which must say where it belongs instead.
    func testTheCardImporterPointsABinderFileToBinders() throws {
        let text = try XCTUnwrap(String(data: BinderListText.csv(list, cards: [:], setNames: [:]), encoding: .utf8))
        XCTAssertThrowsError(try CollectionCSVImport.importCSV(text, matcher: try matcher())) {
            XCTAssertEqual($0 as? CollectionCSVImport.ImportError, .binderList)
        }
    }

    // MARK: As a link

    func testLinkPayloadRoundTrip() throws {
        let card = CardRecord(id: "swsh7-94", setId: "swsh7", number: "94", name: "Umbreon V", hp: nil, types: [], rarity: nil,
                              artist: nil, imageBase: nil, imageUrl: nil, tcgplayerId: 7)
        let payload = list.payload(cards: ["swsh7-94": card], setNames: ["swsh7": "Evolving Skies"], art: { _ in nil })
        let decoded = try JSONDecoder().decode(ShareList.Payload.self, from: JSONEncoder().encode(payload))
        XCTAssertEqual(BinderList(payload: decoded), list)
        let umbreon = try XCTUnwrap(payload.i.first { $0.c == "swsh7-94" })
        XCTAssertEqual(umbreon.v, "Cosmos Holo"); XCTAssertEqual(umbreon.u, "94"); XCTAssertEqual(umbreon.x, 7)
    }

    /// A link says what a binder is for. What the sender owns, or where it is, never goes.
    func testLinkSaysNothingAboutOwnership() throws {
        let binder = Place(id: "secret-id", name: "B", kind: .binder, shape: .default, sortOrder: 0, createdAt: Date(),
                           plan: PocketPlan([PlannedCard(cardId: "sv1-1"), PlannedCard(cardId: "sv1-25")]),
                           cover: BinderCover(color: 1, photo: "private.jpg"))
        var owned = CollectionEntry(id: "entry-id", cardId: "sv1-1", groupId: "", qty: 1, condition: "NM", grade: nil,
                                    pricePaid: 12, acquiredAt: nil, acquiredFrom: "shop", addedAt: Date())
        owned.place = PlaceRef(placeId: "secret-id", page: 0, pocket: 0)
        func json(_ tin: [CollectionEntry]) throws -> String {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            return String(decoding: try encoder.encode(BinderList(binder: binder, entries: tin)
                .payload(cards: [:], setNames: [:], art: { _ in nil })), as: UTF8.self)
        }
        XCTAssertEqual(try json([owned]), try json([]))
        XCTAssertFalse(try json([owned]).contains("secret-id"))
        XCTAssertFalse(try json([owned]).contains("private.jpg"))
    }

    func testAStrangersPayloadIsClamped() throws {
        let hostile = ShareList.Payload(k: .binder, i: [
            .init(c: "a", o: Int.max), .init(c: "b", o: -1), .init(c: "c"), .init(c: "d", o: 2), .init(c: "e", o: 2),
        ], b: .init(n: String(repeating: "x\n", count: 500), r: 99, c: 0, h: 400))
        let read = try XCTUnwrap(BinderList(payload: hostile))
        XCTAssertEqual(read.plan.slots, [nil, nil, PlannedCard(cardId: "d")])
        XCTAssertEqual(read.shape, BinderShape(rows: 5, cols: 2))
        XCTAssertLessThanOrEqual(read.name.count, BinderList.maxNameLength)
        XCTAssertNil(BinderList(payload: ShareList.Payload(k: .want, i: [])))
    }

    func testAddingItMakesABinderThatIsOnlyInTheApp() {
        let place = list.place(sortOrder: 5)
        XCTAssertTrue(place.isDigitalOnly)
        XCTAssertEqual(place.plan, list.plan)
        XCTAssertEqual(place.cover?.color, 4)
    }
}
