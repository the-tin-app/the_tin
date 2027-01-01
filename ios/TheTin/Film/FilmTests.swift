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

    private let names = ["Eevees", "Vintage", "Promos", "Trainers", "Japanese", "Doubles"]

    private func strip(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ", ")).firstMatch
    }

    private func order(_ when: String) {
        let found = names.map { ($0, strip($0)) }.filter { $0.1.exists }
        print("WHERE", when, found.sorted { $0.1.frame.minY < $1.1.frame.minY }.map { "\($0.0)@\(Int($0.1.frame.minY))" })
        print("WHERE", when, app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'draglog'")).firstMatch.label)
    }

    private func show() {
        for _ in 0..<6 where !(strip("Doubles").exists && strip("Doubles").frame.maxY < app.frame.maxY - 90) { app.swipeUp(velocity: .slow); sleep(1) }
    }

    private func drag(_ a: String, to b: String, hold: Double = 2, _ name: String) {
        order("before " + name)
        mark("long-" + name)
        strip(a).press(forDuration: 1.0, thenDragTo: strip(b), withVelocity: .slow, thenHoldForDuration: hold)
        order("just after " + name)
        sleep(3)
        order("settled " + name)
    }

    func test1Cards() {
        launch(); show()
        drag("Eevees", to: "Trainers", "cards-down")
        drag("Doubles", to: "Vintage", "cards-up")
    }

    func test2News() {
        launch(["-tinHomeLayout", "news"]); show()
        drag("Eevees", to: "Trainers", "news-down")
    }
}
