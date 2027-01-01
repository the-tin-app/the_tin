import XCTest
@testable import TheTin

/// "Dividers should not use the same colors unless you set them that way, same for the others."
final class TinColorsTests: XCTestCase {
    private func divider(_ id: String, _ age: Int, color: Int? = nil) -> CardGroup {
        CardGroup(id: id, name: id, sortOrder: age, createdAt: Date(timeIntervalSince1970: Double(age)), color: color)
    }
    private func dividers(_ n: Int) -> [CardGroup] { (0..<n).map { divider("divider-\($0)", $0) } }
    private func place(_ id: String, _ kind: PlaceKind, _ age: Int, color: Int? = nil) -> Place {
        Place(id: id, name: id, kind: kind, sortOrder: age, createdAt: Date(timeIntervalSince1970: Double(age)),
              cover: color.map { BinderCover(color: $0) })
    }
    private func colors(_ groups: [CardGroup]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: TinColors.filled(groups).map { ($0.id, $0.tint ?? -1) })
    }

    func testNoTwoDividersShareAColorNobodyPicked() {
        for n in 1...TinColors.names.count {
            XCTAssertEqual(Set(colors(dividers(n)).values).count, n, "\(n) dividers")
        }
    }

    /// The tones everything had through 1.0.8: only the ones that clashed move.
    func testAColorThatNobodyElseHasStays() {
        let all = dividers(8)
        let now = colors(all)
        var taken = Set<Int>()
        for g in all where taken.insert(TinColors.own(g.id)).inserted {
            // The oldest with this tone. It keeps it, unless one that had to move took it first.
            if now[g.id] != TinColors.own(g.id) {
                XCTAssertTrue(now.contains { $0.key != g.id && $0.value == TinColors.own(g.id) })
            }
        }
        XCTAssertEqual(now[all[0].id], TinColors.own(all[0].id), "the oldest never moves")
    }

    func testANewOneNeverChangesTheColorsYouKnow() {
        for n in 1..<20 {
            let before = colors(dividers(n)), after = colors(dividers(n + 1))
            XCTAssertEqual(before, after.filter { before[$0.key] != nil })
        }
    }

    func testTheOrderTheyStandInDoesNotMatter() {
        XCTAssertEqual(colors(dividers(10)), colors(dividers(10).reversed()))
    }

    func testAPickedColorStaysEvenWhenShared() {
        var all = dividers(5)
        all[1].tint = 3
        all[4].tint = 3
        let now = colors(all)
        XCTAssertEqual(now[all[1].id], 3)
        XCTAssertEqual(now[all[4].id], 3)
        XCTAssertEqual(now.values.filter { $0 == 3 }.count, 2, "and nobody else is given it")
    }

    func testMoreThanThereAreColorsGoRoundEvenly() {
        let n = TinColors.names.count
        let uses = Dictionary(grouping: colors(dividers(n * 2 + 1)).values, by: { $0 }).mapValues(\.count)
        XCTAssertEqual(uses.count, n)
        XCTAssertEqual(uses.values.max(), 3)
        XCTAssertEqual(uses.values.min(), 2)
    }

    /// Two of one color side by side would read as one tall divider.
    func testNeighborsNeverMatchUntilSomeoneMovesThem() {
        let all = TinColors.filled(dividers(40))
        for (a, b) in zip(all, all.dropFirst()) { XCTAssertNotEqual(a.tint, b.tint, "\(a.id) and \(b.id)") }
    }

    func testEachKindHasItsOwnSet() {
        let sky = 1
        var deck = divider("deck", 0); deck.deck = DeckBox(color: sky)
        let all = TinColors.filled([deck, divider("d", 1, color: sky)])
        XCTAssertEqual(all.map(\.tint), [sky, sky])
        XCTAssertNil(all[0].color, "a deck box keeps its color in the box")
        let shelf = TinColors.filled([place("b1", .binder, 0), place("b2", .binder, 1), place("c", .display, 2),
                                      place("box", .storage, 3)])
        XCTAssertNotEqual(shelf[0].tint, shelf[1].tint)
        XCTAssertNotNil(shelf[2].tint)
        XCTAssertNil(shelf[3].cover, "a box on a shelf has no color, and isn't given a cover")
    }

    /// Deleting one frees its color and picking one takes it. Neither moves anything else.
    func testNothingElseChangesColor() {
        for n in [3, 8, 12, 15] {
            let saved = dividers(n)
            let shown = TinColors.filled(saved)
            let known = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0.tint) })
            for i in saved.indices {
                var gone = saved; gone.remove(at: i)
                check(TinColors.keeping(shown, in: gone), in: gone, known)
                var picked = saved; picked[i].tint = shown[(i + 1) % n].tint
                check(TinColors.keeping(shown, in: picked), in: picked, known, except: picked[i].id)
            }
        }
    }

    private func check(_ kept: [CardGroup], in next: [CardGroup], _ known: [String: Int?], except: String? = nil) {
        let byId = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0) })
        for g in TinColors.filled(next.map { byId[$0.id] ?? $0 }) where g.id != except {
            XCTAssertEqual(g.tint, known[g.id] ?? nil)
        }
        XCTAssertFalse(kept.contains { $0.id == except })
    }

    func testAColorFromANewerVersionIsNotLeftBlank() {
        XCTAssertEqual(TinColors.filled([divider("a", 0, color: 400)])[0].tint, TinColors.own("a"))
    }

    func testAnOlderFileStillOpens() throws {
        let old = Data(#"{"id":"g","name":"Vintage","sortOrder":0,"createdAt":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(CardGroup.self, from: old).color)
        let new = try JSONDecoder().decode(CardGroup.self, from: JSONEncoder().encode(divider("g", 0, color: 4)))
        XCTAssertEqual(new.color, 4)
    }
}
