import XCTest
@testable import TheTin

/// Changing a card in the scan tray: the right card in place of a wrong scan.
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
}
