import Foundation

// The physical object behind a `CollectionEntry`: where it is, who graded it, what happened to it,
// and (optionally) which card it is. Design and rationale: COPIES.md at the repo root.
//
// Every type here is written into `collection.json`, the iCloud backup and the encrypted-sync
// record, so the decode rules matter more than the shapes: unknown enum values decode to a safe
// default instead of throwing, because one unreadable field must never empty a tin.

/// Somewhere cards physically live.
struct Place: Identifiable, Equatable, Codable {
    var id: String
    var name: String
    var kind: PlaceKind
    /// Binders: pockets per page. Display cases (1.0.9): the whole case, rows × columns. Reuses the
    /// binder lens's type so a binder can be checked against a photographed page with the same grid.
    var shape: BinderShape? = nil
    var sortOrder: Int
    var createdAt: Date
    // Digital binders (BinderPlanning.swift, 1.0.9). A display case uses `plan` too. Top-level and optional on
    // purpose: 1.0.8 reads a place without them and sync carries them through it unchanged.
    /// Which card belongs in each pocket. nil = nothing planned.
    var plan: PocketPlan? = nil
    var cover: BinderCover? = nil
    /// Pages the owner asked for beyond the last used one.
    var pages: Int? = nil
    /// true = only in the app; nil = a binder you can hold, as every one before 1.0.9 was.
    var digital: Bool? = nil
}

enum PlaceKind: String, Codable, CaseIterable, Identifiable {
    case binder, display, storage, grading, other
    var id: String { rawValue }

    /// A kind a newer build added reads as `.other`, never as a decode failure.
    init(from decoder: any Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(PlaceKind.init(rawValue:)) ?? .other
    }

    var label: String {
        switch self {
        case .binder: return "Binder"
        case .display: return "Display case"
        case .storage: return "Storage"
        case .grading: return "Away for grading"
        case .other: return "Other"
        }
    }

    /// Laid out as a grid with one card in each spot: a binder's pages, or a display case.
    var hasPockets: Bool { self == .binder || self == .display }
}

/// Where one entry is. `page` and `pocket` are for binders and display cases: 0-based page (always
/// 0 in a case), and the pocket's row-major index on that page (row × cols + col), matching
/// `BinderSlot`.
struct PlaceRef: Equatable, Hashable, Codable {
    var placeId: String
    var page: Int? = nil
    var pocket: Int? = nil

    /// A pocket is one physical card's spot, so it splits a stack; "in storage box 2" doesn't.
    var isSpecificSpot: Bool { pocket != nil }
}

/// Who graded a slab. nil on a graded entry means PSA — what every row before this existed meant.
enum GradingCompany: String, Codable, CaseIterable, Identifiable {
    // ACE added 2026-12-26 (ACE Grading). A build before it reads "ace" as Other — the decoder
    // below — and keeps the raw string on the record, so nothing is lost through sync.
    case psa, bgs, cgc, sgc, tag, ace, other
    var id: String { rawValue }

    init(from decoder: any Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(GradingCompany.init(rawValue:)) ?? .other
    }

    var label: String {
        switch self {
        case .psa: return "PSA"
        case .bgs: return "BGS"
        case .cgc: return "CGC"
        case .sgc: return "SGC"
        case .tag: return "TAG"
        case .ace: return "ACE"
        case .other: return "Other"
        }
    }
}

/// One dated thing that happened to a copy. Append-only.
struct CopyEvent: Equatable, Codable {
    enum Kind: String, Codable {
        case sentForGrading, returnedFromGrading, moved, note
        /// The owner changed the copy's condition. `condition` is the new one, `previousCondition`
        /// the old — so the timeline can say what it was *then*, not what it is now.
        case conditionChanged
        /// A past acquisition the owner wrote in by hand ("pulled 2019-12-25, NM"). Normally the
        /// acquisition comes from the entry's own `acquiredAt`/`acquiredVia`; see `CopyTimeline`.
        case acquired
        /// Unknown kinds (from a newer build) read as `.note` and are kept, not dropped.
        init(from decoder: any Decoder) throws {
            let raw = try? decoder.singleValueContainer().decode(String.self)
            self = raw.flatMap(Kind.init(rawValue:)) ?? .note
        }
    }
    var kind: Kind
    var at: Date
    var grader: String? = nil      // GradingCompany rawValue
    var feeUsd: Double? = nil
    /// What Grade It predicted when the card was sent ("psa9"), for "did it guess right?".
    var predicted: String? = nil
    /// The grade that came back ("psa10"), on `.returnedFromGrading`.
    var result: String? = nil
    var text: String? = nil
    /// The copy's condition at the time of this event (CardCondition rawValue). Recorded when the
    /// event is written, so a later condition change never rewrites the past.
    var condition: String? = nil
    var previousCondition: String? = nil
    /// `.moved`: where it went (and `fromPlaceId`, where from). Place names are looked up when
    /// shown, so renaming a binder renames it in the history too.
    var placeId: String? = nil
    var fromPlaceId: String? = nil
    /// Stable identity, so one event can be edited or deleted from the history screen. Optional
    /// for the usual decode reason; `CopyHistory` fills it in when it writes an event.
    var id: String? = nil
    /// Written by the app (a move, a condition change) rather than typed by the owner. Both are
    /// editable; this only lets the history say which is which.
    var automatic: Bool? = nil
    /// `.acquired`: how (AcquiredVia rawValue). Kept apart from `text` because `text` is free
    /// writing that may name a seller or a price, and only this is ever published.
    var via: String? = nil
}

extension CollectionEntry {
    var graderValue: GradingCompany? {
        guard grade != nil else { return nil }
        return grader.flatMap(GradingCompany.init(rawValue:)) ?? .psa
    }

    /// The copy is at a grader now: its most recent grading event is a send with no return after.
    var isAwayForGrading: Bool {
        guard let last = (events ?? []).last(where: { $0.kind == .sentForGrading || $0.kind == .returnedFromGrading })
        else { return false }
        return last.kind == .sentForGrading
    }

    /// The catalog's graded prices are PSA's. A slab from anyone else is valued as a raw Near Mint
    /// copy until the catalog carries that grader (COPIES.md §3, decided 2026-12-23) — never a
    /// number we don't have. `valuedAtRawPrice` is what the UI checks to say so on the card.
    var valuedAtRawPrice: Bool { (graderValue ?? .psa) != .psa }

    /// What to look the price up as. Identity for raw cards and PSA slabs.
    var pricedAs: CollectionEntry {
        guard valuedAtRawPrice else { return self }
        var raw = self
        raw.grade = nil
        raw.condition = CardCondition.nm.rawValue
        return raw
    }

    /// Facts that belong to exactly one physical card. A copy carrying any of them is its own row
    /// and must never be folded into a stack (`hasAcquisitionDetail`).
    var hasPhysicalCopyDetail: Bool {
        (place?.isSpecificSpot ?? false)
            || !(certNumber ?? "").isEmpty
            || !(note ?? "").isEmpty
            || copyId != nil
            || !(events ?? []).isEmpty
            || openedFrom != nil
    }
}

/// "TT-7K3M-Q9XD": an owner-issued ID for one physical card (COPIES.md §4). 40 random bits in
/// Crockford base32 — no I, L, O or U — so it survives being read off a label by eye.
enum CopyID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 5)
        _ = SecRandomCopyBytes(kSecRandomDefault, 5, &bytes)
        return format(bytes)
    }

    static func format(_ bytes: [UInt8]) -> String {
        precondition(bytes.count == 5)
        let n = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let chars = (0..<8).reversed().map { alphabet[Int((n >> (UInt64($0) * 5)) & 31)] }
        return "TT-\(String(chars[0..<4]))-\(String(chars[4..<8]))"
    }

    /// Read back what a person typed or a QR carried: case, spaces and the usual misreadings
    /// (O→0, I/L→1) forgiven. nil if it isn't an ID.
    static func normalize(_ text: String) -> String? {
        var body = text.uppercased().replacingOccurrences(of: " ", with: "")
        if body.hasPrefix("TT-") { body.removeFirst(3) } else if body.hasPrefix("TT") { body.removeFirst(2) }
        body = body.replacingOccurrences(of: "-", with: "")
        let mapped = body.map { ch -> Character in ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch }
        guard mapped.count == 8, mapped.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return "TT-\(String(mapped[0..<4]))-\(String(mapped[4..<8]))"
    }
}
