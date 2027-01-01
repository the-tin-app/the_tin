import XCTest
@testable import TheTin

final class FirstDownloadTests: XCTestCase {
    func testItSaysHowBigItIsThenHowFarThenThatItIsUnpacking() {
        var d = FirstDownload(totalBytes: 67_000_000)
        XCTAssertTrue(d.summary.contains("67"), d.summary)
        XCTAssertTrue(d.summary.hasSuffix("to download"))
        d.advance(to: 0.5)
        XCTAssertTrue(d.summary.contains("33.5") && d.summary.contains("67"), d.summary)
        d.advance(to: 1)
        XCTAssertTrue(d.isUnpacking)
        XCTAssertFalse(d.summary.contains("67"))
    }

    /// Progress arrives through unordered hops to the main actor.
    func testItNeverGoesBackwards() {
        var d = FirstDownload(totalBytes: 100)
        d.advance(to: 0.62)
        d.advance(to: 0.61)
        XCTAssertEqual(d.fraction, 0.62)
        d.advance(to: 7)
        XCTAssertEqual(d.fraction, 1)
    }

    /// "Check your connection" used to be the answer to everything.
    func testTheConnectionIsBlamedOnlyWhenItIsTheConnection() {
        func said(_ e: Error) -> String { FirstDownload.failureMessage(for: e).lowercased() }
        XCTAssertTrue(said(URLError(.notConnectedToInternet)).contains("offline"))
        XCTAssertTrue(said(URLError(.networkConnectionLost)).contains("connection dropped"))
        XCTAssertTrue(said(CatalogError.httpStatus(503)).contains("server"))
        XCTAssertFalse(said(CatalogError.httpStatus(503)).contains("check your connection"))
        XCTAssertTrue(said(CatalogError.checksumMismatch).contains("damaged"))
        XCTAssertTrue(said(CocoaError(.fileWriteOutOfSpace)).contains("room"))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 512,
                              userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        XCTAssertTrue(said(wrapped).contains("room"))
    }
}
