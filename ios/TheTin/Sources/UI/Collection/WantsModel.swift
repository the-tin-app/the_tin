import Foundation
import Observation

@MainActor @Observable
final class WantsModel {
    private(set) var entries: [String: WantEntry] = [:]
    /// Derived id set — the API every existing consumer (heart, Discover, badges, CSV/print) reads.
    var wanted: Set<String> { Set(entries.keys) }
    private let repo: WantsRepository
    private let uid: String
    /// Routes write failures into the same alert sink as collection writes. Set by AppModel.
    var onWriteError: ((String) -> Void)?
    /// Fires when a heart ADDS a card — never on un-heart, never on `addMany`. Set by AppModel,
    /// which owns the toast. Here rather than at the seven `toggle` call sites so they cannot
    /// drift apart.
    var onWishlistAdd: (() -> Void)?
    /// Fires on EVERY heart flip — add and remove — with the new state. Never on `addMany`,
    /// `removeMany` or a share-link sync: those are bulk, and a buzz per card would be a rattle.
    /// This is what drives the wishlist haptic, so a heart tapped on a tile, double-tapped in the
    /// stream, picked from a long-press menu or cleared from the wishlist grid all feel the same
    /// and none can fire twice. Set by AppModel.
    var onToggled: ((_ nowWanted: Bool) -> Void)?

    /// How long a removal stays on offer. Injected so a test need not sit through the real six
    /// seconds; production takes the tin's own window, so the two undo toasts agree.
    private let undoWindow: Duration

    init(repo: WantsRepository, uid: String, undoWindow: Duration = CollectionModel.undoWindow) {
        self.repo = repo; self.uid = uid
        self.undoWindow = undoWindow
        Task { for await e in repo.stream(uid: uid) { self.entries = e } }
    }

    func isWanted(_ cardId: String) -> Bool { entries.keys.contains(cardId) }
    func entry(_ cardId: String) -> WantEntry? { entries[cardId] }

    /// Heart on/off. New wishes start at default priority/no-target/no-notes.
    func toggle(_ cardId: String) {
        let previous = entries
        if entries[cardId] == nil {
            entries[cardId] = WantEntry()
            onToggled?(true)
            onWishlistAdd?()
        } else {
            entries[cardId] = nil
            onToggled?(false)
        }
        persist(rollbackTo: previous)
    }

    /// Heart many cards in one write. "Add everything I'm missing from this set" is otherwise 60
    /// taps — and 60 `toggle` calls would be 60 whole-map saves queued through the FIFO write
    /// chain. Cards already wanted keep the priority/target/notes they carry; this only adds.
    func addMany(_ cardIds: [String]) {
        let previous = entries
        var added = false
        for id in cardIds where entries[id] == nil {
            entries[id] = WantEntry()
            added = true
        }
        guard added else { return }
        persist(rollbackTo: previous)
    }

    /// Un-heart many cards in one write — the counterpart of `addMany`, and the way back from a
  /// bulk add you didn't mean. Without it, undoing "add 120 cards" is 120 taps.
    func removeMany(_ cardIds: [String]) {
        let previous = entries
        var removed = false
        for id in cardIds where entries[id] != nil {
            entries[id] = nil
            removed = true
        }
        guard removed else { return }
        persist(rollbackTo: previous)
    }

    /// Edit an existing entry's priority/target/notes. No-op if the card isn't wanted.
    func update(_ cardId: String, _ mutate: (inout WantEntry) -> Void) {
        guard var e = entries[cardId] else { return }
        let previous = entries
        mutate(&e); entries[cardId] = e
        persist(rollbackTo: previous)
    }

    // MARK: Undo

    /// A removed wishlist card, kept just long enough to offer it back. Removing a card throws
    /// away more than the heart: its priority, target price, notes and hunt are all on the entry,
    /// and hearting it again starts from a blank one. A mis-swipe used to cost all of that.
    struct UndoableRemoval: Equatable, Identifiable {
        let id = UUID()
        /// "Removed Charizard V from your wishlist" — what the toast says happened.
        let message: String
        let cardId: String
        /// The whole entry as it was, so a restore is exact rather than a fresh heart.
        let entry: WantEntry
        /// When this offer lapses — carried on the offer so the toast's countdown bar reads the
        /// truth even if SwiftUI rebuilds the toast mid-window (see `CollectionModel.UndoableDelete`).
        var expiresAt: Date = .distantFuture
    }
    private(set) var undoable: UndoableRemoval?

    /// Owned by the model, not a `.task` on the toast: SwiftUI cancels a view's task whenever it
    /// re-identifies the view, and a swallowed cancellation here would clear a NEWER offer.
    private var undoExpiry: Task<Void, Never>?

    func clearUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoable = nil
    }

    /// Un-heart a card AND offer it back. Used where removing is a deliberate act on the wishlist
    /// screen (swipe, long-press, VoiceOver). A heart tapped elsewhere stays a plain `toggle`: it
    /// is one tap to undo and nothing was on screen to lose.
    ///
    /// Goes through `toggle`, so the removal haptic and the write are the same single door every
    /// other heart uses. A newer removal replaces an older offer, as the tin's deletes do.
    func removeOfferingUndo(_ cardId: String, named name: String) {
        guard let entry = entries[cardId] else { return }
        toggle(cardId)
        undoExpiry?.cancel()
        undoable = UndoableRemoval(message: "Removed \(name) from your wishlist",
                                   cardId: cardId, entry: entry,
                                   expiresAt: Date().addingTimeInterval(undoWindow.seconds))
        undoExpiry = Task { [weak self, undoWindow] in
            try? await Task.sleep(for: undoWindow)
            // A cancelled sleep means a newer offer superseded this one (or it was taken).
            guard !Task.isCancelled else { return }
            self?.undoable = nil
            self?.undoExpiry = nil
        }
    }

    /// Put the card back with exactly the entry it had. Not `toggle`: that would mint a default
    /// entry and raise the "On your wishlist" toast for something you are only taking back.
    ///
    /// If the card was hearted again in the meantime that newer entry stands — overwriting it
    /// could discard an edit made since.
    func undoRemoval() {
        guard let undone = undoable else { return }
        clearUndo()
        guard entries[undone.cardId] == nil else { return }
        let previous = entries
        entries[undone.cardId] = undone.entry
        onToggled?(true)
        persist(rollbackTo: previous)
    }

    /// Serializes writes. Each `persist` saves the WHOLE map, so two in flight at once is a
    /// last-writer-wins race — and unstructured `Task`s carry no ordering guarantee, so the
    /// older snapshot can land last and silently discard the newer edit. Hearting a card and
    /// immediately setting its target could lose the target.
    private var writeChain: Task<Void, Never>?

    /// Optimistic save of the whole map; snap back to the last-saved state on write failure so
    /// the UI never shows a change that wasn't persisted.
    private func persist(rollbackTo previous: [String: WantEntry]) {
        let snapshot = entries
        let prior = writeChain
        writeChain = Task { [weak self] in
            await prior?.value            // FIFO — never let an older snapshot overwrite a newer one
            guard let self else { return }
            do { try await self.repo.save(uid: self.uid, entries: snapshot) }
            catch {
                self.entries = previous
                self.onWriteError?("Couldn't update the wishlist — nothing was changed. Check free storage and try again.")
            }
        }
    }
}

private extension Duration {
    var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
