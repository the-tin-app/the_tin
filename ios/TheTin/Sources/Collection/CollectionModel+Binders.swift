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
    func canPushCards(in binder: Place, at pocket: Int) -> Bool {
        let run = (binder.plan ?? PocketPlan()).pushed(at: pocket)
        guard !run.isEmpty else { return false }
        return !entries.contains { e in
            guard e.place?.placeId == binder.id, let page = e.place?.page, let p = e.place?.pocket else { return false }
            return page * binder.perPage + p >= pocket
        }
    }
}
