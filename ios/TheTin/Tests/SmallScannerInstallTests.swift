import CoreML
import CoreVideo
import UIKit
import XCTest
@testable import TheTin

/// The whole path with stand-in models: download, prepare, open, look at a picture, name the card.
final class SmallScannerInstallTests: XCTestCase {
    private var paths: SmallScannerPaths!
    override func setUp() { super.setUp(); paths = SmallScannerTestSupport.paths() }
    override func tearDown() { try? FileManager.default.removeItem(at: paths.directory); super.tearDown() }

    private func install(_ toy: ToyScanner) async throws -> SmallCardLooking {
        let updater = SmallScannerUpdater(remote: try toy.remote(), paths: paths, probe: { _ = try SmallCardReader(folder: $0) })
        try await updater.install(try await updater.published())
        return try SmallScannerCheck.openChecked(folder: paths.installedURL).reader
    }

    private func picture() throws -> CVPixelBuffer {
        let file = paths.installedURL.appendingPathComponent("check/picture.png")
        return try XCTUnwrap(SmallScannerCheck.pixelBuffer(XCTUnwrap(UIImage(contentsOfFile: file.path)?.cgImage)))
    }

    /// The point of the fixture: this app and the training recipe give one picture the same scores.
    func testThePhoneGivesTheTrainingCodesAnswer() async throws {
        let toy = try ToyScanner.load()
        let reader = try await install(toy)
        let look = try reader.look(try picture())
        XCTAssertEqual(look.presence, toy.presence, accuracy: 0.01)
        let scores = try XCTUnwrap(look.scores)
        XCTAssertEqual(scores.count, toy.scores.count)
        for (row, wanted) in toy.scores.enumerated() {
            XCTAssertEqual(scores[row], wanted, accuracy: 0.02, "card \(row)")
        }
        let check = try XCTUnwrap(SmallScannerCheck.run(reader: reader, folder: paths.installedURL))
        XCTAssertTrue(check.matches, check.detail)
    }

    /// The corners alone, before anything is cut with them, on both settings the app uses. (Not on
    /// `.all`: the simulator's graphics path answers zeros.)
    func testTheCornersAreTheTrainingCodes() async throws {
        _ = try await install(try ToyScanner.load())
        let file = paths.installedURL.appendingPathComponent("check/check.json")
        let wanted = try JSONDecoder().decode(SmallScannerCheck.self, from: Data(contentsOf: file)).corners
        let card = try picture()
        CVPixelBufferLockBaseAddress(card, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(card, .readOnly) }
        for (name, units) in [("processor", MLComputeUnits.cpuOnly), ("as the app runs", .cpuAndNeuralEngine)] {
            let reader = try SmallCardReader(folder: paths.installedURL, units: units)
            let found = try reader.find(XCTUnwrap(CVPixelBufferGetBaseAddress(card)), width: CVPixelBufferGetWidth(card),
                                        height: CVPixelBufferGetHeight(card), bytesPerRow: CVPixelBufferGetBytesPerRow(card))
            let corners = found.corners ?? []
            let text = "\(name): found \(corners.map { "\(Int($0.x)),\(Int($0.y))" }), wanted \(wanted), presence \(found.presence)"
            XCTAssertEqual(corners.count, 4, text)
            for (a, b) in zip(corners, wanted) {
                XCTAssertEqual(Double(a.x), b[0], accuracy: 2, text)
                XCTAssertEqual(Double(a.y), b[1], accuracy: 2, text)
            }
        }
    }

    func testABareTableIsNoCard() async throws {
        let reader = try await install(try ToyScanner.load())
        let look = try reader.look(try SmallScannerTestSupport.blank())
        XCTAssertLessThan(look.presence, 0.5)
        XCTAssertNil(look.scores)
        XCTAssertNil(reader.lastCard())
    }

    func testThePipelineNamesTheCardAndKeepsItsPicture() async throws {
        let pipeline = SmallScanPipeline(reader: try await install(try ToyScanner.load()))
        let card = try picture()
        var answer: FrameOutcome?
        for _ in 0..<3 { answer = await pipeline.process(card) }
        XCTAssertEqual(answer?.event, .lock(cardId: "toy-7"))
        XCTAssertNotNil(answer?.scanSeconds)
        let plate = await pipeline.currentPlate()
        let image = try XCTUnwrap(plate.flatMap(UIImage.init(data:)))
        XCTAssertGreaterThan(image.size.height, image.size.width, "the card stands upright in the editor")
        let unread = await pipeline.unreadPlate()
        XCTAssertEqual(unread?.pixels.count, 660 * 920 * 4)

        await pipeline.reset()
        let blank = await pipeline.process(try SmallScannerTestSupport.blank())
        XCTAssertTrue(blank.noCard)
    }

    func testAReprintGoesToTheFourChoices() async throws {
        let pipeline = SmallScanPipeline(reader: try await install(try ToyScanner.load()),
                                         twins: { $0 == "toy-7" ? ["toy-3", "not-in-this-scanner"] : [] })
        let card = try picture()
        var answer: FrameOutcome?
        for _ in 0..<3 { answer = await pipeline.process(card) }
        guard case .ambiguous(let ids)? = answer?.event else { return XCTFail("\(String(describing: answer?.event))") }
        XCTAssertEqual(Array(ids.prefix(2)), ["toy-7", "toy-3"])
        XCTAssertEqual(ids.count, 4)
    }

    // MARK: Download

    /// Stands in for Core ML's own step where a test isn't about the models.
    private func plainUpdater(_ remote: SmallScannerStubRemote, probe: @escaping (URL) throws -> Void = { _ in }) -> SmallScannerUpdater {
        SmallScannerUpdater(remote: remote, paths: paths, compile: { package in
            let made = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.copyItem(at: package, to: made)
            return made
        }, probe: probe)
    }

    func testAStoppedDownloadCarriesOnAndOnlyAsksForItsOwnFolder() async throws {
        let remote = try ToyScanner.load().remote()
        let codes = "fingerprint/small/v1/codes.bin", weights = "fingerprint/small/v1/strip.mlpackage/Manifest.json"
        let held = remote.files[weights]
        remote.files[weights] = nil
        let updater = plainUpdater(remote)
        let manifest = try await updater.published()
        do { try await updater.install(manifest); XCTFail("installed without a file") } catch {}
        XCTAssertNil(updater.installed())
        remote.files[weights] = held
        let version = try await updater.install(manifest)
        XCTAssertEqual(version, 1)
        XCTAssertEqual(updater.installed()?.downloadBytes, manifest.totalBytes)
        XCTAssertEqual(remote.asked.filter { $0 == codes }.count, 1, "a file that arrived is not fetched twice")
        XCTAssertTrue(remote.asked.allSatisfy { $0.hasPrefix("fingerprint/small/") }, "today's pack is never asked for")
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.installedURL.path).sorted()
        XCTAssertEqual(names, ["check", "codes.bin", "embedder.mlmodelc", "finder.mlmodelc", "strip.mlmodelc"])
    }

    func testADamagedFileIsNotInstalled() async throws {
        let remote = try ToyScanner.load().remote()
        remote.files["fingerprint/small/v1/codes.bin"]?[100] ^= 0xFF
        let updater = plainUpdater(remote)
        let manifest = try await updater.published()
        do { try await updater.install(manifest); XCTFail("installed a damaged file") } catch {
            XCTAssertEqual(error as? SmallScannerError, .checksumMismatch("codes.bin"))
        }
        XCTAssertNil(updater.installed())
    }

    func testADownloadThatDoesNotRunLeavesTheOldOneInPlace() async throws {
        let toy = try ToyScanner.load()
        let first = plainUpdater(try toy.remote())
        try await first.install(try await first.published())
        struct Broken: Error {}
        let second = plainUpdater(try toy.remote(version: 2), probe: { _ in throw Broken() })
        let manifest = try await second.published()
        do { try await second.install(manifest); XCTFail("installed a scanner that doesn't run") } catch {
            guard case SmallScannerError.unusable? = error as? SmallScannerError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(second.installed()?.version, 1)
    }

    func testARecipeThisAppDoesNotKnowIsLeftAlone() async throws {
        let updater = plainUpdater(try ToyScanner.load().remote(format: 2))
        do { _ = try await updater.published(); XCTFail("accepted another recipe") } catch {
            XCTAssertEqual(error as? SmallScannerError, .needsNewerApp)
        }
    }
}
