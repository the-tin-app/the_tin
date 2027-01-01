import XCTest

final class FilmTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ args: [String] = []) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchEnvironment["ZOOMFILM"] = "1"
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 40), "no tabs")
        sleep(3)
    }

    private func el(_ text: String, exact: Bool = false) -> XCUIElement {
        let p = exact ? NSPredicate(format: "label == %@", text) : NSPredicate(format: "label CONTAINS %@", text)
        return app.descendants(matching: .any).matching(p).allElementsBoundByIndex.first { $0.isHittable }
            ?? app.staticTexts[text].firstMatch
    }

    private func mark(_ name: String) { print("MARK \(name) \(Date().timeIntervalSince1970)") }

    private func tap(_ text: String, exact: Bool = false, mark name: String? = nil) {
        var e = el(text, exact: exact)
        for _ in 0..<5 where !(e.exists && e.isHittable) { app.swipeUp(velocity: .slow); sleep(1); e = el(text, exact: exact) }
        guard e.exists else { XCTFail("no \(text)"); print("TREE", app.debugDescription.prefix(6000)); return }
        if let name { mark(name) }
        e.tap()
        sleep(2)
    }

    private func back(_ name: String) {
        let b = app.navigationBars.buttons.firstMatch
        guard b.exists else { XCTFail("no back"); return }
        mark(name); b.tap(); sleep(2)
    }

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func onCard(_ name: String) { print("WHERE", name, app.navigationBars.allElementsBoundByIndex.map(\.identifier)) }

    func test1Divider() {
        launch()
        tap("Eevees")
        tap("Testmon 16", mark: "divider-in"); onCard("in")
        back("divider-back"); onCard("back")
        tap("Testmon 14", mark: "divider2-in")
        mark("long-cancelled-swipe")
        at(0.005, 0.5).press(forDuration: 0.05, thenDragTo: at(0.35, 0.5), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2); onCard("after cancelled swipe, want the card")
        mark("long-edge-swipe")
        at(0.005, 0.5).press(forDuration: 0.05, thenDragTo: at(0.9, 0.5), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(2); onCard("after swipe, want the divider")
        tap("Testmon 14", mark: "divider3-in")
        mark("long-pull-down")
        at(0.5, 0.35).press(forDuration: 0.05, thenDragTo: at(0.5, 0.85), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(2); onCard("after pull down")
    }

    func test2Grid() {
        launch(["-tinLayout", "Show as grid"])
        tap("Eevees")
        tap("Testmon 16", mark: "grid-in"); back("grid-back"); onCard("back")
    }

    func test3Objects() {
        launch()
        tap("Big binder"); tap("Testmon 17", mark: "binder-in"); back("binder-back"); back("x-tin")
        tap("Top shelf"); tap("Testmon 18", mark: "case-in"); back("case-back"); back("x-tin")
        tap("Forest"); tap("Testmon 51", mark: "deck-in"); back("deck-back"); back("x-tin")
    }

    func test4Lists() {
        launch()
        app.tabBars.buttons["Movers"].tap(); sleep(2)
        tap("Testmon 2", mark: "movers-in"); back("movers-back")
        app.tabBars.buttons["Search"].tap(); sleep(1)
        let field = app.searchFields.firstMatch
        field.tap(); field.typeText("Testmon 2"); sleep(3)
        tap("Testmon 2", mark: "search-in"); back("search-back"); onCard("search")
    }

    func test5News() {
        launch(["-tinHomeLayout", "news"])
        let e = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Testmon' AND label CONTAINS 'this week'")).firstMatch
        guard e.waitForExistence(timeout: 5) else { XCTFail("no moves"); print("TREE", app.debugDescription.prefix(6000)); return }
        mark("news-in"); e.tap(); sleep(2); back("news-back")
    }

    func test6Watching() {
        launch()
        tap("Watching"); tap("Testmon 60", mark: "watching-in"); back("watching-back"); back("x-tin")
        tap("Wishlist"); onCard("wishlist")
        app.buttons["Singles"].firstMatch.tap(); sleep(2)
        tap("Testmon 62", mark: "wishlist-in"); back("wishlist-back")
    }

    func test7Set() {
        launch()
        app.tabBars.buttons["Search"].tap(); sleep(1)
        app.searchFields.firstMatch.tap(); app.searchFields.firstMatch.typeText("Evolving"); sleep(3)
        tap("cards"); sleep(1)
        tap("Testmon 5", mark: "set-in"); back("set-back"); onCard("set")
        app.tabBars.buttons["Discover"].tap(); sleep(3)
        tap("Testmon", mark: "discover-in"); back("discover-back")
    }
}
