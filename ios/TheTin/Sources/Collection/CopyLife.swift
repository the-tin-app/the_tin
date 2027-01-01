import Foundation

// A physical card's life: the events the app writes for it, the timeline it reads as, the
// grading round trip, and the check of a binder against the record. Design: COPIES.md §2–3.
//
// Tomas (2026-12-23): "see that a card was pulled on X date in Y condition, kept until A date,
// then sent for grading and got a X grade by ABC company." Everything here is pure — the views and
// `CollectionModel` call it, and the tests drive it directly.

// MARK: - Writing history

enum CopyHistory {
    static func newEvent(_ kind: CopyEvent.Kind, at: Date, automatic: Bool = false) -> CopyEvent {
        CopyEvent(kind: kind, at: at, id: UUID().uuidString, automatic: automatic ? true : nil)
    }

    /// The events a save implies, appended to `updated`. Called with the entry as it was and as the
    /// owner left it, so a move or a condition change is written down the moment it happens —
    /// with the condition *as it was then*.
    ///
    /// Nothing is recorded for a brand-new entry (its acquisition is the start of the timeline)
    /// or for a stack of more than one card (a history belongs to ONE physical card).
    static func recordingChanges(from old: CollectionEntry?, to updated: CollectionEntry,
                                 at now: Date = Date()) -> CollectionEntry {
        guard let old, updated.qty == 1 else { return updated }
        var e = updated
        var added: [CopyEvent] = []
        if old.place?.placeId != updated.place?.placeId, updated.place != nil || old.place != nil {
            var ev = newEvent(.moved, at: now, automatic: true)
            ev.placeId = updated.place?.placeId
            ev.fromPlaceId = old.place?.placeId
            ev.condition = updated.condition
            added.append(ev)
        }
        if updated.grade == nil, old.grade == nil, let was = old.condition, let now_ = updated.condition, was != now_ {
            var ev = newEvent(.conditionChanged, at: now, automatic: true)
            ev.condition = now_
            ev.previousCondition = was
            added.append(ev)
        }
        if !added.isEmpty { e.events = (e.events ?? []) + added }
        return e
    }
}

// MARK: - Reading history

struct TimelineItem: Equatable, Identifiable {
    enum Kind: Equatable { case acquired, added, event(CopyEvent.Kind), sold }
    var id: String
    var kind: Kind
    /// nil = the owner didn't record when. Shown as "Date unknown", never guessed.
    var date: Date?
    var title: String
    var detail: String?
    /// Index into the entry's `events`, for edit/delete. nil for items derived from entry fields.
    var eventId: String?
}

enum CopyTimeline {
    struct Names {
        var place: (String) -> String? = { _ in nil }
        var sealed: (String) -> String? = { _ in nil }
    }

    /// The condition the copy had when it arrived: the `previousCondition` of its first recorded
    /// condition change, else what it is now.
    static func conditionAtAcquisition(_ e: CollectionEntry) -> String? {
        // A hand-written acquisition that says what condition it was in is the owner's direct
        // statement about then, and beats working it back from later changes.
        if let said = handAcquisition(e)?.condition { return said }
        let changes = (e.events ?? []).filter { $0.kind == .conditionChanged }.sorted { $0.at < $1.at }
        return changes.first?.previousCondition ?? e.condition
    }

    /// The copy's story, oldest first. Undated items keep their place relative to the
    /// acquisition: a hand-written acquisition with no date still opens the story.
    static func items(for e: CollectionEntry, names: Names = Names()) -> [TimelineItem] {
        var out: [TimelineItem] = []
        let events = e.events ?? []
        let handAcquired = events.contains { $0.kind == .acquired }
        if !handAcquired {
            out.append(acquisition(e, names: names))
        }
        for ev in events.sorted(by: { $0.at < $1.at }) {
            out.append(item(ev, entry: e, names: names))
        }
        if let soldAt = e.soldAt {
            out.append(TimelineItem(id: "sold", kind: .sold, date: soldAt, title: "Left the tin", detail: nil))
        }
        // Stable: acquisition first, then by date.
        return out.enumerated().sorted { a, b in
            let ka = a.element.kind == .acquired || a.element.kind == .added || a.element.kind == .event(.acquired)
            let kb = b.element.kind == .acquired || b.element.kind == .added || b.element.kind == .event(.acquired)
            if ka != kb { return ka }
            switch (a.element.date, b.element.date) {
            case let (x?, y?) where x != y: return x < y
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private static func conditionText(_ raw: String?) -> String? {
        raw.flatMap(CardCondition.init(rawValue:))?.rawValue
    }

    /// "Pulled from Evolving Skies Booster Box", "Bought"… nil when how is unknown and there's no
    /// sealed product to name.
    static func viaTitle(_ via: AcquiredVia?, from: String?) -> String? {
        switch via {
        case .pulled?: return from.map { "Pulled from \($0)" } ?? "Pulled"
        case .bought?: return "Bought"
        case .traded?: return "Traded for"
        case .gift?: return "Received as a gift"
        case nil: return from.map { "Pulled from \($0)" }
        }
    }

    static func acquisition(_ e: CollectionEntry, names: Names) -> TimelineItem {
        let cond = conditionText(conditionAtAcquisition(e))
        let from = e.openedFrom.flatMap(names.sealed)
        let title = viaTitle(e.acquiredViaValue, from: from)
            ?? (e.acquiredAt == nil ? "Added to the tin" : "Acquired")
        // No acquisition date recorded: the date it was added is the honest fallback ONLY when
        // the item says "Added to the tin" — never under "Pulled" or "Bought".
        let dated = e.acquiredAt ?? (e.acquiredViaValue == nil && from == nil ? e.addedAt : nil)
        return TimelineItem(id: "acquired", kind: e.acquiredAt == nil && e.acquiredViaValue == nil && from == nil ? .added : .acquired,
                            date: dated, title: title, detail: cond.map { "\($0) (owner's opinion)" })
    }

    static func item(_ ev: CopyEvent, entry: CollectionEntry, names: Names) -> TimelineItem {
        let grader = ev.grader.flatMap(GradingCompany.init(rawValue:))?.label
        let id = ev.id ?? "\(ev.kind.rawValue)-\(ev.at.timeIntervalSince1970)"
        let title: String
        var detail: String? = nil
        switch ev.kind {
        case .sentForGrading:
            title = grader.map { "Sent to \($0) for grading" } ?? "Sent for grading"
            detail = conditionText(ev.condition).map { "Sent as \($0)" }
        case .returnedFromGrading:
            let g = ev.result.flatMap(Grade.init(rawValue:))
            let number = g.map { String($0.rawValue.dropFirst(3)) }
            title = ["Graded", ev.text ?? number, grader.map { "by \($0)" }].compactMap { $0 }.joined(separator: " ")
            detail = ev.predicted.flatMap(Grade.init(rawValue:)).map { "Predicted \($0.rawValue.dropFirst(3))" }
        case .moved:
            let to = ev.placeId.flatMap(names.place)
            title = to.map { "Moved to \($0)" } ?? "Taken out of its place"
        case .conditionChanged:
            title = "Condition now \(conditionText(ev.condition) ?? "?")"
            detail = conditionText(ev.previousCondition).map { "Was \($0)" }
        case .acquired:
            title = ev.text ?? viaTitle(ev.via.flatMap(AcquiredVia.init(rawValue:)), from: nil) ?? "Acquired"
            detail = conditionText(ev.condition).map { "\($0) (owner's opinion)" }
        case .note:
            title = ev.text ?? "Note"
        }
        return TimelineItem(id: id, kind: .event(ev.kind), date: ev.at, title: title, detail: detail, eventId: ev.id)
    }

    /// "1 yr 2 mo later" between two dated items — what makes "kept until" readable.
    static func gap(from a: Date?, to b: Date?, calendar: Calendar = .current) -> String? {
        guard let a, let b, b > a else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: a, to: b)
        let y = c.year ?? 0, m = c.month ?? 0, d = c.day ?? 0
        if y == 0 && m == 0 { return d < 2 ? nil : "\(d) days later" }
        return [y > 0 ? "\(y) yr" : nil, m > 0 ? "\(m) mo" : nil].compactMap { $0 }.joined(separator: " ") + " later"
    }

    /// What a PUBLISHED record may say about the past (COPIES.md §4): how it was got (not from
    /// whom, not for what), grading sends and results with the grader (not the fee), and
    /// condition changes. Moves, notes, prices and sales are never published.
    static func publishable(_ e: CollectionEntry) -> [CopyRecord.Event] {
        let day = CopyRecord.day
        var out: [CopyRecord.Event] = []
        // The story opens with how it was got: the owner's hand-written acquisition if there is
        // one (its date, condition and how — never its free text, which may name a seller), else
        // the entry's own acquisition date. No date, no line: an undated start can't anchor
        // "kept for 4 years".
        if let hand = handAcquisition(e) {
            out.append(.init(k: "acquired", at: day(hand.at), d: hand.condition, via: hand.via))
        } else if let at = e.acquiredAt {
            out.append(.init(k: "acquired", at: day(at), d: conditionAtAcquisition(e), via: e.acquiredVia))
        }
        for ev in (e.events ?? []).sorted(by: { $0.at < $1.at }) {
            switch ev.kind {
            case .sentForGrading:
                out.append(.init(k: "sent", at: day(ev.at), gr: ev.grader, d: ev.condition))
            case .returnedFromGrading:
                out.append(.init(k: "graded", at: day(ev.at), gr: ev.grader,
                                 g: ev.result.flatMap(Grade.init(rawValue:)).map { String($0.rawValue.dropFirst(3)) },
                                 gl: ev.text))
            case .conditionChanged:
                out.append(.init(k: "condition", at: day(ev.at), d: ev.condition))
            case .moved, .note, .acquired:
                continue
            }
        }
        return out
    }

    /// The owner's hand-written acquisition, if any (the earliest, should there be two).
    static func handAcquisition(_ e: CollectionEntry) -> CopyEvent? {
        (e.events ?? []).filter { $0.kind == .acquired }.min { $0.at < $1.at }
    }
}

// MARK: - Grading tracker

enum GradingTracker {
    /// The copy goes to a grader. Records the condition it left in, the fee, and the prediction.
    /// The fee is in the copy's own currency; a copy with no amount yet takes `currency`.
    static func send(_ e: CollectionEntry, to grader: GradingCompany, fee: Double?, predicted: Grade?,
                     currency: Currency = .usd, at: Date = Date()) -> CollectionEntry {
        var out = e
        var ev = CopyHistory.newEvent(.sentForGrading, at: at)
        ev.grader = grader.rawValue
        ev.feeUsd = fee
        ev.predicted = predicted?.rawValue
        ev.condition = e.condition
        if fee != nil, !e.hasTypedAmount { out.currency = currency.stored }
        out.events = (e.events ?? []) + [ev]
        return out
    }

    /// The slab comes back. Sets the grade, grader, label and cert on the copy; carries the fee
    /// onto `gradingFeeUsd` when none was recorded; optionally files it somewhere new.
    static func returned(_ e: CollectionEntry, grade: Grade?, label: String?, cert: String?,
                         place: PlaceRef?, at: Date = Date()) -> CollectionEntry {
        let send = (e.events ?? []).last { $0.kind == .sentForGrading }
        var out = e
        var ev = CopyHistory.newEvent(.returnedFromGrading, at: at)
        ev.grader = send?.grader
        ev.predicted = send?.predicted
        ev.result = grade?.rawValue
        ev.text = label.flatMap { $0.isEmpty ? nil : $0 }
        out.events = (e.events ?? []) + [ev]
        if let grade {
            out.grade = grade.rawValue
            out.grader = send?.grader
            out.gradeLabel = ev.text
        }
        if let cert, !cert.isEmpty { out.certNumber = cert }
        if out.gradingFeeUsd == nil { out.gradingFeeUsd = send?.feeUsd }
        if let place {
            out = CopyHistory.recordingChanges(from: out, to: { var x = out; x.place = place; return x }(), at: at)
        }
        return out
    }

    struct Accuracy: Equatable {
        var exact = 0, withinOne = 0, total = 0
        var averageMiss: Double { total == 0 ? 0 : Double(misses) / Double(total) }
        fileprivate var misses = 0
    }

    /// "Did Grade It guess right?" over every returned copy that had a prediction.
    static func accuracy(_ entries: [CollectionEntry]) -> Accuracy {
        var a = Accuracy()
        for e in entries {
            for ev in e.events ?? [] where ev.kind == .returnedFromGrading {
                guard let p = ev.predicted.flatMap(Grade.init(rawValue:)), let r = ev.result.flatMap(Grade.init(rawValue:)),
                      let pn = Int(p.rawValue.dropFirst(3)), let rn = Int(r.rawValue.dropFirst(3)) else { continue }
                a.total += 1
                if pn == rn { a.exact += 1 }
                if abs(pn - rn) <= 1 { a.withinOne += 1 }
                a.misses += abs(pn - rn)
            }
        }
        return a
    }

    /// Days since it was sent, for "away 41 days".
    static func daysAway(_ e: CollectionEntry, now: Date = Date()) -> Int? {
        guard e.isAwayForGrading, let sent = (e.events ?? []).last(where: { $0.kind == .sentForGrading }) else { return nil }
        return Calendar.current.dateComponents([.day], from: sent.at, to: now).day
    }
}

// MARK: - Binder check

/// One pocket compared: what the photo shows against what the record says (COPIES.md §2).
struct BinderCheckRow: Equatable, Identifiable {
    enum Result: Equatable { case match, notLogged, mismatch, missing, unread }
    var page: Int
    var pocket: Int
    var seen: String?          // card id in the photo
    var expected: CollectionEntry?
    var result: Result
    var id: String { "\(page).\(pocket)" }
}

enum BinderCheck {
    /// Compares every pocket either side knows about. Nothing is changed — this is a report, and
    /// each row's fix is one tap in the view.
    ///
    /// `firstPage` is the binder page (0-based) the scan's first photographed page is. The lens
    /// numbers its photos from the start of the scan, not from the binder's front cover, so a
    /// scan of pages 4–6 would otherwise be compared with pages 1–3 — and filing from the check
    /// would put cards in the wrong pockets.
    static func compare(scan: BinderScan, place: Place, entries: [CollectionEntry], firstPage: Int = 0) -> [BinderCheckRow] {
        let shape = place.shape ?? scan.shape
        var expected: [String: CollectionEntry] = [:]
        for e in entries where e.place?.placeId == place.id {
            guard let page = e.place?.page, let pocket = e.place?.pocket else { continue }
            expected["\(page).\(pocket)"] = e
        }
        var seen: [String: (page: Int, pocket: Int, card: String?)] = [:]
        for s in scan.entries where s.slot.page < scan.pagesCaptured {
            let pocket = s.slot.row * shape.cols + s.slot.col
            let page = s.slot.page + firstPage
            seen["\(page).\(pocket)"] = (page, pocket, s.cardId)
        }
        var rows: [BinderCheckRow] = []
        let keys = Set(expected.keys).union(seen.keys)
        for key in keys {
            let parts = key.split(separator: ".").compactMap { Int($0) }
            let page = parts[0], pocket = parts[1]
            // A pocket on a page that wasn't photographed can't be judged.
            guard page >= firstPage, page < firstPage + scan.pagesCaptured else { continue }
            let want = expected[key]
            let got = seen[key]
            let result: BinderCheckRow.Result
            switch (got, want) {
            case let (g?, w?):
                if let card = g.card { result = card == w.cardId ? .match : .mismatch } else { result = .unread }
            case let (g?, nil):
                result = g.card == nil ? .unread : .notLogged
            case (nil, _?):
                result = .missing
            case (nil, nil):
                continue
            }
            rows.append(BinderCheckRow(page: page, pocket: pocket, seen: got?.card, expected: want, result: result))
        }
        return rows.sorted { ($0.page, $0.pocket) < ($1.page, $1.pocket) }
    }

    /// The binder page the scan most likely starts on: the offset where the most photographed
    /// pockets show the card the tin has there. 0 when nothing matches anywhere (a binder with no
    /// pockets recorded yet starts at its front), and the earliest page on a tie.
    static func likelyFirstPage(scan: BinderScan, place: Place, entries: [CollectionEntry]) -> Int {
        let lastRecorded = entries.filter { $0.place?.placeId == place.id }.compactMap { $0.place?.page }.max() ?? 0
        var best = (page: 0, matches: 0)
        for first in 0...lastRecorded {
            let n = compare(scan: scan, place: place, entries: entries, firstPage: first)
                .filter { $0.result == .match }.count
            if n > best.matches { best = (first, n) }
        }
        return best.page
    }
}
