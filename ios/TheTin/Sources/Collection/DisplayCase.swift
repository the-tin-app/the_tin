import Foundation

// A display case as one page of rows × columns (1.0.9). It is a `Place` of kind `display` using the
// two fields a binder already has, `shape` and `plan`, so the page, the pocket sheet and "which card
// fits here" are the binder's own. What differs is here. Design: COPIES.md, "Display cases".

enum DisplayCase {
    /// Rows and columns. One row is a shelf; past ten the cards are too small to make out.
    static let range = 1...10

    /// `BinderShape(rows:cols:)` holds to a binder's 2…5, which is what the lens can photograph.
    static func grid(rows: Int, cols: Int) -> BinderShape {
        var shape = BinderShape.default
        shape.rows = min(max(rows, range.lowerBound), range.upperBound)
        shape.cols = min(max(cols, range.lowerBound), range.upperBound)
        return shape
    }

    private static func filed(_ place: Place, _ entries: [CollectionEntry]) -> [CollectionEntry] {
        entries.filter { !$0.isSold && $0.place?.placeId == place.id && $0.place?.page == 0 && $0.place?.pocket != nil }
    }

    /// The smallest grid that still has every planned card and every copy where it is.
    static func smallest(_ place: Place, entries: [CollectionEntry]) -> BinderShape {
        let cols = (place.shape ?? .default).cols
        let planned = (place.plan?.slots ?? []).enumerated().filter { $0.element != nil }.map(\.offset)
        let used = planned + filed(place, entries).compactMap { $0.place?.pocket }.filter { $0 < place.perPage }
        return grid(rows: (used.map { $0 / cols }.max() ?? 0) + 1, cols: (used.map { $0 % cols }.max() ?? 0) + 1)
    }

    /// The case with another grid, and the copies whose spot number changes with it. A binder
    /// re-flows its cards onto new pages; a case doesn't, because adding a shelf or a column to the
    /// real one leaves every card where it stands.
    static func resized(_ place: Place, to shape: BinderShape,
                        entries: [CollectionEntry]) -> (place: Place, moved: [CollectionEntry]) {
        var out = place
        out.shape = shape
        let old = place.shape ?? .default
        guard old != shape else { return (out, []) }

        func spot(_ i: Int) -> Int? {
            let row = i / old.cols, col = i % old.cols
            return row < shape.rows && col < shape.cols ? row * shape.cols + col : nil
        }
        var plan = PocketPlan()
        for (i, card) in (place.plan?.slots ?? []).enumerated() where card != nil {
            if let to = spot(i) { plan.place(card, at: to) }
        }
        out.plan = plan.isEmpty ? nil : plan

        // Sold copies too: bringing one back must not put it in another card's spot.
        let moved = entries.compactMap { e -> CollectionEntry? in
            guard e.place?.placeId == place.id, e.place?.page == 0, let was = e.place?.pocket else { return nil }
            var e = e
            e.place = spot(was).map { PlaceRef(placeId: place.id, page: 0, pocket: $0) } ?? PlaceRef(placeId: place.id)
            return e.place?.pocket == was ? nil : e
        }
        return (out, moved)
    }

    /// The next spot with nothing planned and nothing in it, going round once. nil = the case is full.
    static func nextFree(after spot: Int, in place: Place, entries: [CollectionEntry]) -> Int? {
        let pockets = BinderPages.pockets(place, entries: entries)
        return (pockets.dropFirst(spot + 1) + pockets.prefix(spot + 1)).first(where: \.isEmpty)?.index
    }

    /// Cards kept in the case without a spot, into its free ones: a card's own planned spot first,
    /// then the next with nothing planned. A spot planned for another card is left for that card.
    /// Each copy takes a spot, so a ×3 splits; whatever doesn't fit stays in the case without one.
    static func fill(_ place: Place, entries: [CollectionEntry],
                     newId: () -> String = { UUID().uuidString }) -> FilingResult {
        var result = FilingResult()
        let taken = Set(filed(place, entries).compactMap { $0.place?.pocket })
        var free = (0..<place.perPage).filter { !taken.contains($0) }
        for loose in BinderPages.loose(place, entries: entries) {
            for _ in 0..<max(0, loose.qty) {
                let at = free.firstIndex { place.plan?[$0].map { BinderPages.fits(loose, $0) } ?? false }
                    ?? free.firstIndex { place.plan?[$0] == nil }
                guard let at, let copy = result.applied(to: [loose]).first(where: { $0.id == loose.id }) else { break }
                BinderCheck.file(copy, at: PlaceRef(placeId: place.id, page: 0, pocket: free.remove(at: at)),
                                 into: &result, newId: newId)
            }
        }
        return result
    }
}
