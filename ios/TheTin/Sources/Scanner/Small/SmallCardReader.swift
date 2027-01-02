import CoreML
import CoreVideo
import Foundation

/// What the small scanner made of one picture.
struct SmallLook {
    /// How sure the finder is that there is a card at all, 0...1.
    var presence: Float
    /// The card's corners in picture pixels, origin top left. Nil when there is no card, or the
    /// corners can't be one.
    var corners: [CGPoint]?
    /// Every card's score, in the order of `ids`. Nil when the card couldn't be straightened.
    var scores: [Float]?
}

/// One look at a picture. A protocol so the pipeline is testable without models, which are a
/// download and never part of this repository.
protocol SmallCardLooking: AnyObject {
    var ids: [String] { get }
    func look(_ picture: CVPixelBuffer) throws -> SmallLook
    /// The straightened card from the last look that had scores: 660 × 920, BGRA, tightly packed.
    func lastCard() -> Data?
}

/// Runs the three models over a picture. One look at a time: it reuses its picture buffers from one
/// look to the next, and a viewfinder being replaced can still be finishing its last look.
final class SmallCardReader: SmallCardLooking {
    enum LoadError: Error, Equatable { case missing(String), shape(String) }

    private typealias F = SmallScannerFormat
    let codes: SmallCardCodes
    var ids: [String] { codes.ids }

    private let finder: MLModel, embedder: MLModel, strip: MLModel
    private let finderPicture: CVPixelBuffer, wholePicture: CVPixelBuffer
    private let stripPictures: [CVPixelBuffer]
    private var card = [UInt8](repeating: 0, count: F.cardWidth * F.cardHeight * 4)
    private var gray: [UInt8]
    private let grayHeight = Int((Double(F.cardHeight * F.stripWidth) / Double(F.cardWidth)).rounded(.toNearestOrEven))
    private var hasCard = false
    private let lock = NSLock()

    /// Opens an installed folder: `finder`, `embedder` and `strip` models and `codes.bin`.
    ///
    /// Not the graphics chip: the camera picture and the screen need it, and in Apple's simulator it
    /// gives back empty answers for these models (seen in the tests, 2027-01-02).
    init(folder: URL, units: MLComputeUnits = .cpuAndNeuralEngine) throws {
        func model(_ name: String) throws -> MLModel {
            let url = folder.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LoadError.missing(name) }
            let config = MLModelConfiguration()
            config.computeUnits = units
            return try MLModel(contentsOf: url, configuration: config)
        }
        codes = try SmallCardCodes(data: Data(contentsOf: folder.appendingPathComponent("codes.bin")))
        finder = try model("finder")
        embedder = try model("embedder")
        strip = try model("strip")
        gray = [UInt8](repeating: 0, count: F.stripWidth * grayHeight)
        finderPicture = try Self.buffer(F.finderSize, F.finderSize, kCVPixelFormatType_32BGRA)
        wholePicture = try Self.buffer(F.wholeWidth, F.wholeHeight, kCVPixelFormatType_32BGRA)
        stripPictures = try (0..<(2 * F.stripShifts.count)).map { _ in
            try Self.buffer(F.stripWidth, F.stripHeight, kCVPixelFormatType_OneComponent8)
        }
    }

    func lastCard() -> Data? {
        lock.lock(); defer { lock.unlock() }
        return hasCard ? Data(card) : nil
    }

    func look(_ picture: CVPixelBuffer) throws -> SmallLook {
        lock.lock(); defer { lock.unlock() }
        hasCard = false
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(picture),
              CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_32BGRA else {
            return SmallLook(presence: 0, corners: nil, scores: nil)
        }
        let w = CVPixelBufferGetWidth(picture), h = CVPixelBufferGetHeight(picture)
        let stride = CVPixelBufferGetBytesPerRow(picture)

        let found = try find(pixels, width: w, height: h, bytesPerRow: stride)
        guard found.presence >= F.presenceFloor, let corners = found.corners,
              F.isCardShaped(corners, pictureWidth: w, pictureHeight: h) else {
            return SmallLook(presence: found.presence, corners: nil, scores: nil)
        }
        let xy = corners.flatMap { [Float($0.x), Float($0.y)] }
        OpenCVBridge.straighten(pixels, width: Int32(w), height: Int32(h), bytesPerRow: Int32(stride), corners: xy,
                                into: &card, outWidth: Int32(F.cardWidth), outHeight: Int32(F.cardHeight))
        hasCard = true
        return SmallLook(presence: found.presence, corners: corners, scores: try score())
    }

    /// Where the card is.
    func find(_ pixels: UnsafeMutableRawPointer, width w: Int, height h: Int,
              bytesPerRow stride: Int) throws -> (presence: Float, corners: [CGPoint]?) {
        let box = F.Letterbox(pictureWidth: w, pictureHeight: h)
        Self.write(finderPicture) { out, outStride in
            OpenCVBridge.letterbox(pixels, width: Int32(w), height: Int32(h), bytesPerRow: Int32(stride),
                                   into: out, size: Int32(F.finderSize), outBytesPerRow: Int32(outStride),
                                   left: Int32(box.left), top: Int32(box.top),
                                   fitWidth: Int32(box.width), fitHeight: Int32(box.height))
        }
        let out = try finder.prediction(from: Self.input("image", finderPicture))
        let presence = F.sigmoid(try Self.floats(out, "presence").first ?? -.infinity)
        guard presence >= F.presenceFloor else { return (presence, nil) }
        return (presence, F.corners(heat: try Self.floats(out, "heat"), offset: try Self.floats(out, "offset"), box: box))
    }

    /// Which card `card` is like.
    private func score() throws -> [Float] {
        Self.write(wholePicture) { out, outStride in
            OpenCVBridge.shrink(card, width: Int32(F.cardWidth), height: Int32(F.cardHeight), into: out,
                                outWidth: Int32(F.wholeWidth), outHeight: Int32(F.wholeHeight),
                                outBytesPerRow: Int32(outStride))
        }
        OpenCVBridge.shrinkGray(card, width: Int32(F.cardWidth), height: Int32(F.cardHeight), into: &gray,
                                outWidth: Int32(F.stripWidth), outHeight: Int32(grayHeight))
        for (buffer, pixels) in zip(stripPictures, F.strips(gray: gray, height: grayHeight)) {
            Self.write(buffer) { out, outStride in
                pixels.withUnsafeBytes { from in
                    for row in 0..<F.stripHeight {
                        memcpy(out + row * outStride, from.baseAddress! + row * F.stripWidth, F.stripWidth)
                    }
                }
            }
        }
        let whole = try Self.floats(embedder.prediction(from: Self.input("image", wholePicture)), "embedding")
        let batch = MLArrayBatchProvider(array: try stripPictures.map { try Self.input("strip", $0) })
        let answers = try strip.predictions(fromBatch: batch)
        let strips = try (0..<answers.count).map { try Self.floats(answers.features(at: $0), "embedding") }
        guard whole.count == F.codeLength, strips.allSatisfy({ $0.count == F.codeLength }) else {
            throw LoadError.shape("embedding")
        }
        let n = F.stripShifts.count
        return codes.scores(whole: whole, names: Array(strips[0..<n]), numbers: Array(strips[n...]))
    }

    // MARK: Core ML and pixel buffers

    private static func input(_ name: String, _ picture: CVPixelBuffer) throws -> MLFeatureProvider {
        try MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(pixelBuffer: picture)])
    }

    private static func floats(_ out: MLFeatureProvider, _ name: String) throws -> [Float] {
        guard let array = out.featureValue(for: name)?.multiArrayValue else { throw LoadError.missing(name) }
        return rowMajor(array)
    }

    /// A model's answer as plain numbers, last dimension fastest. Core ML may leave gaps between rows,
    /// so the steps it gives are followed.
    static func rowMajor(_ array: MLMultiArray) -> [Float] {
        let shape = array.shape.map(\.intValue), steps = array.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        guard count > 0, let width = shape.last, let step = steps.last else { return [] }
        var out = [Float]()
        out.reserveCapacity(count)
        func read<T: BinaryFloatingPoint>(_ type: T.Type, _ raw: UnsafeRawBufferPointer) {
            guard let base = raw.baseAddress else { return }
            var at = [Int](repeating: 0, count: shape.count)
            for _ in 0..<(count / width) {
                let start = zip(at, steps).reduce(0) { $0 + $1.0 * $1.1 }
                for x in 0..<width {
                    out.append(Float(base.load(fromByteOffset: (start + x * step) * MemoryLayout<T>.stride, as: T.self)))
                }
                var d = shape.count - 2
                while d >= 0 {
                    at[d] += 1
                    if at[d] < shape[d] { break }
                    at[d] = 0; d -= 1
                }
            }
        }
        array.withUnsafeBytes { raw in
            switch array.dataType {
            case .float16: read(Float16.self, raw)
            case .double: read(Double.self, raw)
            default: read(Float.self, raw)
            }
        }
        return out
    }

    private static func buffer(_ w: Int, _ h: Int, _ format: OSType) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, format, attributes, &made)
        guard let made else { throw LoadError.shape("picture buffer") }
        return made
    }

    private static func write(_ buffer: CVPixelBuffer, _ body: (UnsafeMutableRawPointer, Int) -> Void) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        body(base, CVPixelBufferGetBytesPerRow(buffer))
    }
}
