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
}
