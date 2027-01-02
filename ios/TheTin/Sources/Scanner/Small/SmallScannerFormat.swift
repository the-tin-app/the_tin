import CoreGraphics
import Foundation

/// The small scanner's recipe, format 1: every picture size, crop and weight the models were trained
/// and scored with. Plain arithmetic on purpose, with nothing of Apple's in it, so an Android app can
/// follow the same lines. `SmallCardReader` supplies the two things that do differ per platform:
/// running a model and moving pixels.
///
/// In order, for one camera picture:
/// 1. Shrink the whole picture into a 256 × 256 square, black bars around it. The finder says whether
///    there is a card, and where its four corners are, starting at the card's own top left.
/// 2. Straighten the card to 660 × 920.
/// 3. Shrink that to 224 × 312 for the whole-card model: 128 numbers.
/// 4. In gray, 320 wide, cut three strips around the name and three around the number, a few lines
///    apart, for the strip model: 128 numbers each.
/// 5. Compare with every card: whole card + 0.4 × (best name strip + best number strip).
enum SmallScannerFormat {
    static let finderSize = 256
    static let finderGrid = 64
    static let presenceFloor: Float = 0.5

    static let cardWidth = 660, cardHeight = 920
    static let wholeWidth = 224, wholeHeight = 312

    static let stripWidth = 320, stripHeight = 64
    /// The top and the bottom of the card the strips are cut from, in lines of the 320-wide picture.
    static let bandHeight = 112
    static let bandPadding = 16
    static let nameLine = 0, numberLine = 48
    static let stripShifts = [-12, 0, 12]
    static let stripWeight: Float = 0.4

    static let codeLength = 128

    /// How a picture sits in the finder's square.
    struct Letterbox: Equatable {
        let scale: Double
        let width: Int, height: Int
        let left: Int, top: Int

        init(pictureWidth w: Int, pictureHeight h: Int) {
            let size = SmallScannerFormat.finderSize
            scale = Double(size) / Double(max(w, h))
            // Halves go to the even number, as Python's round() does.
            width = max(1, Int((Double(w) * scale).rounded(.toNearestOrEven)))
            height = max(1, Int((Double(h) * scale).rounded(.toNearestOrEven)))
            left = (size - width) / 2
            top = (size - height) / 2
        }
    }

    /// The finder's four corners in picture pixels (origin top left), in the card's own order:
    /// top left, top right, bottom right, bottom left. `heat` is 4 × 64 × 64, `offset` 8 × 64 × 64
    /// (x then y for each corner).
    static func corners(heat: [Float], offset: [Float], box: Letterbox) -> [CGPoint]? {
        let cells = finderGrid * finderGrid
        guard heat.count == 4 * cells, offset.count == 8 * cells else { return nil }
        let stride = Double(finderSize / finderGrid)
        return (0..<4).map { corner in
            var best = 0
            for cell in 1..<cells where heat[corner * cells + cell] > heat[corner * cells + best] { best = cell }
            let x = Double(best % finderGrid) + Double(offset[2 * corner * cells + best]) + 0.5
            let y = Double(best / finderGrid) + Double(offset[(2 * corner + 1) * cells + best]) + 0.5
            return CGPoint(x: (x * stride - Double(box.left)) / box.scale,
                           y: (y * stride - Double(box.top)) / box.scale)
        }
    }

    /// Four corners that could be a card: going round one way, no corner folded in, and big enough
    /// to read. The finder can put two corners on a neighbouring card, and straightening that would
    /// make a picture of nothing.
    static func isCardShaped(_ c: [CGPoint], pictureWidth: Int, pictureHeight: Int) -> Bool {
        guard c.count == 4 else { return false }
        var area = 0.0
        for i in 0..<4 {
            let a = c[i], b = c[(i + 1) % 4], d = c[(i + 2) % 4]
            let turn = (b.x - a.x) * (d.y - b.y) - (b.y - a.y) * (d.x - b.x)
            guard turn > 0 else { return false }
            area += Double(a.x * b.y - b.x * a.y) / 2
        }
        return area >= 0.02 * Double(pictureWidth * pictureHeight)
    }

    /// First line of each strip, counted in the band after its 16 repeated lines are added above.
    static func stripStarts(line: Int) -> [Int] {
        stripShifts.map { min(max(line + $0 + bandPadding, 0), bandHeight + 2 * bandPadding - stripHeight) }
    }

    /// Cuts the six strips (three for the name, three for the number) out of a gray picture of the
    /// card that is 320 wide.
    static func strips(gray: [UInt8], height: Int) -> [[UInt8]] {
        guard height >= bandHeight, gray.count == stripWidth * height else { return [] }
        func cut(bandTop: Int, line: Int) -> [[UInt8]] {
            stripStarts(line: line).map { start in
                var out = [UInt8]()
                out.reserveCapacity(stripWidth * stripHeight)
                for row in 0..<stripHeight {
                    let inBand = min(max(start + row - bandPadding, 0), bandHeight - 1)
                    let from = (bandTop + inBand) * stripWidth
                    out.append(contentsOf: gray[from..<(from + stripWidth)])
                }
                return out
            }
        }
        return cut(bandTop: 0, line: nameLine) + cut(bandTop: height - bandHeight, line: numberLine)
    }

    static func sigmoid(_ x: Float) -> Float { 1 / (1 + exp(-x)) }
}
