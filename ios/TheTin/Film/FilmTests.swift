import XCTest

final class FilmTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ args: [String] = [], env: [String: String] = [:]) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchEnvironment["ZOOMFILM"] = "1"
        for (k, v) in env { app.launchEnvironment[k] = v }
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

    private func order(_ when: String) { places(when) }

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

    private func strips(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name + ", ")).firstMatch
    }

    /// By the handle, at the strip's right end.
    private func pull(_ a: String, to b: String, _ name: String) {
        places("before " + name)
        mark("long-" + name)
        let from = strips(a).coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.7))
        let to = strips(b).coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.7))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
        places("just after " + name); sleep(2); places("settled " + name)
    }

    /// One look at the whole screen: asking element by element took a minute.
    private func places(_ when: String) {
        let all = names + (1...9).map { "Extra \($0)" }
        var found: [(String, CGFloat)] = []
        func walk(_ e: XCUIElementSnapshot) {
            if let n = all.first(where: { e.label.hasPrefix($0 + ", ") }), !found.contains(where: { $0.0 == n }) { found.append((n, e.frame.minY)) }
            e.children.forEach(walk)
        }
        if let top = try? app.snapshot() { walk(top) }
        print("WHERE", when, found.sorted { $0.1 < $1.1 }.map { "\($0.0)@\(Int($0.1))" }, Date().timeIntervalSince1970)
    }

    private func button(_ label: String) { app.buttons[label].firstMatch.tap(); sleep(1) }

    func test1Cards() {
        launch(); show()
        drag("Eevees", to: "Trainers", "cards-down")
        drag("Doubles", to: "Vintage", "cards-up")
        mark("long-cards-reorder"); button("Reorder dividers")
        pull("Japanese", to: "Vintage", "cards-pull")
        drag2("Promos", to: "Japanese", "cards-hold-arranging")
        mark("long-cards-done"); button("Done")
        places("done")
        app.terminate()
        launch(env: ["KEEP": "1"]); show(); places("after restart"); mark("long-cards-restart"); sleep(3)
        mark("card-open"); strip("Eevees").tap(); sleep(2)
    }

    private func drag2(_ a: String, to b: String, _ name: String) {
        places("before " + name); mark("long-" + name)
        strips(a).press(forDuration: 1.0, thenDragTo: strips(b), withVelocity: .slow, thenHoldForDuration: 1)
        sleep(2); places("settled " + name)
    }

    func test2News() {
        launch(["-tinHomeLayout", "news"]); show()
        drag("Eevees", to: "Trainers", "news-down")
        button("Reorder dividers")
        pull("Trainers", to: "Vintage", "news-pull")
    }

    func test3Many() {
        launch(env: ["MANY": "9"]); show()
        drag("Eevees", to: "Trainers", "many-down")
        button("Reorder dividers"); app.swipeUp(velocity: .slow); sleep(1)
        pull("Japanese", to: "Extra 4", "many-pull")
        mark("long-many-scroll"); app.swipeUp(velocity: .slow); sleep(1); app.swipeDown(velocity: .slow); sleep(1)
        places("many scrolled")
        // Divider settings: the color row.
        button("Done")
    }

    func test4Color() {
        launch(); show()
        strip("Vintage").press(forDuration: 1.2); sleep(1)
        app.buttons["Divider settings…"].firstMatch.tap(); sleep(1)
        mark("long-color-sheet"); sleep(2)
        app.buttons["Moss"].firstMatch.tap(); sleep(1)
        app.buttons["Save"].firstMatch.tap(); sleep(2)
        mark("long-color-after"); sleep(3)
    }
}
