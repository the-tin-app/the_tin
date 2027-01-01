import Foundation
@testable import TheTin

/// Waits until `model` has heard about everything `repo` holds.
///
/// A `CollectionModel` reads its repository over `AsyncStream`s, whose readers come back by way of
/// another thread. Counting turns (`for _ in 0..<10 { await Task.yield() }`) loses that race now and
/// then on a busy Mac, and a good change fails its tests. This looks at the model instead.
/// It never fails by itself: after five seconds the checks that follow say what is missing.
@MainActor
func caughtUp(_ model: CollectionModel, with repo: InMemoryCollectionRepository) async {
    // First a few turns: a change and its undo leave the repository looking untouched, so the model
    // could pass for caught up before it has heard of either.
    for _ in 0..<20 { await Task.yield() }
    for _ in 0..<500 {
        // `groups` and `places` show a color where none was picked (`TinColors`).
        let places = TinColors.filled(repo.places).sorted { $0.sortOrder < $1.sortOrder }
        if model.hasLoadedEntries, model.allEntries == repo.entries, model.allSealed == repo.sealed,
           model.groups == TinColors.filled(repo.groups), model.places == places { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}
