import CoreVideo
import XCTest
@testable import TheTin

private final class FakeReader: SmallCardLooking {
    let ids = ["a", "b"]
    func look(_ picture: CVPixelBuffer) throws -> SmallLook { SmallLook(presence: 0, corners: nil, scores: nil) }
    func lastCard() -> Data? { nil }
}

/// Who gets the small scanner: nobody, until a tester asks for it.
@MainActor
final class SmallScannerModelTests: XCTestCase {
    private var paths: SmallScannerPaths!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        paths = SmallScannerTestSupport.paths()
        suite = "small-scanner-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: paths.directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private func make(_ remote: SmallScannerStubRemote, tester: Bool = true, expensive: Bool = false) -> SmallScannerModel {
        let updater = SmallScannerUpdater(remote: remote, paths: paths, compile: { package in
            let made = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.copyItem(at: package, to: made)
            return made
        }, probe: { _ in })
        return SmallScannerModel(updater: updater, open: { (FakeReader(), nil) },
                                 testerNow: { tester }, isExpensive: { expensive }, defaults: defaults)
    }

    func testTodaysScannerIsTheDefaultAndNothingIsAskedFor() async throws {
        let remote = try ToyScanner.load().remote()
        let small = make(remote)
        await small.refresh()
        await small.settled()
        XCTAssertEqual(small.choice, .standard)
        XCTAssertFalse(small.isInUse)
        XCTAssertEqual(small.phase, .off)
        XCTAssertEqual(remote.asked, [])
    }

    /// A tester who picked it and later gets the App Store build is back on today's scanner.
    func testTheChoiceCountsForTestersOnly() async throws {
        defaults.set("small", forKey: SmallScannerModel.choiceKey)
        let remote = try ToyScanner.load().remote()
        let small = make(remote, tester: false)
        await small.refresh()
        await small.settled()
        XCTAssertFalse(small.isInUse)
        XCTAssertEqual(remote.asked, [])
    }

    func testPickingItDownloadsItAndItStaysPicked() async throws {
        let remote = try ToyScanner.load().remote()
        let small = make(remote)
        await small.refresh()
        small.choose(.small)
        await small.settled()
        XCTAssertEqual(small.phase, .ready)
        XCTAssertNotNil(small.reader)
        XCTAssertEqual(small.installedVersion, 1)

        let again = make(remote)
        let before = remote.asked.count
        await again.refresh()
        await again.settled()
        XCTAssertEqual(again.phase, .ready)
        XCTAssertEqual(remote.asked.count, before + 1, "only the manifest, to see if there is a newer one")
    }

    func testItWorksWithNoConnectionOnceItIsHere() async throws {
        let small = make(try ToyScanner.load().remote())
        await small.refresh()
        small.choose(.small)
        await small.settled()
        let offline = make(SmallScannerStubRemote())
        await offline.refresh()
        await offline.settled()
        XCTAssertEqual(offline.phase, .ready)
    }

    func testAMissingDownloadSaysSoAndCanBeTriedAgain() async throws {
        let remote = SmallScannerStubRemote()
        let small = make(remote)
        await small.refresh()
        small.choose(.small)
        await small.settled()
        XCTAssertEqual(small.phase, .failed("The small scanner isn't on the server yet."))
        remote.files = try ToyScanner.load().remote().files
        small.retry()
        await small.settled()
        XCTAssertEqual(small.phase, .ready)
    }

    func testANewerOneWaitsForWiFi() async throws {
        let toy = try ToyScanner.load()
        let first = make(try toy.remote())
        await first.refresh()
        first.choose(.small)
        await first.settled()

        let cellular = make(try toy.remote(version: 2), expensive: true)
        await cellular.refresh()
        await cellular.settled()
        XCTAssertEqual(cellular.installedVersion, 1)
        XCTAssertEqual(cellular.phase, .ready)

        let wifi = make(try toy.remote(version: 2))
        await wifi.refresh()
        await wifi.settled()
        XCTAssertEqual(wifi.installedVersion, 2)
    }

    func testDeletingGoesBackToTodaysScanner() async throws {
        let small = make(try ToyScanner.load().remote())
        await small.refresh()
        small.choose(.small)
        await small.settled()
        small.delete()
        XCTAssertFalse(small.isInUse)
        XCTAssertNil(small.reader)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.directory.path))
    }

    func testTheTimeShownIsTheMiddleOne() async throws {
        let small = make(SmallScannerStubRemote())
        XCTAssertEqual(small.timeSummary(.small), "No cards yet")
        for seconds in [0.4, 9.0, 0.5] {
            small.record(ScanReading(scanner: .small, scanSeconds: seconds, lookSeconds: 0.03, asked: false))
        }
        XCTAssertEqual(small.timeSummary(.small), "0.5 s over 3 cards")
        XCTAssertEqual(small.timeSummary(.standard), "No cards yet")
        XCTAssertEqual(ScanReading(scanner: .small, scanSeconds: 0.42, lookSeconds: 0.038, asked: true).summary,
                       "Small · 0.4 s · 38 ms a look · asked")
    }
}
