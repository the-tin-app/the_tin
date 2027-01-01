import XCTest
@testable import TheTin

/// The view-only tin link (web viewer): what goes in it, and how the app routes one it receives.
@MainActor
final class CollectionShareTests: XCTestCase {
    func entry(_ id: String, _ card: String, group: String, qty: Int = 1, condition: String? = "NM",
               grade: String? = nil, sold: Bool = false, variant: CardVariant? = nil) -> CollectionEntry {
        var e = CollectionEntry(id: id, cardId: card, groupId: group, qty: qty, condition: condition, grade: grade,
                                pricePaid: 99, acquiredAt: nil, acquiredFrom: "Shop", addedAt: Date())
        e.variant = variant?.rawValue
        if sold { e.soldAt = Date(); e.soldFor = 120 }
        return e
    }

    func testItemsGoDividerByDividerThenByNameWithNoPriceAndNoSoldCopies() async throws {
        let store = try FixtureCatalog.make()
        let repo = InMemoryCollectionRepository()
        try await repo.replaceAll(
            groups: [CardGroup(id: "g2", name: "Binder", sortOrder: 1, createdAt: Date()),
                     CardGroup(id: "g1", name: "Grails", sortOrder: 0, createdAt: Date())],
            entries: [entry("a", "swsh7-12", group: "g2"),
                      entry("b", "swsh7-215", group: "g1", qty: 2, condition: "LP"),
                      entry("c", "swsh7-94", group: "g1", grade: "psa9"),
                      entry("d", "swsh7-94", group: ""),
                      entry("e", "swsh7-215", group: "g2", sold: true)],
            sealed: [])
        let model = CollectionModel(repository: repo, store: store)
        await model.start()
        defer { UserDefaults.standard.removeObject(forKey: "hasCards"); try? store.close() }
        for _ in 0..<500 where model.entries.count < 4 { await Task.yield(); try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.entries.count, 4, "the model already hides sold copies; ShareItems filters too")

        let items = ShareItems.collection(model, store: store)
        XCTAssertEqual(items.map(\.c), ["swsh7-215", "swsh7-94", "swsh7-12", "swsh7-94"],
                       "Grails (order 0) by name, then Binder, then no divider; the sold copy is left out")
        XCTAssertEqual(items.map(\.b), ["Grails", "Grails", "Binder", nil])
        XCTAssertEqual(items[0].n, "Rayquaza VMAX")
        XCTAssertEqual(items[0].s, "Evolving Skies")
        XCTAssertEqual(items[0].q, 2)
        XCTAssertEqual(items[0].d, "LP")
        XCTAssertEqual(items[1].g, "PSA 9", "a graded row with no grader saved is PSA")
        XCTAssertTrue(items.allSatisfy { $0.t == nil }, "no price of any kind")

        // And the bytes: nothing about money or where a card came from reaches the link.
        let raw = String(data: try JSONEncoder().encode(ShareList.Payload(k: .collection, i: items)), encoding: .utf8)!
        for leak in ["99", "120", "Shop", "pricePaid", "soldFor"] { XCTAssertFalse(raw.contains(leak), leak) }
    }

    func testALiveCollectionLinkOpensInTheBrowserNotAScreen() async throws {
        let link = LiveShare.newLink(kind: .collection)
        let payload = ShareList.Payload(k: .collection, i: [ShareList.Item(c: "swsh7-215", q: 1, b: "Grails")])
        let blob = try LiveShare.seal(try ShareList.encodeRaw(payload), for: link)
        let model = AppModel.makeDefault(skipFirebase: true)
        model.fetchLiveShare = { _ in blob }
        let trades = model.tradeRouteToken, wants = model.wantListRouteToken
        model.handleDeepLink(link.url())
        await model.liveLinkTask?.value
        XCTAssertEqual(model.pendingExternalURL, link.url())
        XCTAssertEqual(model.tradeRouteToken, trades)
        XCTAssertEqual(model.wantListRouteToken, wants)
    }

    func testOlderPayloadsStillDecodeAndTheNewFieldsAreOptional() throws {
        let old = #"{"v":1,"k":"trade","i":[{"c":"base1-4","q":2,"d":"NM"}]}"#
        let decoded = try JSONDecoder().decode(ShareList.Payload.self, from: Data(old.utf8))
        XCTAssertNil(decoded.i[0].g)
        XCTAssertNil(decoded.i[0].b)
        let encoded = String(data: try JSONEncoder().encode(decoded), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("\"b\""), "nil fields stay out of want and trade links")
    }
    func testTinItemsCarryNumberPrintingAndAnArtPathNeverAURL() async throws {
        let store = try FixtureCatalog.make()
        let repo = InMemoryCollectionRepository()
        try await repo.replaceAll(
            groups: [CardGroup(id: "g1", name: "Binder", sortOrder: 0, createdAt: Date())],
            entries: [entry("a", "swsh7-215", group: "g1", variant: .reverseHolo),
                      entry("b", "swsh7-94", group: "g1", variant: .regular),
                      entry("c", "swsh7-12", group: "g1")],
            sealed: [])
        let model = CollectionModel(repository: repo, store: store)
        await model.start()
        defer { UserDefaults.standard.removeObject(forKey: "hasCards"); try? store.close() }
        for _ in 0..<500 where model.entries.count < 3 { await Task.yield(); try await Task.sleep(for: .milliseconds(10)) }

        let items = Dictionary(uniqueKeysWithValues: ShareItems.collection(model, store: store).map { ($0.c, $0) })
        let rayquaza = try XCTUnwrap(items["swsh7-215"])
        XCTAssertEqual(rayquaza.u, "215")
        XCTAssertEqual(rayquaza.v, "Reverse Holo")
        XCTAssertEqual(rayquaza.a, "en/swsh/swsh7/215", "the path only; the page adds the host")
        XCTAssertNil(rayquaza.x, "no TCGplayer fallback when TCGdex has the art")

        let other = try XCTUnwrap(items["swsh7-94"])
        XCTAssertEqual(other.u, "94")
        XCTAssertNil(other.v, "regular is the default and stays out")
        XCTAssertNil(other.a)
        XCTAssertEqual(other.x, 2, "TCGplayer product id when TCGdex has no art")

        let bare = try XCTUnwrap(items["swsh7-12"])
        XCTAssertNil(bare.a); XCTAssertNil(bare.x); XCTAssertNil(bare.v)

        let raw = String(data: try JSONEncoder().encode(ShareList.Payload(k: .collection, i: Array(items.values))),
                         encoding: .utf8)!
        XCTAssertFalse(raw.contains("http"), "no URL of any kind travels in the payload")
    }

    func testOnlyAWellFormedTCGdexBaseBecomesAnArtPath() {
        func card(_ base: String?) -> CardRecord {
            CardRecord(id: "x", setId: "s", number: "1", name: "N", hp: nil, types: [], rarity: nil, artist: nil,
                       imageBase: base, imageUrl: nil, tcgplayerId: nil)
        }
        XCTAssertEqual(ShareItems.tcgdexArtPath(card("https://assets.tcgdex.net/en/sv/sv03.5/006")), "en/sv/sv03.5/006")
        XCTAssertEqual(ShareItems.tcgdexArtPath(card("https://assets.tcgdex.net/en/swsh/swsh7/TG20")), "en/swsh/swsh7/TG20")
        for bad in [nil, "", "https://evil.example/en/swsh/swsh7/215", "http://assets.tcgdex.net/en/swsh/swsh7/215",
                    "https://assets.tcgdex.net.evil.example/en/a/b/c", "https://assets.tcgdex.net/en/swsh/../215/x",
                    "https://assets.tcgdex.net/en//swsh7/215", "https://assets.tcgdex.net/en/swsh/swsh7/215/high.webp",
                    "https://assets.tcgdex.net/en/swsh/swsh7/2 15", "https://assets.tcgdex.net/en/swsh/swsh7/215?x=1",
                    "https://assets.tcgdex.net/en/swsh/swsh7/\"onerror"] {
            XCTAssertNil(ShareItems.tcgdexArtPath(card(bad)), bad ?? "nil")
        }
    }

    /// The Worker refuses a share over 256 KiB (`workers/tin-backup/src/shareLimits.ts`). The
    /// cap applies to the sealed gzip, so check a realistic tin and a very large one.
    func testABigTinStillFitsUnderTheShareCap() throws {
        func tin(_ n: Int) -> ShareList.Payload {
            ShareList.Payload(k: .collection, i: (0..<n).map { i in
                ShareList.Item(c: "sv\(i % 12)-\(i)", n: "Card name number \(i) ex", s: "Scarlet & Violet set \(i % 12)",
                               q: 1 + i % 3, d: "NM", g: i % 9 == 0 ? "Grade 10" : nil, b: "Divider \(i % 8)",
                               u: "\(i)/198", v: i % 4 == 0 ? "Reverse Holo" : nil,
                               a: i % 5 == 0 ? nil : "en/sv/sv0\(i % 9)/\(i)", x: i % 5 == 0 ? 500_000 + i : nil)
            })
        }
        let cap = 256 * 1024
        for (rows, limit) in [(155, 20 * 1024), (3_000, cap)] {
            let link = LiveShare.newLink(kind: .collection)
            let sealed = try LiveShare.seal(try ShareList.encodeRaw(tin(rows)), for: link)
            print("share size: \(rows) rows -> \(sealed.count) bytes sealed")
            XCTAssertLessThan(sealed.count, limit, "\(rows) rows")
        }
    }
    func testTheGradeNamesItsGraderButNeverTheCert() {
        func graded(_ grade: String?, grader: String? = nil, label: String? = nil) -> CollectionEntry {
            var e = entry("a", "swsh7-215", group: "", grade: grade)
            e.grader = grader; e.gradeLabel = label; e.certNumber = "84512345"
            return e
        }
        XCTAssertEqual(ShareItems.gradeText(graded("psa10")), "PSA 10")
        XCTAssertEqual(ShareItems.gradeText(graded("psa10", grader: GradingCompany.tag.rawValue)), "TAG 10")
        XCTAssertEqual(ShareItems.gradeText(graded("psa9", grader: GradingCompany.bgs.rawValue, label: "9.5")), "BGS 9.5")
        XCTAssertEqual(ShareItems.gradeText(graded("psa10", grader: GradingCompany.tag.rawValue, label: "Pristine 10")),
                       "TAG Pristine 10")
        XCTAssertEqual(ShareItems.gradeText(graded("psa8", grader: GradingCompany.cgc.rawValue, label: "  ")), "CGC 8")
        XCTAssertEqual(ShareItems.gradeText(graded("psa7", grader: GradingCompany.other.rawValue)), "Grade 7")
        XCTAssertNil(ShareItems.gradeText(graded(nil, grader: GradingCompany.tag.rawValue)), "raw copies have no grade")

        let item = ShareList.Item(c: "swsh7-215", q: 1, g: ShareItems.gradeText(graded("psa10")))
        let raw = String(data: try! JSONEncoder().encode(ShareList.Payload(k: .collection, i: [item])), encoding: .utf8)!
        XCTAssertFalse(raw.contains("84512345"), "the cert number stays out of the link")
    }

    /// A slab up for trade went out as a raw Near Mint card.
    func testASlabUpForTradeIsSentAsItsGrade() {
        var slab = entry("a", "swsh7-94", group: "", grade: "psa9")
        slab.grader = "cgc"
        let item = ShareItems.trade(slab, card: nil, setName: nil)
        XCTAssertEqual(item.g, "CGC 9")
        XCTAssertNil(item.d)
        let raw = ShareItems.trade(entry("b", "swsh7-94", group: "", condition: "LP"), card: nil, setName: nil)
        XCTAssertEqual(raw.d, "LP")
        XCTAssertNil(raw.g)
    }

    /// "Black Label" alone said neither that it was a 10 nor, to the app reading the link, that it
    /// was a slab at all.
    func testALabelWithNoNumberStillSaysTheGrade() throws {
        var e = entry("a", "swsh7-94", group: "", grade: "psa10")
        e.grader = "bgs"; e.gradeLabel = "Black Label"
        XCTAssertEqual(ShareItems.gradeText(e), "BGS 10 Black Label")
        let slab = try XCTUnwrap(ShareItems.Slab("BGS 10 Black Label"))
        XCTAssertEqual(slab.grade, .psa10)
        XCTAssertEqual(slab.grader, .bgs)
        XCTAssertEqual(slab.words, "Black Label")
    }

    func testAGradeReadsBackAsItWasWritten() throws {
        for grader in GradingCompany.allCases {
            for grade in Grade.allCases {
                var e = entry("a", "swsh7-94", group: "", grade: grade.rawValue)
                e.grader = grader.rawValue
                let text = try XCTUnwrap(ShareItems.gradeText(e))
                let slab = try XCTUnwrap(ShareItems.Slab(text), text)
                XCTAssertEqual(slab.grade, grade, text)
                XCTAssertEqual(slab.grader, grader, text)
            }
        }
        XCTAssertEqual(ShareItems.Slab("TAG Pristine 10")?.words, "Pristine 10")
        XCTAssertNil(ShareItems.Slab("mint"))
        XCTAssertNil(ShareItems.Slab(""))
    }
}
