import XCTest
@testable import TheTin

/// VoiceOver: what is said without the focus moving, and how long there is to act on it.
final class SpokenAloudTests: XCTestCase {
    func testUndoWaitsLongerWhenItHasToBeHeardAndFound() {
        XCTAssertEqual(ToastWindow.undo(assisted: false), .seconds(6))
        XCTAssertGreaterThanOrEqual(ToastWindow.undo(assisted: true), .seconds(20))
        XCTAssertEqual(ToastWindow.confirmation(assisted: false), .seconds(5))
        XCTAssertGreaterThanOrEqual(ToastWindow.confirmation(assisted: true), .seconds(20))
    }

    func testAScanSaysWhichCard() {
        XCTAssertEqual(SpokenAloud.scanned(name: "Umbreon V", number: "94", isWanted: false), "Added Umbreon V, number 94.")
        XCTAssertEqual(SpokenAloud.scanned(name: "Umbreon V", number: nil, isWanted: true),
                       "Added Umbreon V. It's on your wishlist.")
    }

    func testARemovalSaysItCanBeUndone() {
        XCTAssertTrue(SpokenAloud.undoOffer("Removed Pikachu").hasPrefix("Removed Pikachu. Undo"))
    }
}
