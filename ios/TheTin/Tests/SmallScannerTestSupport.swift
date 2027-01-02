import CoreVideo
import XCTest
@testable import TheTin

/// A stand-in small scanner: tiny made-up models with the real ones' inputs, outputs and weight
/// format, and the answers the training-side recipe gives for a made-up picture. Made by
/// `fingerprint/scripts/make_small_scanner_fixture.py`. The real models are a download and never in
/// this repository.
struct ToyScanner: Decodable {
    let files: [String: String]
    let presence: Float
    let scores: [Float]

    private final class Token {}
    static func load() throws -> ToyScanner {
        let url = try XCTUnwrap(Bundle(for: Token.self).url(forResource: "toy", withExtension: "json"))
        return try JSONDecoder().decode(ToyScanner.self, from: Data(contentsOf: url))
    }

    func manifest(version: Int = 1, format: Int = SmallScannerManifest.supportedFormat) throws -> SmallScannerManifest {
        SmallScannerManifest(version: version, format: format, generatedAt: "2027-01-02T00:00:00Z",
                             files: try files.sorted { $0.key < $1.key }.map { name, text in
            let data = try XCTUnwrap(Data(base64Encoded: text))
            return .init(name: name, path: "fingerprint/small/v\(version)/\(name)",
                         sha256: SmallScannerUpdater.sha256(data), bytes: data.count)
        })
    }

    func remote(version: Int = 1, format: Int = SmallScannerManifest.supportedFormat) throws -> SmallScannerStubRemote {
        let remote = SmallScannerStubRemote()
        let manifest = try manifest(version: version, format: format)
        for file in manifest.files { remote.files[file.path] = Data(base64Encoded: files[file.name] ?? "") }
        remote.files[SmallScannerManifest.path] = try JSONEncoder().encode(manifest)
        return remote
    }
}

/// Serves what it is given and remembers what was asked for.
final class SmallScannerStubRemote: FingerprintRemote, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: Data] = [:]
    private var log: [String] = []
    var files: [String: Data] {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    var asked: [String] { lock.withLock { log } }

    func fetchManifest() async throws -> FingerprintManifest {
        lock.withLock { log.append("today's manifest") }
        throw CatalogError.httpStatus(404)
    }

    func fetchData(path: String) async throws -> Data {
        let data: Data? = lock.withLock { log.append(path); return held[path] }
        guard let data else { throw CatalogError.httpStatus(404) }
        return data
    }
}

enum SmallScannerTestSupport {
    static func paths() -> SmallScannerPaths {
        SmallScannerPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("small-scanner-\(UUID().uuidString)", isDirectory: true))
    }

    /// One flat color, as a camera picture of a bare table.
    static func blank(_ width: Int = 600, _ height: Int = 800, value: UInt8 = 128) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(value), CVPixelBufferGetBytesPerRow(buffer) * height)
        return buffer
    }
}
