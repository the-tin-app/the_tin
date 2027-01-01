import XCTest
@testable import TheTin

/// Card rows at the accessibility text sizes, where the price goes under the name.
final class RowFitTests: XCTestCase {
    func testNamesKeepTheirLinesAtOrdinarySizes() {
        XCTAssertEqual(RowFit.nameLines(1, largeType: false), 1)
        XCTAssertEqual(RowFit.nameLines(2, largeType: false), 2)
    }

    func testNamesAreWholeAtTheAccessibilitySizes() {
        XCTAssertNil(RowFit.nameLines(1, largeType: true))
        XCTAssertNil(RowFit.nameLines(2, largeType: true))
    }

    func testTheBudgetOnItsOwnLineHasNoDot() {
        XCTAssertEqual(HuntRow.budget("$300", largeType: false), "· budget $300")
        XCTAssertEqual(HuntRow.budget("$300", largeType: true), "Budget $300")
    }
}
