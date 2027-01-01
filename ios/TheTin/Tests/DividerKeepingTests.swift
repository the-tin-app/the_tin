import XCTest
@testable import TheTin

/// The order you put the dividers in and the colors you know them by, through the model and onto disk.
@MainActor
final class DividerKeepingTests: XCTestCase {
    private var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/collection.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    /// The app, opened on what is on disk.
    private func open() async throws -> CollectionModel {
        let store = try CatalogStore(path: try FixtureCatalog.copyToTemp())
        let model = CollectionModel(repository: LocalCollectionRepository(paths: CollectionPaths(fileURL: file)), store: store)
        await model.start()
        return model
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    private func colors(_ model: CollectionModel) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, $0.tint ?? -1) })
    }

    func testANewOrderIsThereAfterARestart() async throws {
        let model = try await open()
        for name in ["Eevees", "Vintage", "Promos", "Trainers"] { await model.createGroup(name: name) }
        try await settle { model.dividers.count == 4 }
        let ids = model.dividers.map(\.id)
        let new = DividerOrder.moving(ids[0], to: 2, in: ids)
        await model.reorderGroups(ids: new)
        try await settle { model.dividers.map(\.id) == new }

        let again = try await open()
        try await settle { again.dividers.count == 4 }
        XCTAssertEqual(again.dividers.map(\.name), ["Vintage", "Promos", "Eevees", "Trainers"])
    }

    func testColorsDifferAndNothingMovesThem() async throws {
        let model = try await open()
        for i in 0..<10 { await model.createGroup(name: "Divider \(i)") }
        try await settle { model.dividers.count == 10 }
        let known = colors(model)
        XCTAssertEqual(Set(known.values).count, 10)

        // Put in another order, one deleted and brought back, one given a color another has.
        await model.reorderGroups(ids: model.dividers.map(\.id).reversed())
        try await settle { model.dividers.first?.name == "Divider 9" }
        XCTAssertEqual(colors(model), known)

        let gone = model.dividers[9]
        await model.deleteGroup(id: gone.id)
        try await settle { model.dividers.count == 9 }
        XCTAssertEqual(colors(model), known.filter { $0.key != gone.id })
        await model.undoLastDelete()
        try await settle { model.dividers.count == 10 }
        XCTAssertEqual(colors(model), known)

        var picked = model.dividers[4]
        let shared = model.dividers[0].tint
        picked.tint = shared
        await model.saveGroup(picked)
        try await settle { model.groups.first { $0.id == picked.id }?.tint == shared }
        var expected = known
        expected[picked.id] = shared
        XCTAssertEqual(colors(model), expected)

        let again = try await open()
        try await settle { again.dividers.count == 10 }
        XCTAssertEqual(colors(again), expected)
    }

    func testBindersAndCasesDifferToo() async throws {
        let model = try await open()
        for i in 0..<8 {
            _ = await model.createPlace(name: "Binder \(i)", kind: .binder, shape: nil)
            try await settle { model.places.count == i + 1 }
        }
        XCTAssertEqual(Set(model.places.compactMap(\.tint)).count, 8)
        let known = Dictionary(uniqueKeysWithValues: model.places.map { ($0.id, $0.tint) })
        await model.deletePlace(id: model.places[0].id)
        try await settle { model.places.count == 7 }
        XCTAssertTrue(model.places.allSatisfy { known[$0.id] == $0.tint })
    }
}
