import Foundation

extension CollectionModel {
    /// Change one binder's plan. Read fresh each time, so two quick taps build on each other
    /// rather than the second one undoing the first.
    @discardableResult
    func editPlan(of binderId: String, _ change: (inout PocketPlan) -> Void) async -> Bool {
        guard var binder = place(binderId) else { return false }
        var plan = binder.plan ?? PocketPlan()
        change(&plan)
        binder.plan = plan.isEmpty ? nil : plan
        return await savePlace(binder)
    }

    /// Pushing cards along is a plan for sleeves that aren't recorded yet. Once copies are filed in
    /// those pockets the record would say one thing and the plan another, so it isn't offered.
    /// Nor in a display case, where every spot is somewhere you can point at.
    func canPushCards(in binder: Place, at pocket: Int) -> Bool {
        guard !binder.isCase else { return false }
        let run = (binder.plan ?? PocketPlan()).pushed(at: pocket)
        guard !run.isEmpty else { return false }
        return !entries.contains { e in
            guard e.place?.placeId == binder.id, let page = e.place?.page, let p = e.place?.pocket else { return false }
            return page * binder.perPage + p >= pocket
        }
    }

    /// Rename or resize a display case. A card keeps its row and column, so changing the number of
    /// columns renumbers the spots of the copies in it too.
    @discardableResult
    func saveCase(id: String, name: String, shape: BinderShape) async -> Bool {
        guard let before = place(id) else { return false }
        var resized = DisplayCase.resized(before, to: shape, entries: allEntries)
        resized.place.name = name
        guard await savePlace(resized.place) else { return false }
        guard await updateSpots(resized.moved) else {
            await savePlace(before)
            return false
        }
        return true
    }

    /// Give the cards kept in a case without a spot the free ones, in order. Undoable.
    func placeLooseCards(inCase id: String) async {
        guard let place = place(id) else { return }
        let result = DisplayCase.fill(place, entries: entries)
        let n = result.changed.filter { $0.place?.pocket != nil }.count
        await applyFiling(result, message: "Placed \(n) \(n == 1 ? "card" : "cards") in \(place.name)")
    }
}
