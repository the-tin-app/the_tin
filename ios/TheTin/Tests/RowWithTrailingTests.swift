import SwiftUI
import XCTest
@testable import TheTin

/// Drawn, because what matters is that ordinary text sizes look exactly as they did.
@MainActor
final class RowWithTrailingTests: XCTestCase {
    private func picture(_ view: some View, _ size: DynamicTypeSize, width: CGFloat? = 320) throws -> UIImage {
        let renderer = ImageRenderer(content: view.frame(width: width).environment(\.dynamicTypeSize, size))
        renderer.scale = 2
        return try XCTUnwrap(renderer.uiImage)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Charizard ex from a set with a long name").lineLimit(1)
            Text("×1 · Holo · NM").font(.caption)
        }
    }

    func testOrdinarySizesAreDrawnAsBefore() throws {
        for size in [DynamicTypeSize.xSmall, .large, .xxxLarge] {
            let before = HStack(spacing: 12) {
                Color.gray.frame(width: 44, height: 61)
                words
                Spacer(minLength: 8)
                Text("$831.25").font(.caption.bold())
            }
            let after = HStack(spacing: 12) {
                Color.gray.frame(width: 44, height: 61)
                RowWithTrailing(minGap: 8) { words } trailing: { Text("$831.25").font(.caption.bold()) }
            }
            XCTAssertEqual(try picture(before, size).pngData(), try picture(after, size).pngData(), "\(size)")
        }
    }

    func testThePriceStandsOnOneLineUnderTheNameAtTheLargestSize() throws {
        let size = DynamicTypeSize.accessibility5
        let name = try picture(Text("Mew"), size).size.height
        let price = try picture(Text("$831.25"), size, width: nil).size.height
        let row = try picture(HStack { RowWithTrailing { Text("Mew") } trailing: { Text("$831.25") } }, size).size.height
        XCTAssertEqual(row, name + 4 + price, accuracy: 2)
    }
}
