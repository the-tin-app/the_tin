import Foundation

/// The real `SyncLocal`: the tin's repositories, flattened to `kind/id → value JSON` and back.
///
/// Reads use the same one-shot stream read `BackupService.currentSnapshot` relies on (each stream
/// yields its current value on subscribe). Writes go through the same restore-grade entry points —
/// `replaceAll`, `wants.save`, `setGoals.replaceAll` — so ids are preserved and each store is
/// rewritten in one transaction, and only the stores whose records actually changed are touched.
///
/// A value that fails to decode (a newer build's record, read by an older one) keeps this device's
/// copy rather than dropping the record: losing a card because of a schema gap is the failure the
/// `WantPriority` decoder already documents and refuses.
@MainActor
final class RepositorySyncLocal: SyncLocal {
    private let collection: CollectionRepository
    private let wants: WantsRepository
    private let setGoals: SetGoalsModel?
    private let uid: String

    init(collection: CollectionRepository, wants: WantsRepository, setGoals: SetGoalsModel?, uid: String) {
        self.collection = collection; self.wants = wants; self.setGoals = setGoals; self.uid = uid
    }

    private struct Snapshot {
        var groups: [CardGroup] = []
        var entries: [CollectionEntry] = []
        var sealed: [SealedEntry] = []
        var wants: [String: WantEntry] = [:]
        var goals: Set<String> = []
        var places: [Place] = []
    }

    private func snapshot() async -> Snapshot {
        var s = Snapshot()
        for await v in collection.groupsStream() { s.groups = v; break }
        for await v in collection.entriesStream() { s.entries = v; break }
        for await v in collection.sealedStream() { s.sealed = v; break }
        for await v in wants.stream(uid: uid) { s.wants = v; break }
        for await v in collection.placesStream() { s.places = v; break }
        s.goals = setGoals?.setIds ?? []
        return s
    }

    /// The marker value for a collected set: a goal has no fields, only presence.
    static let goalValue = "{}"

    func read() async -> [String: String] {
        let s = await snapshot()
        var out: [String: String] = [:]
        func add<T: Encodable>(_ kind: SyncKind, _ id: String, _ value: T) {
            if let v = SyncCodec.string(value) { out["\(kind.rawValue)/\(id)"] = v }
        }
        for g in s.groups { add(.group, g.id, g) }
        for e in s.entries { add(.entry, e.id, e) }
        for e in s.sealed { add(.sealed, e.id, e) }
        for (id, w) in s.wants { add(.want, id, w) }
        for p in s.places { add(.place, p.id, p) }
        if setGoals != nil { for id in s.goals { out["\(SyncKind.goal.rawValue)/\(id)"] = Self.goalValue } }
        return out
    }

    func outgoing(_ kind: SyncKind, local: String, held: String) -> String {
        switch kind {
        case .group: SyncCodec.carryingUnknownFields(CardGroup.self, local: local, held: held)
        case .entry: SyncCodec.carryingUnknownFields(CollectionEntry.self, local: local, held: held)
        case .sealed: SyncCodec.carryingUnknownFields(SealedEntry.self, local: local, held: held)
        case .want: SyncCodec.carryingUnknownFields(WantEntry.self, local: local, held: held)
        case .place: SyncCodec.carryingUnknownFields(Place.self, local: local, held: held)
        case .goal: local
        }
    }

    func write(_ live: [SyncKind: [String: String]]) async throws {
        let s = await snapshot()

        func merged<T: Codable>(_ kind: SyncKind, _ current: [String: T], _ type: T.Type) -> [String: T] {
            var out: [String: T] = [:]
            for (id, v) in live[kind] ?? [:] {
                if let decoded = SyncCodec.value(type, v) { out[id] = decoded }
                else if let mine = current[id] { out[id] = mine }
            }
            return out
        }
        func changed<T: Encodable>(_ a: [String: T], _ b: [String: T]) -> Bool {
            a.mapValues { SyncCodec.string($0) } != b.mapValues { SyncCodec.string($0) }
        }

        let groupsNow = Dictionary(uniqueKeysWithValues: s.groups.map { ($0.id, $0) })
        let entriesNow = Dictionary(uniqueKeysWithValues: s.entries.map { ($0.id, $0) })
        let sealedNow = Dictionary(uniqueKeysWithValues: s.sealed.map { ($0.id, $0) })
        let groups = merged(.group, groupsNow, CardGroup.self)
        let entries = merged(.entry, entriesNow, CollectionEntry.self)
        let sealed = merged(.sealed, sealedNow, SealedEntry.self)
        if changed(groups, groupsNow) || changed(entries, entriesNow) || changed(sealed, sealedNow) {
            // Keep this device's order for what it already had, and append arrivals by when they
            // were added, so a sync never reshuffles the tin. Groups order by their own sortOrder.
            func ordered<T>(_ map: [String: T], _ current: [String], _ added: (T) -> Date) -> [T] {
                let kept = current.compactMap { map[$0] }
                let known = Set(current)
                let new = map.filter { !known.contains($0.key) }
                    .sorted { (added($0.value), $0.key) < (added($1.value), $1.key) }.map(\.value)
                return kept + new
            }
            try await collection.replaceAll(
                groups: groups.values.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) },
                entries: ordered(entries, s.entries.map(\.id), \.addedAt),
                sealed: ordered(sealed, s.sealed.map(\.id), \.addedAt))
        }

        // Places after cards: a card that arrives pointing at a new binder is fine for the moment
        // between the two writes (the app shows an unknown place as none), and a deleted binder's
        // cards arrive with their place already cleared by the device that deleted it.
        let placesNow = Dictionary(uniqueKeysWithValues: s.places.map { ($0.id, $0) })
        let places = merged(.place, placesNow, Place.self)
        if changed(places, placesNow) {
            try await collection.replacePlaces(places.values.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) })
        }

        let wantMap = merged(.want, s.wants, WantEntry.self)
        if changed(wantMap, s.wants) { try await wants.save(uid: uid, entries: wantMap) }

        if let setGoals {
            let goals = Set((live[.goal] ?? [:]).keys)
            if goals != s.goals { setGoals.replaceAll(goals) }
        }
    }
}
