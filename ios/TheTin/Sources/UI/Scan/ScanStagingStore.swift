import Foundation
import Observation

/// A scanned card awaiting review/commit. Lives only in the local staging store — never
/// an owned `CollectionEntry` until the user routes it.
struct ScanDraft: Identifiable, Equatable, Codable {
    let id: String
    var cardId: String
    var variant: CardVariant
    var condition: CardCondition
    var qty: Int
    let addedAt: Date
    /// One copy's price, whatever `qty` is. Blind at scan time; repriced in review for the printing,
    /// condition and grade.
    var priceUsdSnapshot: Double?
    /// How these cards were acquired, captured at scan time from the scanner's picker.
    /// Optional: `ScanDraft` is Codable and persists to disk, so a defaulted non-optional would
    /// make every staged tray written before this existed fail to decode.
    var acquiredVia: AcquiredVia? = nil
    /// Border ratios the user has confirmed by dragging the lines in the centring editor. Nil
    /// means "not measured", never "measured and we're unsure" — an automatic reading is only
    /// ever a starting position for the editor, never a value that reaches the row (see
    /// `Centering`). Optional for the same decode reason as `acquiredVia`.
    var centering: Centering? = nil
    /// File name (not path) of this draft's scan plate inside `ScanStagingPaths.platesDir`, the
    /// picture the centring editor draws its lines on. Nil for drafts staged before this existed,
    /// for look-ups, and whenever the card left the frame before the lock resolved.
    var plateFile: String? = nil
    /// `CardLanguage` rawValue the card is printed in; nil = English. Same "missing means English"
    /// rule as `CollectionEntry.language`, and Optional for the same decode reason as the rest.
    var language: String? = nil
    /// The scanner couldn't tell the language and wrote English. nil = it was sure, or the draft
    /// came from somewhere with no reading (a look-up, a trade).
    var languageUnsure: Bool? = nil
    /// A slab: the same four facts a graded `CollectionEntry` records, by the same rules (`Grade`
    /// rawValue; no grader means PSA). Absent for a raw card, so a tray without slabs is written
    /// exactly as before, and a build that doesn't know them reads the rest.
    var grade: String? = nil
    var grader: String? = nil
    var gradeLabel: String? = nil
    var certNumber: String? = nil

    var languageValue: CardLanguage { CardLanguage(stored: language) }

    var gradeValue: Grade? {
        get { grade.flatMap(Grade.init(rawValue:)) }
        set { grade = newValue?.rawValue }
    }
    var graderValue: GradingCompany {
        get { grader.flatMap(GradingCompany.init(rawValue:)) ?? .psa }
        set { grader = newValue == .psa ? nil : newValue.rawValue }
    }

    /// Whether this is one particular card, so it can't stand for several: a slab, or a card whose
    /// own borders were measured.
    var isOneCard: Bool { gradeValue != nil || centering != nil }

    /// The draft with its parts agreeing: one particular card counts once, and a raw card carries
    /// nothing from a slab. The edit sheet only settles on Save, so trying a grade and going back
    /// to Raw loses nothing typed on the way.
    var settled: ScanDraft {
        func clean(_ text: String?) -> String? {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var d = self
        d.qty = isOneCard ? 1 : max(1, qty)
        if gradeValue == nil {
            d.grade = nil; d.grader = nil; d.gradeLabel = nil; d.certNumber = nil
        } else {
            d.graderValue = graderValue
            d.gradeLabel = clean(gradeLabel)
            d.certNumber = clean(certNumber)
        }
        return d
    }

    /// The copy this draft becomes when it is filed. The tray and Show mode price this one, so what
    /// they show is what the tin will say. A slab has no raw condition: its grade is its condition.
    func entry(id: String? = nil, groupId: String = "", addedAt: Date? = nil) -> CollectionEntry {
        let d = settled
        var e = CollectionEntry(id: id ?? d.id, cardId: d.cardId, groupId: groupId, qty: d.qty,
                                condition: d.gradeValue == nil ? d.condition.rawValue : nil,
                                grade: d.grade, pricePaid: nil, acquiredAt: nil, acquiredFrom: nil,
                                addedAt: addedAt ?? d.addedAt, variant: d.variant.rawValue,
                                acquiredVia: d.acquiredVia?.rawValue, centering: d.centering)
        e.grader = d.grader
        e.gradeLabel = d.gradeLabel
        e.certNumber = d.certNumber
        e.language = d.languageValue.stored
        return e
    }

    /// The scanner read the wrong card: put the right one on this draft.
    ///
    /// Everything that is about the piece of cardboard stays: its condition or grade, count, how it was got,
    /// its picture and the centering measured on it. So does its language, "not sure" mark included:
    /// that was read from the words printed on the card, not from which card it was taken for.
    /// The printing stays when the new card comes in it, and otherwise goes back to the usual guess.
    /// The price goes, because it was the other card's.
    mutating func changeCard(to card: CardRecord, offered: [CardVariant]) {
        guard card.id != cardId else { return }
        cardId = card.id
        priceUsdSnapshot = nil
        guard !offered.contains(variant) else { return }
        let usual = CardVariant.defaultFor(rarity: card.rarity)
        variant = offered.contains(usual) ? usual : (offered.first ?? usual)
    }

    /// The same, with the printings the catalog lists for the new card.
    mutating func changeCard(to card: CardRecord, in store: CatalogStore) {
        let listed = (try? store.variantPrices(cardId: card.id)) ?? []
        changeCard(to: card, offered: EntryFormView.offeredVariants(catalog: listed))
    }
}

/// Local, ephemeral holding area for scanned drafts. NOT part of `collection.entries`, so
/// staged cards never feed For-You until committed. Persists to disk via an injected sink
/// (Task 3); `.inMemory()` uses a no-op sink for tests.
@MainActor @Observable
final class ScanStagingStore {
    private(set) var drafts: [ScanDraft] = []
    private let persist: ([ScanDraft]) -> Void

    init(initial: [ScanDraft] = [], persist: @escaping ([ScanDraft]) -> Void) {
        self.drafts = initial
        self.persist = persist
    }

    static func inMemory() -> ScanStagingStore { ScanStagingStore(persist: { _ in }) }

    var totalUsd: Double { drafts.reduce(0) { $0 + ($1.priceUsdSnapshot ?? 0) * Double($1.qty) } }
    /// Cards, not rows: a row of three counts three.
    var cardCount: Int { drafts.reduce(0) { $0 + $1.qty } }

    func append(_ draft: ScanDraft) { drafts.insert(draft, at: 0); persist(drafts) }

    /// Removing a draft deletes its plate. A scan plate is ~100 KB and nothing else references it,
    /// so leaving them behind would grow Application Support without bound for the whole life of
    /// the install — every scan ever taken, including the ones filed or cleared minutes later.
    func remove(id: String) {
        drafts.removeAll { $0.id == id && discardPlate($0) }
        persist(drafts)
    }

    func clear() {
        drafts.forEach { _ = discardPlate($0) }
        drafts.removeAll()
        persist(drafts)
    }

    /// Deletes a draft's plate file. Always returns true so it can ride along inside `removeAll`.
    @discardableResult
    private func discardPlate(_ draft: ScanDraft) -> Bool {
        if let name = draft.plateFile { deletePlate(name) }
        return true
    }

    /// Injected so the in-memory store touches no disk. The persisted store deletes for real.
    var deletePlate: (String) -> Void = { _ in }

    /// Writes back a draft edited as a whole (the tray's edit sheet). Nothing happens if it has left
    /// the tray since.
    func update(_ draft: ScanDraft) {
        guard let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        drafts[i] = draft.settled; persist(drafts)
    }

    func updateCentering(id: String, _ c: Centering) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].centering = c; persist(drafts)
    }

    func updateVariant(id: String, _ v: CardVariant) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].variant = v; persist(drafts)
    }
    /// Choosing a language by hand settles it: the "not sure" mark goes.
    func updateLanguage(id: String, _ l: CardLanguage) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].language = l.stored; drafts[i].languageUnsure = nil; persist(drafts)
    }
    func updateCondition(id: String, _ c: CardCondition) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].condition = c; persist(drafts)
    }

    /// Recompute every draft's price snapshot. The review screen passes a resolver aware of the
    /// printing, condition and grade (`TradePrices.unitUsd` over its batch-fetched prices) on open
    /// and after each edit. Tray total and review total both sum these, so they always agree.
    func reprice(_ resolve: (ScanDraft) -> Double?) {
        guard !drafts.isEmpty else { return }
        for i in drafts.indices { drafts[i].priceUsdSnapshot = resolve(drafts[i]) }
        persist(drafts)
    }
}

struct ScanStagingPaths {
    var fileURL: URL
    /// Scan plates, one JPEG per draft, beside the JSON. A directory rather than base64 in the
    /// draft: the JSON is rewritten in full on every mutation — every reprice, every variant
    /// edit — and inlining ~100 KB per draft would make a 50-card tray a 5 MB rewrite per tap.
    var platesDir: URL

    /// `platesDir` defaults to a folder beside the JSON, so a caller that only knows where the
    /// staging file goes — every test that existed before plates did — still gets a consistent
    /// pair rather than plates landing in Application Support during a test run.
    init(fileURL: URL, platesDir: URL? = nil) {
        self.fileURL = fileURL
        self.platesDir = platesDir
            ?? fileURL.deletingLastPathComponent().appendingPathComponent("scan-plates",
                                                                          isDirectory: true)
    }

    static func `default`() -> ScanStagingPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ScanStagingPaths(fileURL: base.appendingPathComponent("scan-staging.json"),
                                platesDir: base.appendingPathComponent("scan-plates", isDirectory: true))
    }
}

extension ScanStagingStore {
    /// Disk-backed staging store. Loads persisted drafts on init and rewrites the file
    /// (atomic) on every mutation. Failures degrade to in-memory (never crash scanning).
    static func persisted(paths: ScanStagingPaths = .default()) -> ScanStagingStore {
        let loaded: [ScanDraft] = (try? Data(contentsOf: paths.fileURL))
            .flatMap { try? JSONDecoder().decode([ScanDraft].self, from: $0) } ?? []
        let store = ScanStagingStore(initial: loaded, persist: { drafts in
            try? FileManager.default.createDirectory(
                at: paths.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(drafts) {
                try? data.write(to: paths.fileURL, options: .atomic)
            }
        })
        store.deletePlate = { name in
            try? FileManager.default.removeItem(at: paths.platesDir.appendingPathComponent(name))
        }
        // Orphans: a plate whose draft is gone. The pairing can break either way round — a crash
        // between writing the plate and persisting the draft, or a staging JSON that failed to
        // decode and reset to empty while the plates survived. Neither is reachable from the UI,
        // so nothing else would ever delete them.
        let live = Set(loaded.compactMap(\.plateFile))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: paths.platesDir.path)) ?? []
        where !live.contains(name) {
            try? FileManager.default.removeItem(at: paths.platesDir.appendingPathComponent(name))
        }
        return store
    }

    /// Writes a scan plate for `draftId` and returns its file name, or nil if it couldn't be
    /// written — in which case the draft simply has no plate and the editor offers no picture.
    static func writePlate(_ jpeg: Data, draftId: String,
                           paths: ScanStagingPaths = .default()) -> String? {
        try? FileManager.default.createDirectory(at: paths.platesDir, withIntermediateDirectories: true)
        let name = "\(draftId).jpg"
        do {
            try jpeg.write(to: paths.platesDir.appendingPathComponent(name), options: .atomic)
            return name
        } catch { return nil }
    }
}
