import XCTest
@testable import TheTin

final class FeelTests: XCTestCase {
    func testAddingToWishlistIsAnAdd() {
        XCTAssertEqual(WishlistHaptic.forFlip(from: false, to: true), .added)
    }

    func testRemovingFromWishlistIsARemove() {
        XCTAssertEqual(WishlistHaptic.forFlip(from: true, to: false), .removed)
    }

    /// The trigger can re-evaluate with an unchanged value (a view refresh); that must be silent.
    func testNoFlipIsSilent() {
        XCTAssertNil(WishlistHaptic.forFlip(from: true, to: true))
        XCTAssertNil(WishlistHaptic.forFlip(from: false, to: false))
    }

    func testRefreshHapticByOutcome() {
        XCTAssertEqual(RefreshHaptic.forResult(.updated, isOffline: false), .updated)
        // "Nothing changed" is silent — the system already ticks when the pull triggers.
        XCTAssertNil(RefreshHaptic.forResult(.upToDate, isOffline: false))
        XCTAssertEqual(RefreshHaptic.forResult(.failed, isOffline: false), .failed)
        // Offline has its own banner; a warning on top would be a scolding.
        XCTAssertNil(RefreshHaptic.forResult(.failed, isOffline: true))
    }
}
