import XCTest
@testable import TheTin

/// Deck boxes (#195) and the card's play facts (#197), the parts that need no catalog.
final class DeckBoxTests: XCTestCase {
    // MARK: Builders

    private func mon(_ id: String, _ name: String, hp: Int = 50, moves: [String] = ["Tackle"], type: String = "Psychic",
                     stage: String = "Basic", set: String = "sv03.5", number: String = "1") -> CardRecord {
        CardRecord(id: id, setId: set, number: number, name: name, hp: hp, types: [type], rarity: nil, artist: nil,
                   imageBase: nil, imageUrl: nil, tcgplayerId: nil,
                   attacks: moves.map { Attack(name: $0, damage: "10", cost: ["Colorless"]) },
                   detail: CardDetail(category: "Pokemon", stage: stage))
    }

    private func other(_ id: String, _ name: String, _ category: String, set: String = "sv01", number: String = "1",
                       kind: String? = nil) -> CardRecord {
        CardRecord(id: id, setId: set, number: number, name: name, hp: nil, types: [], rarity: nil, artist: nil,
                   imageBase: nil, imageUrl: nil, tcgplayerId: nil,
                   detail: CardDetail(category: category, trainerType: kind))
    }

    private func copy(_ id: String, _ cardId: String, qty: Int = 1, group: String = "", paid: Double? = nil,
                      grade: String? = nil, added: TimeInterval = 0) -> CollectionEntry {
        CollectionEntry(id: id, cardId: cardId, groupId: group, qty: qty, condition: "NM", grade: grade, pricePaid: paid,
                        acquiredAt: nil, acquiredFrom: nil, addedAt: Date(timeIntervalSince1970: added))
    }

    private func apply(_ r: FilingResult, to entries: [CollectionEntry]) -> [CollectionEntry] {
        var out = entries.filter { !r.deleted.contains($0.id) }
        for row in r.changed {
            if let i = out.firstIndex(where: { $0.id == row.id }) { out[i] = row } else { out.append(row) }
        }
        return out
    }

    /// What `CollectionModel.undoLastDelete` does with a filing.
    private func undo(_ r: FilingResult, _ entries: [CollectionEntry]) -> [CollectionEntry] {
        var out = entries.filter { !r.minted.contains($0.id) }
        for row in r.originals {
            if let i = out.firstIndex(where: { $0.id == row.id }) { out[i] = row } else { out.append(row) }
        }
        return out.sorted { $0.id < $1.id }
    }

    private var ids: () -> String {
        var n = 0
        return { n += 1; return "new\(n)" }
    }

    // MARK: Which cards count as the same card

    func testReprintsOfTheSameMovesAreOneCardAndDifferentMovesAreNot() {
        let a = mon("a", "Abra", moves: ["Teleport"]), reprint = mon("b", "Abra", moves: ["Teleport"], set: "sv08")
        let different = mon("c", "Abra", moves: ["Psyshot"])
        XCTAssertEqual(Deck.playKey(a), Deck.playKey(reprint))
        XCTAssertNotEqual(Deck.playKey(a), Deck.playKey(different))
        XCTAssertEqual(Deck.playKey(other("x", "Ultra Ball", "Trainer")), Deck.playKey(other("y", "Ultra Ball", "Trainer", set: "swsh9")))
        XCTAssertEqual(Deck.playKey(other("e", "Psychic Energy", "Energy")), Deck.playKey(other("f", "Basic Psychic Energy", "Energy")))
        XCTAssertNotEqual(Deck.playKey(other("e", "Psychic Energy", "Energy")), Deck.playKey(other("g", "Double Turbo Energy", "Energy")))
    }

    /// Most players never log basic energy, so what isn't logged is not something to get. What is
    /// logged still counts as owned, and special energy is a card like any other.
    func testBasicEnergyNobodyLoggedIsNotToGet() {
        let cards = ["abra": mon("abra", "Abra"), "fire": other("fire", "Basic Fire Energy", "Energy"),
                     "water": other("water", "Water Energy", "Energy"), "jet": other("jet", "Jet Energy", "Energy")]
        let list = [DeckLine(cardId: "abra", qty: 4), DeckLine(cardId: "fire", qty: 8),
                    DeckLine(cardId: "water", qty: 3), DeckLine(cardId: "jet", qty: 2)]
        let entries = [copy("1", "fire", qty: 2, group: "d"), copy("2", "fire", qty: 1), copy("3", "abra", group: "d")]
        let s = DeckStatus.of(list, deck: "d", entries: entries, deckIds: ["d"], card: { cards[$0] })
        XCTAssertEqual(s.lines.map(\.missing), [3, 0, 0, 2])
        XCTAssertEqual(s.lines.map(\.notCounted), [0, 5, 3, 0])
        XCTAssertEqual([s.wanted, s.here, s.free, s.owned, s.missing, s.notCounted], [17, 3, 1, 4, 5, 8])
        XCTAssertEqual(s.toWish { _ in false }, ["abra", "jet"])
        XCTAssertEqual(s.toWish { $0 == "abra" }, ["jet"])

        // In the box: the two logged and the one still in the tin, and no empty pile for the rest.
        let piles = DeckPile.of(entries.filter { $0.groupId == "d" }, list: s.lines)
        XCTAssertEqual(piles, [DeckPile(cardId: "fire", here: 2, want: 3), DeckPile(cardId: "abra", here: 1, want: 4),
                               DeckPile(cardId: "jet", here: 0, want: 2)])

        // All of it logged: nothing left out, so nothing to say.
        let all = DeckStatus.of([DeckLine(cardId: "fire", qty: 3)], deck: "d", entries: entries, deckIds: ["d"], card: { cards[$0] })
        XCTAssertEqual([all.missing, all.notCounted, all.owned], [0, 0, 3])
    }

    func testKindFallsBackOnCatalogsWithoutDetail() {
        var c = other("e", "Psychic Energy", "Energy"); c.detail = nil
        XCTAssertEqual(Deck.kind(c), .energy)
        var t = other("t", "Switch", "Trainer"); t.detail = nil
        XCTAssertEqual(Deck.kind(t), .trainer)
        var p = mon("p", "Abra"); p.detail = nil
        XCTAssertEqual(Deck.kind(p), .pokemon)
    }

    // MARK: Where a list stands

    func testAListSaysWhatIsHereInTheTinInAnotherBoxAndMissing() {
        let abra = mon("abra", "Abra")
        let status = DeckStatus.of([DeckLine(cardId: "abra", qty: 7)], deck: "d1", entries: [
            copy("here", "abra", qty: 1, group: "d1"),
            copy("loose", "abra", qty: 2),
            copy("filed", "abra", qty: 1, group: "divider"),
            copy("boxed", "abra", qty: 1, group: "d2"),
            copy("slab", "abra", qty: 1, grade: "psa10"),
        ], deckIds: ["d1", "d2"], card: { _ in abra })
        let line = status.lines[0]
        XCTAssertEqual(line.here, 1)
        XCTAssertEqual(line.free, [.init(entryId: "loose", qty: 2), .init(entryId: "filed", qty: 1)], "loose cards are used first")
        XCTAssertEqual(line.elsewhere, ["d2": [.init(entryId: "boxed", qty: 1)]])
        XCTAssertEqual(line.missing, 2, "a slab can't be shuffled in, so it isn't one you have")
    }

    func testACopyIsNeverCountedForTwoLines() {
        // Two prints of one Trainer on the list, two copies of the first print owned.
        let cards = ["x": other("x", "Ultra Ball", "Trainer"), "y": other("y", "Ultra Ball", "Trainer", set: "swsh9")]
        let status = DeckStatus.of([DeckLine(cardId: "y", qty: 2), DeckLine(cardId: "x", qty: 1)], deck: "d",
                                   entries: [copy("a", "x", qty: 2)], deckIds: ["d"], card: { cards[$0] })
        XCTAssertEqual(status.lines[1].freeCount, 1, "the exact print goes to its own line first")
        XCTAssertEqual(status.lines[0].freeCount, 1, "and what's left stands in for the other print")
        XCTAssertEqual(status.missing, 1)
    }

    func testCardsInTheBoxThatTheListDoesNotCallForAreExtra() {
        let cards = ["a": mon("a", "Abra"), "b": mon("b", "Mew")]
        let status = DeckStatus.of([DeckLine(cardId: "a", qty: 1)], deck: "d",
                                   entries: [copy("1", "a", qty: 2, group: "d"), copy("2", "b", group: "d")],
                                   deckIds: ["d"], card: { cards[$0] })
        XCTAssertEqual(status.here, 1)
        XCTAssertEqual(status.extra, 2)
    }

    func testACardTheCatalogDoesNotKnowStillMatchesItself() {
        let status = DeckStatus.of([DeckLine(cardId: "new-1", qty: 2)], deck: "d", entries: [copy("1", "new-1")],
                                   deckIds: ["d"], card: { _ in nil })
        XCTAssertEqual(status.free, 1)
        XCTAssertEqual(status.missing, 1)
    }

    // MARK: Moving cards

    func testTakingTwoOfFourSplitsTheStackAndKeepsTheMoney() {
        let start = [copy("s", "a", qty: 4, paid: 10)]
        let r = DeckFiling.move([.init(entryId: "s", qty: 2)], to: "d", entries: start, newId: ids)
        let after = apply(r, to: start)
        XCTAssertEqual(after.first { $0.id == "s" }?.qty, 2)
        XCTAssertEqual(after.first { $0.id == "new1" }?.qty, 2)
        XCTAssertEqual(after.first { $0.id == "new1" }?.groupId, "d")
        XCTAssertEqual(after.compactMap(\.pricePaid).reduce(0, +), 10, accuracy: 0.001)
        XCTAssertEqual(undo(r, after), start)
    }

    func testAnArrivalJoinsAnIdenticalCopyAndUndoSeparatesThem() {
        let start = [copy("a", "x", qty: 1, group: "d"), copy("b", "x", qty: 2)]
        let r = DeckFiling.move([.init(entryId: "b", qty: 2)], to: "d", entries: start, newId: ids)
        let after = apply(r, to: start)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].qty, 3)
        XCTAssertEqual(r.deleted, ["b"])
        XCTAssertEqual(undo(r, after), start)
    }

    func testDisbandingGathersEverythingBackAndUndoRefillsTheBox() {
        let start = [copy("a", "x", qty: 2), copy("b", "x", qty: 2, group: "d"), copy("c", "y", paid: 5).with { $0.groupId = "d" }]
        let r = DeckFiling.move([.init(entryId: "b", qty: 2), .init(entryId: "c", qty: 1)], to: "", entries: start, newId: ids)
        let after = apply(r, to: start)
        XCTAssertTrue(after.allSatisfy { $0.groupId.isEmpty })
        XCTAssertEqual(after.first { $0.id == "a" }?.qty, 4)
        XCTAssertEqual(after.reduce(0) { $0 + $1.qty }, 5, "no copy is made or lost")
        XCTAssertEqual(undo(r, after), start)
    }

    /// Two picks that end up folded into each other: the second lands on a row this same move made.
    func testTwoArrivalsOfOneCardJoinEachOther() {
        let start = [copy("a", "x", qty: 3, group: "g1"), copy("b", "x", qty: 1, group: "g2")]
        let r = DeckFiling.move([.init(entryId: "a", qty: 1), .init(entryId: "b", qty: 1)], to: "d", entries: start, newId: ids)
        let after = apply(r, to: start)
        XCTAssertEqual(after.filter { $0.groupId == "d" }.map(\.qty), [2])
        XCTAssertEqual(after.reduce(0) { $0 + $1.qty }, 4)
        XCTAssertEqual(undo(r, after), start)
    }

    func testThePartThatLeavesAStackTakesNoCopysOwnFacts() {
        var e = copy("s", "a", qty: 3)
        e.photos = EntryPhotos(front: "f.jpg")
        e.certNumber = "123"
        e.place = PlaceRef(placeId: "b1", page: 0, pocket: 2)
        let (rest, part) = CopySplit.take(1, from: e, newId: "n")
        XCTAssertEqual(rest?.photos?.front, "f.jpg")
        XCTAssertEqual(rest?.place?.pocket, 2)
        XCTAssertNil(part.photos)
        XCTAssertNil(part.certNumber)
        XCTAssertEqual(part.place, PlaceRef(placeId: "b1"), "one pocket never holds two rows")
    }

    // MARK: Editing a list

    func testAdjustingAList() {
        XCTAssertEqual(Deck.adjusting(nil, card: "a", by: 1), [DeckLine(cardId: "a", qty: 1)])
        XCTAssertEqual(Deck.adjusting([DeckLine(cardId: "a", qty: 1)], card: "a", by: 2), [DeckLine(cardId: "a", qty: 3)])
        XCTAssertNil(Deck.adjusting([DeckLine(cardId: "a", qty: 1)], card: "a", by: -1), "an empty list is no list")
        XCTAssertNil(Deck.adjusting(nil, card: "a", by: -1))
    }

    // MARK: Text lists

    func testReadingAPastedList() {
        let raw = DeckListText.parse("""
        Pokémon: 3
        4 Abra MEW 63
        2 Alakazam ex MEW 65 PH
        1 Umbreon VMAX BRS-TG 23

        Trainer: 2
        4x Ultra Ball SVI 196
        2 Professor's Research

        Energy: 1
        8 Basic {P} Energy SVE 5
        3 Psychic Energy 5

        Total Cards: 24
        """)
        XCTAssertEqual(raw.map(\.qty), [4, 2, 1, 4, 2, 8, 3])
        XCTAssertEqual(raw.map(\.name), ["Abra", "Alakazam ex", "Umbreon VMAX", "Ultra Ball", "Professor's Research",
                                         "Basic {P} Energy", "Psychic Energy"])
        XCTAssertEqual(raw.map(\.code), ["MEW", "MEW", "BRS-TG", "SVI", nil, "SVE", nil])
        XCTAssertEqual(raw.map(\.number), ["63", "65", "23", "196", nil, "5", nil])
        XCTAssertEqual(DeckListText.basicEnergy("Basic {P} Energy"), "psychic")
    }

    func testNamesThatLookLikeCodesStayNames() {
        XCTAssertEqual(DeckListText.parseLine("1 Porygon2")?.name, "Porygon2")
        XCTAssertEqual(DeckListText.parseLine("2 Iron Hands ex PAR 70")?.name, "Iron Hands ex")
        XCTAssertEqual(DeckListText.parseLine("1 Charizard V")?.name, "Charizard V")
        XCTAssertNil(DeckListText.parseLine("60 "))
        XCTAssertNil(DeckListText.parseLine("Trainer: 12"))
    }

    func testNumbersCompareWithoutPadding() {
        XCTAssertEqual(DeckListText.fold(number: "063"), DeckListText.fold(number: "63"))
        XCTAssertEqual(DeckListText.fold(number: "TG09"), DeckListText.fold(number: "tg9"))
        XCTAssertNotEqual(DeckListText.fold(number: "100"), DeckListText.fold(number: "10"))
        XCTAssertEqual(DeckListText.fold(number: "000"), DeckListText.fold(number: "0"))
    }

    func testResolvingPicksThePrintNamedAndSaysWhenItCannot() {
        let newest = mon("sv08-9", "Abra", set: "sv08", number: "009")
        let exact = mon("sv03.5-063", "Abra", set: "sv03.5", number: "063")
        let gallery = mon("swsh9-TG23", "Umbreon VMAX", set: "swsh9", number: "TG23")
        let promo = mon("swshp-SWSH284", "Mew", set: "swshp", number: "SWSH284")
        let r = DeckListText.resolve(DeckListText.parse("""
        4 Abra MEW 63
        1 Abra MEW 999
        1 Abra
        1 Abra XYZ 63
        1 Umbreon VMAX BRS-TG 23
        1 Mew PR-SW 284
        2 Nobody SVI 1
        """)) { line in
            switch line.name {
            case "Abra": return [newest, exact]
            case "Umbreon VMAX": return [gallery]
            case "Mew": return [promo]
            default: return []
            }
        }
        XCTAssertEqual(r.lines, [DeckLine(cardId: "sv03.5-063", qty: 5), DeckLine(cardId: "sv08-9", qty: 2),
                                 DeckLine(cardId: "swsh9-TG23", qty: 1), DeckLine(cardId: "swshp-SWSH284", qty: 1)])
        XCTAssertEqual(r.otherPrint, ["1 Abra MEW 999"])
        XCTAssertEqual(r.unknown, ["2 Nobody SVI 1"])
    }

    func testAWrittenListReadsBackAsTheSameDeck() {
        let cards = [
            "a": mon("a", "Abra", set: "sv03.5", number: "063"),
            "u": other("u", "Ultra Ball", "Trainer", set: "sv01", number: "196"),
            "n": other("n", "Brand New Item", "Trainer", set: "zz99", number: "12"),
            "e": other("e", "Basic Psychic Energy", "Energy", set: "sve", number: "005"),
        ]
        let lines = [DeckLine(cardId: "e", qty: 8), DeckLine(cardId: "a", qty: 4), DeckLine(cardId: "n", qty: 1), DeckLine(cardId: "u", qty: 4)]
        let text = DeckListText.text(lines, card: { cards[$0] })
        XCTAssertTrue(text.contains("4 Abra MEW 63"))
        XCTAssertTrue(text.contains("1 Brand New Item\n"), "a set with no code yet is written by name")
        XCTAssertTrue(text.hasSuffix("Total Cards: 17"))
        let back = DeckListText.resolve(DeckListText.parse(text)) { l in cards.values.filter { $0.name == l.name } }
        XCTAssertEqual(back.lines.sorted { $0.cardId < $1.cardId }, lines.sorted { $0.cardId < $1.cardId })
        XCTAssertTrue(back.unknown.isEmpty)
    }

    func testEverySetHasOneCodeAndItLooksUpItself() {
        for set in ["sv01", "sv03.5", "swsh9", "me02.5", "sm115", "svp"] {
            let code = SetCodes.code(forSet: set)
            XCTAssertNotNil(code, set)
            XCTAssertTrue(SetCodes.lookup(code: code, number: "1").sets.contains(set), set)
        }
        XCTAssertEqual(SetCodes.lookup(code: "PR-SV", number: "53").sets, ["svp"])
        XCTAssertEqual(SetCodes.lookup(code: "BRS-TG", number: "TG23").number, "TG23")
    }

    // MARK: Sorting

    func testTypeAndStageSortsKeepTrainersAndEnergyLast() {
        let cards = [
            "e": other("e", "Fire Energy", "Energy"), "t": other("t", "Switch", "Trainer", kind: "Item"),
            "s": other("s", "Iono", "Trainer", kind: "Supporter"),
            "p2": mon("p2", "Alakazam", type: "Psychic", stage: "Stage2"), "p1": mon("p1", "Abra", type: "Psychic"),
            "f1": mon("f1", "Vulpix", type: "Fire"),
        ]
        let entries = cards.keys.sorted().map { copy($0, $0) }
        func order(_ s: TinSort) -> [String] {
            TinSorting.sorted(entries, by: s, card: { cards[$0] }, setDate: { _ in nil }, value: { _ in nil }).map(\.id)
        }
        XCTAssertEqual(order(.type), ["f1", "p1", "p2", "t", "s", "e"])
        XCTAssertEqual(order(.stage), ["f1", "p1", "p2", "t", "s", "e"])
    }

    // MARK: The card's own facts (#197)

    func testOtherPrintsNameOnlyMovesThisCardLacksAndCollapseReprints() {
        let mine = mon("me", "Abra", moves: ["Teleport"])
        let out = OtherPrints.of(mine, among: [
            mine,
            mon("same", "Abra", moves: ["Teleport"], set: "old"),
            mon("old1", "Abra", moves: ["Psyshot", "Teleport"], set: "old"),
            mon("new1", "Abra", moves: ["Psyshot", "Teleport"], set: "new"),
            mon("mid", "Abra", moves: ["Beam"], set: "mid"),
        ], setDate: { ["old": "2000-01-01", "mid": "2010-01-01", "new": "2020-01-01"][$0] })
        XCTAssertEqual(out.map(\.id), ["new1", "mid"])
        XCTAssertEqual(out.map(\.newMoves), [["Psyshot"], ["Beam"]])
    }

    func testCombatLineOnlySaysWhatIsPrinted() {
        var c = mon("a", "Abra")
        XCTAssertTrue(CardFacts.combat(c).isEmpty)
        c.detail?.weaknesses = [CardTypeValue(type: "Darkness", value: "×2")]
        c.detail?.retreat = 0
        XCTAssertEqual(CardFacts.combat(c).map(\.label), ["Weakness", "Retreat"])
        XCTAssertEqual(CardFacts.humanStage("Stage 1"), "Stage 1", "already spaced is left alone")
        XCTAssertFalse(CardFacts.hasPlayText(other("x", "Unknown", "Trainer")))
    }
}

private extension CollectionEntry {
    func with(_ change: (inout CollectionEntry) -> Void) -> CollectionEntry { var e = self; change(&e); return e }
}
