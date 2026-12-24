import Foundation

/// What a published `CopyRecord` reads as, word for word. Used by the app's preview (what the
/// owner is about to publish) and by the app's view of someone else's label, and mirrored by
/// `site/assets/copy-record.js` — the same fixture is checked on both sides, so the web page and
/// the app can't tell a different story about one card.
///
/// Everything here is the OWNER'S statement. Nothing is verified by The Tin; the page says so,
/// and the one checkable fact — a slab's cert number — is shown with where to check it.
enum CopyRecordText {
    static let conditions = ["NM": "Near Mint", "LP": "Lightly Played", "MP": "Moderately Played",
                             "HP": "Heavily Played", "DMG": "Damaged"]
    static let graders = ["psa": "PSA", "bgs": "BGS", "cgc": "CGC", "sgc": "SGC", "tag": "TAG", "other": "Other grader"]

    struct Row: Equatable { let label: String; let value: String }

    struct Line: Equatable {
        let day: String       // yyyy-MM-dd
        let text: String
        let detail: String?
        /// "3 yr 2 mo later": the time since the line before, which is what makes "kept until"
        /// readable. nil on the first line and for gaps under two days.
        let gap: String?
    }

    static let heading = "Owner's record"
    static let historyHeading = "History, as recorded by the owner"
    static func footnote(_ r: CopyRecord) -> String {
        "Written by the card's owner in The Tin, as of \(r.pub). The Tin doesn't check it. Condition is the owner's opinion, not a grading company's."
    }

    /// The facts at the top. When the history opens with how the card was got, "How it was got"
    /// and "Since" are left to it rather than said twice.
    static func rows(_ r: CopyRecord) -> [Row] {
        var out: [Row] = []
        func row(_ k: String, _ v: String?) { if let v, !v.isEmpty { out.append(Row(label: k, value: v)) } }
        row("Copy ID", r.i)
        if r.gr != nil || r.g != nil || r.gl != nil {
            row("Grade", [r.gr.flatMap { graders[$0] }, r.gl ?? r.g].compactMap { $0 }.joined(separator: " "))
        }
        row("Cert", r.cert)
        row("Condition", r.d.flatMap { conditions[$0] })
        let opensWithAcquisition = history(r).first.map { _ in r.h?.first?.k == "acquired" } ?? false
        if !opensWithAcquisition {
            if let d0 = r.d0.flatMap({ conditions[$0] }) { row("When acquired", d0) }
            if let via = r.via.flatMap(AcquiredVia.init(rawValue:)) {
                row("How it was got", CopyTimeline.viaTitle(via, from: via == .pulled ? r.from : nil))
            }
            row("Since", r.on)
        }
        return out
    }

    /// Where a reader can check the grade for themselves.
    static func certHint(_ r: CopyRecord) -> String? {
        guard r.cert != nil else { return nil }
        let grader = r.gr.flatMap { graders[$0] }.flatMap { $0 == "Other grader" ? nil : $0 }
        return grader.map { "Check this number on \($0)'s website." } ?? "Check this number on the grader's website."
    }

    static func history(_ r: CopyRecord) -> [Line] {
        var out: [Line] = []
        var lastDay: String?
        for ev in r.h ?? [] {
            guard let date = parseDay(ev.at), let (text, detail) = words(ev, record: r) else { continue }
            let gap = lastDay.flatMap(parseDay).flatMap { CopyTimeline.gap(from: $0, to: date, calendar: utc) }
            out.append(Line(day: ev.at, text: text, detail: detail, gap: gap))
            lastDay = ev.at
        }
        return out
    }

    private static func words(_ ev: CopyRecord.Event, record r: CopyRecord) -> (String, String?)? {
        let grader = ev.gr.flatMap { graders[$0] }
        let condition = ev.d.flatMap { conditions[$0] }
        switch ev.k {
        case "acquired":
            let via = ev.via.flatMap(AcquiredVia.init(rawValue:))
            let text = CopyTimeline.viaTitle(via, from: via == .pulled ? r.from : nil) ?? "Acquired"
            return (text, condition.map { "\($0) (owner's opinion)" })
        case "sent":
            return (grader.map { "Sent to \($0) for grading" } ?? "Sent for grading", condition.map { "Sent as \($0)" })
        case "graded":
            return (["Graded", ev.gl ?? ev.g, grader.map { "by \($0)" }].compactMap { $0 }.joined(separator: " "), nil)
        case "condition":
            return condition.map { ("Condition now \($0)", nil) }
        default:
            return nil   // a kind from a newer build: left out, not guessed at
        }
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()

    static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter(); f.calendar = utc
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = utc.timeZone; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}
