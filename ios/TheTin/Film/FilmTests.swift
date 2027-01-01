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

    func test1DividerFlip() {
        launch()
        tap("Eevees"); tap("Flip through")
        tap("Entry actions"); tap("Card details", mark: "pager-in"); onCard("pager in, want Testmon 13"); back("pager-back"); onCard("pager back, want Eevees")
    }

    func test2Loose() {
        launch()
        tap("Big binder"); tap("here without a pocket"); tap("Testmon 45", mark: "loose-in"); onCard("loose in, want 45"); back("loose-back"); onCard("loose back, want Without")
    }

    func test3Places() {
        launch()
        tap("More", exact: true); tap("Places"); tap("Big binder"); tap("Testmon 17", mark: "places-in"); onCard("places in, want 17"); back("places-back"); onCard("places back, want binder")
    }

    func test4Species() {
        launch()
        tap("Eevees"); tap("Testmon 14"); tap("Alphamon"); onCard("species"); tap("Testmon 13", mark: "species-in"); onCard("species in, want 13"); back("species-back"); onCard("species back, want Alphamon")
    }
}
