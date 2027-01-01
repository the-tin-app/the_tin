import SwiftUI
import XCTest
@testable import TheTin

/// A card's picture grows into its page from every list (`CardZoom`).
@MainActor
final class CardZoomTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    /// Shows a screen with a card on it, opens the card, and hands back the page's view controller.
    private func open(_ route: @escaping (Namespace.ID) -> CardID) async throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: OneCard(route: route))
        window.makeKeyAndVisible()
        self.window = window
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            if let stack = Self.stack(in: window.rootViewController), stack.viewControllers.count == 2 {
                return try XCTUnwrap(stack.topViewController)
            }
        }
        return try XCTUnwrap(nil, "the card's page never opened")
    }

    private static func stack(in root: UIViewController?) -> UINavigationController? {
        guard let root else { return nil }
        if let found = root as? UINavigationController { return found }
        return root.children.lazy.compactMap { stack(in: $0) }.first
    }

    func testTappedCardZooms() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("iOS 17 slides") }
        let page = try await open { CardID(raw: "a", zoom: CardZoom(key: "a", space: $0)) }
        XCTAssertNotNil(page.preferredTransition)
    }

    /// A link, a toast or a scan: nothing on the screen to grow out of.
    func testLinkedCardSlides() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("iOS 17 slides") }
        let page = try await open { _ in CardID(raw: "a") }
        XCTAssertNil(page.preferredTransition)
    }

    /// Two copies of one card are two pictures, and the page remembers which one it came from.
    func testTwoCopiesAreTwoPictures() {
        let space = Namespace().wrappedValue
        XCTAssertNotEqual(CardID(raw: "a", zoom: CardZoom(key: "copy 1", space: space)),
                          CardID(raw: "a", zoom: CardZoom(key: "copy 2", space: space)))
    }

    /// A list that links to a card any other way slides, a screen that doesn't say `.cardZoomSpace()`
    /// slides too, and nothing but the motion would show it.
    func testEveryListUsesCardLink() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        var links = 0
        for file in files where !["CardZoom.swift", "NavValues.swift"].contains(file.lastPathComponent) {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("NavigationLink(value: CardID("), "\(file.lastPathComponent): use CardLink")
            if text.contains("CardLink(") || text.contains("CardPageLink(") {
                links += 1
                // The card page sets it for its other prints, which are drawn in a file of their own.
                let setElsewhere = ["CardPlaySection.swift": "the card page", "TinHomeViews.swift": "the Tin tab",
                                    "DeckLayoutView.swift": "GroupDetailView"]
                XCTAssertTrue(text.contains(".cardZoomSpace()") || setElsewhere[file.lastPathComponent] != nil,
                              "\(file.lastPathComponent): no cardZoomSpace()")
            }
            if text.contains("navigationDestination(for: CardID.self)") {
                XCTAssertTrue(text.contains(".cardPageZoom(cardID.zoom)"), "\(file.lastPathComponent): no cardPageZoom")
            }
        }
        XCTAssertGreaterThan(links, 15)
    }
}

private struct OneCard: View {
    let route: (Namespace.ID) -> CardID
    @Namespace private var space
    @State private var path: [CardID] = []

    var body: some View {
        NavigationStack(path: $path) {
            Color.blue.frame(width: 50, height: 70)
                .matchedSource(space)
                .navigationDestination(for: CardID.self) { Text("page").cardPageZoom($0.zoom) }
                .task { path = [route(space)] }
        }
    }
}

private extension View {
    func matchedSource(_ space: Namespace.ID) -> some View {
        growsIntoCardPage("a").environment(\.cardZoomSpace, space)
    }
}
