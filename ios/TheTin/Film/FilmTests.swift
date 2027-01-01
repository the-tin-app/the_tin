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

    func test1Binder() {
        launch()
        tap("Big binder"); tap("Testmon 22", mark: "binder-in"); back("binder-back"); onCard("binder")
    }

    func test2DividerFlip() {
        launch()
        tap("Eevees"); tap("Flip through")
        tap("Entry actions"); tap("Card details", mark: "pager-in"); onCard("in"); back("pager-back"); onCard("back")
    }

    func test3SetFlip() {
        launch()
        app.tabBars.buttons["Search"].tap(); sleep(1)
        app.searchFields.firstMatch.tap(); app.searchFields.firstMatch.typeText("Evolving"); sleep(3)
        tap("cards"); sleep(1)
        tap("Flip through cards"); tap("Card details", mark: "flip-in"); onCard("in"); back("flip-back"); onCard("back")
    }

    func test4Stream() {
        launch()
        app.tabBars.buttons["Discover"].tap(); sleep(3)
        tap("Browse the catalog"); print("TREE", app.debugDescription.prefix(5000))
        tap("All Cards"); tap("Card details", mark: "stream-in"); onCard("in"); back("stream-back"); onCard("back")
    }

    func test5Other() {
        launch()
        tap("Watching"); back("x-tin")
        tap("For Trade"); tap("Testmon 14", mark: "trade-in"); back("trade-back"); onCard("trade"); back("x-tin")
        tap("Everything"); tap("Testmon 41", mark: "all-in"); back("all-back"); onCard("all")
    }
}
