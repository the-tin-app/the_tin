import Foundation

/// What a tin looks like with the last change taken back. Pure, so a test can ask it directly;
/// `CollectionModel.undoLastDelete` does the writing.
///
/// Undo stands for six seconds or more, and the tin doesn't hold still meanwhile: another copy gets
/// added, sync brings in an edit. So a row is not simply put back as it was. Where the change's own
/// result (`written`) is known, only what the change did is reversed, and anything done to that row
/// since stays.
enum UndoRestore {
    /// - Parameters:
    ///   - before: every row the change touched or removed, as it was.
    ///   - written: the rows the change left behind, as it wrote them. A row in `before` and not in
    ///     here was removed by the change, and comes back.
    ///   - minted: rows the change created.
    static func entries(_ all: [CollectionEntry], before: [CollectionEntry], written: [CollectionEntry] = [],
                        minted: Set<String> = []) -> [CollectionEntry] {
        let wrote = Dictionary(written.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = all.filter { !minted.contains($0.id) }
        for row in before {
            if let i = out.firstIndex(where: { $0.id == row.id }) {
                // Overwrite rather than append when the row still exists: deleting a divider "keeping
                // its cards" leaves them behind with groupId "", and this is what files them back.
                out[i] = wrote[row.id].map { reverse($0, to: row, in: out[i]) } ?? row
            } else if wrote[row.id] == nil {
                out.append(row)
            }
            // Written by the change and gone now: something else has removed it since. It stays gone.
        }
        return out
    }

    /// `now` with the step from `row` to `wrote` taken back. Only the fields a bulk edit, a move or a
    /// sale can write; the rest of `now` is not theirs to touch.
    private static func reverse(_ wrote: CollectionEntry, to row: CollectionEntry, in now: CollectionEntry) -> CollectionEntry {
        guard now != wrote else { return row }
        var out = now
        func put<V: Equatable>(_ field: WritableKeyPath<CollectionEntry, V>) {
            if now[keyPath: field] == wrote[keyPath: field] { out[keyPath: field] = row[keyPath: field] }
        }
        put(\.groupId)
        put(\.condition)
        put(\.variant)
        put(\.forTrade)
        put(\.tags)
        put(\.acquiredAt)
        put(\.acquiredFrom)
        put(\.acquiredVia)
        put(\.soldAt)
        // One currency covers every amount on a record, so they go back together or not at all.
        if [now.pricePaid, now.gradingFeeUsd, now.soldFor] == [wrote.pricePaid, wrote.gradingFeeUsd, wrote.soldFor],
           now.currency == wrote.currency {
            out.pricePaid = row.pricePaid
            out.gradingFeeUsd = row.gradingFeeUsd
            out.soldFor = row.soldFor
            out.currency = row.currency
        }
        // A copy added since is still one more.
        out.qty = max(1, now.qty + row.qty - wrote.qty)
        return out
    }

    /// The same for sealed products. A box that has been opened or sold since is history and is left
    /// exactly as it is.
    /// - Parameter order: the ids as they stood before the change, so a removed box goes back to its
    ///   own place in the list.
    static func sealed(_ all: [SealedEntry], before: [SealedEntry], written: [SealedEntry] = [],
                       order: [String] = []) -> [SealedEntry] {
        var out = all
        for box in before {
            let wrote = written.first { $0.id == box.id }
            if let i = out.firstIndex(where: { $0.id == box.id }) {
                guard let wrote, !out[i].isSold else { continue }
                out[i] = reverse(wrote, to: box, in: out[i])
            } else if wrote == nil {
                let after = Set(order.drop { $0 != box.id }.dropFirst())
                out.insert(box, at: out.firstIndex { after.contains($0.id) } ?? out.endIndex)
            }
        }
        return out
    }

    private static func reverse(_ wrote: SealedEntry, to box: SealedEntry, in now: SealedEntry) -> SealedEntry {
        guard now != wrote else { return box }
        var out = now
        func put<V: Equatable>(_ field: WritableKeyPath<SealedEntry, V>) {
            if now[keyPath: field] == wrote[keyPath: field] { out[keyPath: field] = box[keyPath: field] }
        }
        put(\.acquiredAt)
        put(\.acquiredFrom)
        put(\.acquiredVia)
        if now.pricePaid == wrote.pricePaid, now.currency == wrote.currency {
            out.pricePaid = box.pricePaid
            out.currency = box.currency
        }
        out.qty = max(1, now.qty + box.qty - wrote.qty)
        return out
    }
}
