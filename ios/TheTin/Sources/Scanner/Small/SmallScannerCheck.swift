import CoreGraphics
import CoreVideo
import Foundation
import UIKit

/// A made-up picture that comes with the download, and the answer the training code gave for it. The
/// models can only run on an Apple device, so the phone is the first place where "the app does what
/// the training did" can be seen to be true. Run once after each install, for testers.
struct SmallScannerCheck: Codable, Equatable {
    struct Answer: Codable, Equatable { let id: String; let score: Float }
    /// File name of the picture, beside this file.
    let picture: String
    /// Corner positions in the picture's pixels, x and y, from the card's own top left.
    let corners: [[Double]]
    let answers: [Answer]

    static let folder = "check"
    static let file = "check.json"
    /// Training and phone round differently and decode JPEG differently. These allow for that and
    /// nothing more: a wrong crop, a wrong color order or a wrong strip is far outside them.
    static let cornerSlack = 6.0
    static let scoreSlack: Float = 0.08

    struct Outcome: Equatable {
        let matches: Bool
        let detail: String
    }

    /// Opens an installed scanner on the fastest setting that gives training's answer on this phone.
    /// Core ML picks a chip by itself, and a chip that runs a model slightly differently could name
    /// the wrong card without ever failing. The processor alone is slower and always an option.
    static func openChecked(folder: URL) throws -> (reader: SmallCardLooking, check: Outcome?) {
        let first = try SmallCardReader(folder: folder)
        let outcome = run(reader: first, folder: folder)
        guard let outcome, !outcome.matches else { return (first, outcome) }
        if let second = try? SmallCardReader(folder: folder, units: .cpuOnly),
           let retry = run(reader: second, folder: folder), retry.matches {
            return (second, Outcome(matches: true, detail: retry.detail + ", on the processor only"))
        }
        return (first, outcome)
    }

    static func run(reader: SmallCardLooking, folder: URL) -> Outcome? {
        let here = folder.appendingPathComponent(Self.folder, isDirectory: true)
        guard let data = try? Data(contentsOf: here.appendingPathComponent(file)),
              let check = try? JSONDecoder().decode(SmallScannerCheck.self, from: data),
              let image = UIImage(contentsOfFile: here.appendingPathComponent(check.picture).path)?.cgImage,
              let pixels = pixelBuffer(image) else { return nil }
        guard let look = try? reader.look(pixels) else { return Outcome(matches: false, detail: "The models didn't run") }
        return check.compare(look, ids: reader.ids)
    }

    func compare(_ look: SmallLook, ids: [String]) -> Outcome {
        guard let found = look.corners, let scores = look.scores, found.count == corners.count else {
            return Outcome(matches: false, detail: "No card found in the test picture")
        }
        let off = zip(found, corners).map { hypot(Double($0.x) - $1[0], Double($0.y) - $1[1]) }.max() ?? 0
        guard let top = SmallScanSession.best(scores, count: 1).first, let wanted = answers.first else {
            return Outcome(matches: false, detail: "No answer")
        }
        let drift = abs(scores[top] - wanted.score)
        let same = ids[top] == wanted.id && off <= Self.cornerSlack && drift <= Self.scoreSlack
        return Outcome(matches: same, detail: String(format: "%@, corners within %.1f px, score within %.3f",
                                                     ids[top] == wanted.id ? "right card" : "got \(ids[top])", off, drift))
    }

    /// The picture as a camera frame would arrive.
    static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &made)
        guard let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        // The picture's own color space, so its numbers go in unchanged.
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(made), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made), space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return made
    }
}
