import CoreImage
import SwiftUI
import XCTest
@testable import TheTin

/// The printable sync recovery page: page → scan → the same key, and every way a scan can be wrong.
@MainActor
final class RecoveryQRTests: XCTestCase {
    let root = Data((0..<32).map { UInt8(($0 * 37 + 11) & 0xFF) })
    var code: String { RecoveryCode.encode(root: root) }

    /// What a camera would read off the rendered page: every QR found in the image.
    private func scan(_ image: UIImage) -> [String] {
        guard let ci = CIImage(image: image),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        return detector.features(in: ci).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    func testThePrintedPageScansBackToTheSameKey() throws {
        let renderer = ImageRenderer(content: RecoveryPageView(code: code, date: Date(timeIntervalSince1970: 1_766_534_400)))
        renderer.scale = 2
        let page = try XCTUnwrap(renderer.uiImage)
        let found = scan(page)
        XCTAssertEqual(found, [RecoveryQR.payload(code: code)], "exactly one code on the page, and it's ours")
        XCTAssertEqual(RecoveryQR.read(found[0]), .root(root))
    }

    func testTheCodeIsNotALink() {
        let payload = RecoveryQR.payload(code: code)
        XCTAssertNil(URL(string: payload)?.host, "a phone camera must have nowhere to send it")
        XCTAssertFalse(payload.lowercased().contains("http"))
    }

    func testADamagedCodeIsSaidToBeDamaged() {
        var symbols = Array(code)
        let i = symbols.firstIndex { $0 != "-" }!
        symbols[i] = symbols[i] == "7" ? "8" : "7"
        XCTAssertEqual(RecoveryQR.read(RecoveryQR.prefix + String(symbols)), .damaged)
        XCTAssertEqual(RecoveryQR.read(RecoveryQR.prefix + String(code.dropLast(6))), .damaged, "cut off")
    }

    func testOtherCodesAreTurnedAwayByName() {
        XCTAssertEqual(RecoveryQR.read("https://thetinapp.com/c/base1-4?v=1&e=abc#r=AAAA.BBBB"), .cardLabel)
        XCTAssertEqual(RecoveryQR.read("WIFI:S:Home;T:WPA;P:hunter2;;"), .notRecovery)
        XCTAssertEqual(RecoveryQR.read("https://example.com/menu"), .notRecovery)
        XCTAssertEqual(RecoveryQR.read("TINSYNC:2:SOMETHING-NEWER"), .notRecovery, "a later format isn't 'damaged'")
    }

    func testAQRMadeFromTheTypedCodeStillRestores() {
        XCTAssertEqual(RecoveryQR.read(code), .root(root))
        XCTAssertEqual(RecoveryQR.read(code.lowercased().replacingOccurrences(of: "-", with: " ")), .root(root))
    }

    func testThePDFIsWrittenProtectedAndCanBeRemoved() async throws {
        let made = await RecoveryPageView.makePDF(code: code)
        let url = try XCTUnwrap(made)
        let data = try Data(contentsOf: url)
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
