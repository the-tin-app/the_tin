import Foundation

/// One row of the catalog's `graded_price` table (COPIES.md §3): the latest US-dollar price for a
/// grader's grade, for every grade `price_latest` has no column for — every grader but PSA, plus
/// PSA half grades. The prices are for the card's main printing (`PriceRecord.rawPrinting`).
struct SlabPrice: Equatable {
    /// PPT's key, verbatim: "tag10", "cgc9_5", "psa8_5".
    let key: String
    /// `''` = the grade as a whole; for a 10, also a grader's own tier where PPT splits them.
    let label: String
    let usd: Double
    let salesCount: Int
    /// "yyyy-MM-dd" of the newest dated sale; nil when unknown (tiers carry no dates).
    let lastSale: String?

    /// The grader, from the key. nil for one this app doesn't know.
    var company: GradingCompany? {
        let letters = String(key.prefix { $0.isLetter })
        guard let c = GradingCompany(rawValue: letters), c != .other else { return nil }
        return c
    }

    /// The grade the key names, halves included: 9.5 for "cgc9_5". nil for a malformed key.
    var grade: Double? {
        let rest = key.drop { $0.isLetter }
        let parts = rest.split(separator: "_", omittingEmptySubsequences: false)
        guard let whole = parts.first.flatMap({ Int($0) }), (1...10).contains(whole) else { return nil }
        if parts.count == 1 { return Double(whole) }
        guard parts.count == 2, parts[1] == "5", whole < 10 else { return nil }
        return Double(whole) + 0.5
    }

    var tier: SlabTier? { SlabTier(rawValue: label) }

    /// PPT's key for a company and grade: "cgc9_5", "tag10".
    static func key(_ company: GradingCompany, _ grade: Double) -> String {
        let whole = Int(grade)
        return company.rawValue + String(whole) + (grade - Double(whole) >= 0.5 ? "_5" : "")
    }

    /// Whether the last sale is old enough to say so ("last sale Mar 2025"): over 90 days before
    /// `now`. False when the date is unknown.
    func lastSaleIsOld(now: Date = Date()) -> Bool {
        guard let d = lastSaleDate else { return false }
        return now.timeIntervalSince(d) > 90 * 86_400
    }

    var lastSaleDate: Date? {
        guard let lastSale else { return nil }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: lastSale)
    }

    /// "last sale Mar 2025".
    var lastSaleText: String? {
        lastSaleDate.map { "last sale " + $0.formatted(.dateTime.month(.abbreviated).year()) }
    }
}

/// A grader's own tier of a 10, as `graded_price.label` spells it.
enum SlabTier: String, CaseIterable {
    case pristine, gemMint, perfect, blackLabel

    var label: String {
        switch self {
        case .pristine: return "Pristine"
        case .gemMint: return "Gem Mint"
        case .perfect: return "Perfect"
        case .blackLabel: return "Black Label"
        }
    }

    /// The premium tiers: a 10 above the grader's ordinary 10. Gem Mint is the ordinary 10's name.
    var isPremium: Bool { self != .gemMint }

    /// The tier a slab's own words name ("Pristine 10 · 994", "BGS 10 Black Label").
    static func named(in text: String) -> SlabTier? {
        let t = text.lowercased()
        if t.contains("black label") { return .blackLabel }
        if t.contains("perfect") { return .perfect }
        if t.contains("pristine") { return .pristine }
        if t.contains("gem mint") || t.contains("gem-mint") { return .gemMint }
        return nil
    }
}

/// The price a slab is valued at, and why.
struct SlabValuation: Equatable {
    let price: SlabPrice
    let company: GradingCompany
    /// The slab's own grade ("9.5", "10").
    let grade: Double
    /// The premium tier the slab is, when it borrows the company's ordinary 10 because that tier
    /// has no price of its own (Tomas's call, 2026-12-26). nil when the price is the slab's own.
    let standInFor: SlabTier?

    var gradeText: String { SlabValuation.gradeText(grade) }

    /// "CGC 9.5 price", or "CGC 10 price, no Pristine sales yet" for a stand-in.
    var source: String {
        let base = "\(company.label) \(gradeText)\(price.tier.map { $0 == .gemMint ? " Gem Mint" : " " + $0.label } ?? "") price"
        guard let tier = standInFor else { return base }
        return "\(base), no \(tier.label) sales yet"
    }

    static func gradeText(_ grade: Double) -> String {
        grade == grade.rounded() ? String(Int(grade)) : String(format: "%.1f", grade)
    }
}

extension PriceRecord {
    /// The slab rows for one company and grade.
    func slabRows(_ company: GradingCompany, _ grade: Double) -> [SlabPrice] {
        let key = SlabPrice.key(company, grade)
        return slabs.filter { $0.key == key }
    }
}

extension CollectionEntry {
    /// The grade this slab is: the number in `gradeLabel` when it names one within half a grade of
    /// `grade` ("9.5"), else `grade`. nil for a raw copy.
    var slabGrade: Double? {
        guard let whole = gradeValue?.numeric else { return nil }
        if let label = gradeLabel {
            for n in Self.numbers(in: label) where abs(n - Double(whole)) <= 0.5 && (1...10).contains(n) {
                // Only whole and half grades exist; "9.4" is noise, not a grade.
                if (n * 2).rounded() == n * 2 { return n }
            }
        }
        return Double(whole)
    }

    private static func numbers(in text: String) -> [Double] {
        var out: [Double] = [], current = ""
        for ch in text + " " {
            if ch.isNumber || (ch == "." && !current.isEmpty && !current.contains(".")) {
                current.append(ch)
            } else {
                if let n = Double(current.hasSuffix(".") ? String(current.dropLast()) : current) { out.append(n) }
                current = ""
            }
        }
        return out
    }

    /// Whether this copy is the card's main printing — the one `graded_price` prices. A copy with
    /// no printing recorded, or a card the catalog doesn't label, counts as the main printing.
    func isMainPrinting(_ price: PriceRecord?) -> Bool {
        guard let variant = variantValue, let main = price?.rawPrinting else { return true }
        return variant.matches(printing: main)
    }

    /// The slab's price from `graded_price` (COPIES.md §3), or nil when it has none of its own:
    ///
    /// - Own company, exact grade, halves included; never another grade or company.
    /// - At 10, the tier its `gradeLabel` names ("Pristine", "Black Label", "Perfect", "Gem Mint");
    ///   a premium tier with no price uses the company's ordinary 10, marked (`standInFor`).
    /// - Main printing only.
    /// - "Other" has no prices. A whole PSA grade is `price_latest`'s and returns nil here, as does
    ///   a PSA half grade with no row: both price as PSA always has.
    func slabPrice(in price: PriceRecord?) -> SlabValuation? {
        guard languageValue == .en, let price, let company = graderValue, company != .other,
              let grade = slabGrade else { return nil }
        if company == .psa && grade == grade.rounded() { return nil }
        guard isMainPrinting(price) else { return nil }
        let rows = price.slabRows(company, grade)
        let whole = rows.first { $0.label.isEmpty }
        guard grade == 10, let tier = gradeLabel.flatMap(SlabTier.named(in:)) else {
            return whole.map { SlabValuation(price: $0, company: company, grade: grade, standInFor: nil) }
        }
        if let own = rows.first(where: { $0.tier == tier }) {
            return SlabValuation(price: own, company: company, grade: grade, standInFor: nil)
        }
        guard let whole else { return nil }
        return SlabValuation(price: whole, company: company, grade: grade,
                             standInFor: tier.isPremium ? tier : nil)
    }

    /// What prices this copy, in words, for the form's footer and the card page. nil for a raw copy.
    ///
    /// `psaWhole`: also describe a PSA slab on `price_latest`'s whole grades (the form says which
    /// price is used for every slab; other places only call out the exceptions).
    func slabPriceNote(_ price: PriceRecord?, psaWhole: Bool = false) -> String? {
        guard let company = graderValue, languageValue == .en else { return nil }
        if let v = slabPrice(in: price) { return "Valued at the \(v.source)." }
        if company == .psa {
            guard psaWhole, let g = gradeValue else { return nil }
            if price?.gradedOnly(g) != nil {
                return "Valued at the PSA \(g.numeric) price."
            }
            return "Valued at the raw market price: no PSA \(g.numeric) sales yet."
        }
        if company == .other { return "Valued as a raw Near Mint copy: there are no prices for other graders." }
        if !isMainPrinting(price) {
            return "Valued as a raw Near Mint copy: \(company.label) prices are for the card's main printing."
        }
        let grade = slabGrade.map(SlabValuation.gradeText) ?? ""
        return "Valued as a raw Near Mint copy: no \(company.label) \(grade) sales yet."
    }
}
