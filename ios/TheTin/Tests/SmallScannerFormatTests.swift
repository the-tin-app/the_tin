import XCTest
@testable import TheTin

/// The recipe's arithmetic, checked against numbers worked out from FORMAT.md by hand.
final class SmallScannerFormatTests: XCTestCase {
    func testACameraPictureSitsInTheMiddleOfTheSquare() {
        let box = SmallScannerFormat.Letterbox(pictureWidth: 1080, pictureHeight: 1920)
        XCTAssertEqual(box.width, 144)
        XCTAssertEqual(box.height, 256)
        XCTAssertEqual(box.left, 56)
        XCTAssertEqual(box.top, 0)
        XCTAssertEqual(box.scale, 256.0 / 1920.0, accuracy: 1e-9)
    }

    func testCornersComeBackInPicturePixels() throws {
        let cells = 64 * 64
        var heat = [Float](repeating: -5, count: 4 * cells), offset = [Float](repeating: 0, count: 8 * cells)
        let spots = [(20, 10), (40, 12), (41, 50), (19, 48)]
        for (k, (x, y)) in spots.enumerated() { heat[k * cells + y * 64 + x] = 3 }
        // The second corner sits a quarter cell to the right and half a cell up.
        offset[2 * cells + 12 * 64 + 40] = 0.25
        offset[3 * cells + 12 * 64 + 40] = -0.5
        let box = SmallScannerFormat.Letterbox(pictureWidth: 1080, pictureHeight: 1920)
        let corners = try XCTUnwrap(SmallScannerFormat.corners(heat: heat, offset: offset, box: box))
        XCTAssertEqual(corners[0].x, (20.5 * 4 - 56) * 7.5, accuracy: 0.01)
        XCTAssertEqual(corners[0].y, 10.5 * 4 * 7.5, accuracy: 0.01)
        XCTAssertEqual(corners[1].x, (40.75 * 4 - 56) * 7.5, accuracy: 0.01)
        XCTAssertEqual(corners[1].y, 12 * 4 * 7.5, accuracy: 0.01)
        XCTAssertNil(SmallScannerFormat.corners(heat: [1], offset: offset, box: box))
    }

    func testOnlyAShapeThatCouldBeACardIsStraightened() {
        func shaped(_ p: [(Double, Double)]) -> Bool {
            SmallScannerFormat.isCardShaped(p.map { CGPoint(x: $0.0, y: $0.1) }, pictureWidth: 1000, pictureHeight: 1000)
        }
        XCTAssertTrue(shaped([(200, 200), (600, 220), (590, 780), (190, 760)]))
        XCTAssertTrue(shaped([(590, 780), (190, 760), (200, 200), (600, 220)]), "upside down is still a card")
        XCTAssertFalse(shaped([(200, 200), (600, 220), (190, 760), (590, 780)]), "crossed over")
        XCTAssertFalse(shaped([(600, 220), (200, 200), (190, 760), (590, 780)]), "a mirror image")
        XCTAssertFalse(shaped([(200, 200), (600, 220), (300, 300), (190, 760)]), "one corner folded in")
        XCTAssertFalse(shaped([(200, 200), (260, 200), (260, 280), (200, 280)]), "too small to read")
    }

    func testStripsAreCutFromTheNameAndTheNumber() {
        XCTAssertEqual(SmallScannerFormat.stripStarts(line: SmallScannerFormat.nameLine), [4, 16, 28])
        XCTAssertEqual(SmallScannerFormat.stripStarts(line: SmallScannerFormat.numberLine), [52, 64, 76])
        // Every line of the picture holds its own line number (halved to fit a byte).
        let height = 446
        let gray = (0..<height).flatMap { [UInt8](repeating: UInt8($0 / 2), count: 320) }
        let strips = SmallScannerFormat.strips(gray: gray, height: height)
        XCTAssertEqual(strips.count, 6)
        XCTAssertTrue(strips.allSatisfy { $0.count == 320 * 64 })
        func line(_ strip: Int, _ row: Int) -> Int { Int(strips[strip][row * 320]) }
        XCTAssertEqual(line(0, 0), 0, "above the card, its first line repeats")
        XCTAssertEqual(line(1, 63), 63 / 2)
        XCTAssertEqual(line(2, 0), 12 / 2)
        XCTAssertEqual(line(4, 0), (446 - 112 + 48) / 2)
        XCTAssertEqual(line(5, 63), 445 / 2, "below the card, its last line repeats")
    }

    func testAManifestCannotPointOutsideItsFolder() {
        for good in ["codes.bin", "finder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"] {
            XCTAssertTrue(SmallScannerManifest.isSafeName(good), good)
        }
        for bad in ["", "/etc/passwd", "../codes.bin", "a/../../b", "a//b", "a/./b", "a b", "a\\b", "codes.bin\n"] {
            XCTAssertFalse(SmallScannerManifest.isSafeName(bad), bad)
        }
    }

    func testADamagedCodeFileIsRefused() throws {
        let good = try XCTUnwrap(Data(base64Encoded: try ToyScanner.load().files["codes.bin"] ?? ""))
        XCTAssertEqual(try SmallCardCodes(data: good).ids.count, 40)
        XCTAssertThrowsError(try SmallCardCodes(data: Data("PNG".utf8) + good))
        XCTAssertThrowsError(try SmallCardCodes(data: good.prefix(good.count - 20)))
        var newer = good; newer[4] = 2
        XCTAssertThrowsError(try SmallCardCodes(data: newer)) {
            XCTAssertEqual($0 as? SmallCardCodes.ReadError, .unknownVersion(2))
        }
    }
}
