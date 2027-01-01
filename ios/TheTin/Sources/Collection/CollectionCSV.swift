import Foundation

/// RFC 4180 CSV writer + the two export surfaces (collection, wishlist). Pure — no I/O, no UI.
enum CollectionCSV {
    /// `for_trade` is appended last on purpose: `CollectionCSVImport` looks columns up BY NAME,
    /// so a new trailing column can't shift anything a third-party format reads positionally.
    // `sold_at`/`sold_for` are appended, never inserted: importers (ours and other people's)
    // read this by position as often as by name. `acquired_via` follows the same rule.
    // `tcgplayer_id` is appended last for the same reason as the columns before it, and carries
    // the sealed product id on sealed rows. It is blank on card rows: the catalog's own
    // tcgplayer_id for a card is derivable from card_id, so writing it there would be noise.
    static let header = ["card_id", "name", "set_id", "set_name", "number", "rarity", "qty",
                         "variant", "condition", "grade", "price_paid", "acquired_at",
                         "acquired_from", "added_at", "divider", "current_value", "value_as_of",
                         "for_trade", "sold_at", "sold_for", "acquired_via", "tcgplayer_id",
                         // Appended for the reason every column before them was: importers read
                         // this by position as often as by name. Two columns rather than one
                         // "55/45 L-R · 53/47 T-B" string, so a spreadsheet can sort on either
                         // axis without anyone parsing it back apart.
                         "centering_lr", "centering_tb",
                         // Appended for the same reason. A `CardLanguage` code ("de"); blank is
                         // English, as a missing field is everywhere else. current_value is blank
                         // for any other language: it is a dollar column, and only an English
                         // copy has a dollar price.
                         "language",
                         // Appended for the same reason. The price columns stay dollars: an
                         // amount typed in euros is converted at the saved exchange rate (blank
                         // with no rate), and these keep it exactly as typed, so our own round
                         // trip loses nothing. Blank for an amount typed in dollars.
                         "amounts_currency", "price_paid_typed", "sold_for_typed",
                         // Appended for the same reason. The owner's tags, separated by "; "
                         // (`CardTags` keeps ";" out of a tag). Blank on sealed rows.
                         "tags",
                         // Appended for the same reason. What `grade` can't say: whose scale it is
                         // on (a `GradingCompany` code, "psa" included), the grader's own words,
                         // the slab's cert number, and what grading cost. The fee follows the other
                         // amounts: dollars here, and as typed in the last column for a euro copy.
                         // Blank on sealed rows.
                         "grader", "grade_label", "cert_number", "grading_fee", "grading_fee_typed"]

    /// ISO 8601 with time, UTC — every exported date column uses this.
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// RFC 4180: quote a field containing comma, quote, or line break; double embedded quotes.
    static func field(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return s }
        return "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func write(_ rows: [[String]]) -> String {
        rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// UTF-8 BOM + CSV text — the BOM makes Excel open the file as UTF-8.
    static func data(_ rows: [[String]]) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(write(rows).utf8)
    }

    /// "the-tin-collection" → "the-tin-collection-2026-07-14" (UTC date — deterministic).
    /// Includes the `.csv` extension explicitly.
    ///
    /// `fileExporter(contentType: .commaSeparatedText, defaultFilename:)` is documented as
    /// appending the type's extension and does not — verified on device 2026-07-27, where the
    /// exported file arrived as `the-tin-collection-2026-07-27` with no extension. iOS then types
    /// it as `public.data` ("Kind: Data"), which means nothing will open it AND our own
    /// `fileImporter` greys it out, since `public.data` doesn't conform to
    /// `.commaSeparatedText`. The export was unusable without renaming it by hand.
    static func filename(_ base: String, on date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        return "\(base)-\(f.string(from: date)).csv"
    }

    private static func money(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
    /// A typed amount for a dollar column: as is when typed in dollars; converted at the rate when
    /// typed in euros; blank when there is no rate (never the euro number under a dollar heading).
    private static func dollars(_ v: Double?, _ currency: Currency, _ usdPerEur: Double?) -> String {
        guard let v else { return "" }
        guard currency == .eur else { return money(v) }
        return usdPerEur.map { money(v * $0) } ?? ""
    }
    /// The trailing columns: currency and the amounts as typed, for a euro-typed record only, then
    /// the tags, then what's on the slab and what grading cost.
    private static func trailing(_ currency: Currency, paid: Double?, sold: Double?, fee: Double? = nil,
                                 tags: CardTags? = nil, slab: [String] = ["", "", ""],
                                 usdPerEur: Double? = nil) -> [String] {
        let isTyped = currency == .eur && (paid != nil || sold != nil || fee != nil)
        let typed = isTyped ? ["EUR", money(paid), money(sold)] : ["", "", ""]
        return typed + [tags?.csv ?? ""] + slab
            + [dollars(fee, currency, usdPerEur), isTyped ? money(fee) : ""]
    }
    /// Grader, label and cert. A graded copy with no grader recorded is PSA's (`graderValue`), and
    /// the file says so, since whoever reads it can't know that rule.
    private static func slab(_ e: CollectionEntry) -> [String] {
        guard e.grade != nil else { return ["", "", ""] }
        return [e.grader ?? GradingCompany.psa.rawValue, e.gradeLabel ?? "", e.certNumber ?? ""]
    }
    /// "55/45" — the same rounding `Centering.summary` prints, so the file and the screen never
    /// disagree by a point.
    private static func pair(_ share: Double) -> String {
        let first = Int((share * 100).rounded())
        return "\(first)/\(100 - first)"
    }
    private static func date(_ d: Date?) -> String { d.map(iso.string(from:)) ?? "" }

    /// One row per entry. Catalog joins come in as prebuilt dictionaries (caller fetches once);
    /// current_value is GroupStats.entryValue — condition/grade/variant aware, the number the
    /// app shows. Unknown cards export with blank catalog columns rather than failing the file.
    static func export(entries: [CollectionEntry], groups: [CardGroup],
                       cards: [String: CardRecord], sets: [String: SetRecord],
                       prices: [String: PriceRecord],
                       variantsByCard: [String: [VariantPrice]] = [:],
                       conditionsByCard: [String: [ConditionPrice]] = [:],
                       matrixByCard: [String: [MatrixPrice]] = [:],
                       gradedByPrintingByCard: [String: [GradedPrintingPrice]] = [:],
                       sealed: [SealedEntry] = [],
                       sealedProducts: [Int: SealedProduct] = [:],
                       usdPerEur: Double? = nil) -> Data {
        let groupName = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.name) })
        let rows = entries.map { e -> [String] in
            let card = cards[e.cardId]
            let set = card.flatMap { sets[$0.setId] }
            let price = prices[e.cardId]
            let value = GroupStats.entryValue(e, price: price,
                                              variants: variantsByCard[e.cardId] ?? [],
                                              conditions: conditionsByCard[e.cardId] ?? [],
                                              matrix: matrixByCard[e.cardId] ?? [],
                                              gradedByPrinting: gradedByPrintingByCard[e.cardId] ?? [])
            let row: [String] = [
                    e.cardId, card?.name ?? "", card?.setId ?? "", set?.name ?? "",
                    card?.number ?? "", card?.rarity ?? "", String(e.qty),
                    e.variant ?? "", e.condition ?? "", e.grade ?? "",
                    dollars(e.pricePaid, e.currencyValue, usdPerEur), date(e.acquiredAt),
                    e.acquiredFrom ?? "", date(e.addedAt),
                    groupName[e.groupId] ?? "", money(value),
                    value == nil ? "" : (price?.asOf ?? ""),
                    e.isForTrade ? "true" : "",
                    date(e.soldAt), dollars(e.soldFor, e.currencyValue, usdPerEur), e.acquiredVia ?? "", "",
                    e.centering.map { pair($0.horizontal) } ?? "",
                    e.centering.map { pair($0.vertical) } ?? "",
                    e.languageValue.stored ?? ""]
            return row + trailing(e.currencyValue, paid: e.pricePaid, sold: e.soldFor, fee: e.gradingFeeUsd,
                                  tags: e.tags, slab: slab(e), usdPerEur: usdPerEur)
        }
        return data([header] + rows + sealedRows(sealed, products: sealedProducts, sets: sets,
                                                 usdPerEur: usdPerEur))
    }

    /// Sealed rows, appended after the cards.
    ///
    /// They carry an EMPTY `number` — precisely the shape `CollectionCSVImport` already reads as
    /// "this is a sealed product" for third-party files — plus `tcgplayer_id`, which is what makes
    /// OUR round trip exact rather than a name-matching guess. Third-party importers reading this
    /// by position see a row with no card number and no card id, which is the truth about it.
    ///
    /// A product the catalog no longer carries still exports: quantity and cost basis are the
    /// user's data, and dropping the row to avoid an empty name column would lose them.
    private static func sealedRows(_ sealed: [SealedEntry], products: [Int: SealedProduct],
                                   sets: [String: SetRecord], usdPerEur: Double?) -> [[String]] {
        sealed.map { s -> [String] in
            let p = products[s.productId]
            let setId = p?.setId ?? ""
            let value = p?.marketUsd.map { $0 * Double(s.qty) }
            let row: [String] = [
                    "", p?.name ?? "", setId, sets[setId]?.name ?? "", "", p?.productType ?? "",
                    String(s.qty), "", "", "",
                    dollars(s.pricePaid, s.currencyValue, usdPerEur), date(s.acquiredAt),
                    s.acquiredFrom ?? "", date(s.addedAt),
                    "", money(value), value == nil ? "" : (p?.asOf ?? ""),
                    "", date(s.soldAt), dollars(s.soldFor, s.currencyValue, usdPerEur), s.acquiredVia ?? "",
                    String(s.productId),
                    // A sealed box has no borders to centre, nor a language. Blank, but present:
                    // every row has to be the same width as the header or the file is malformed.
                    "", "", ""]
            return row + trailing(s.currencyValue, paid: s.pricePaid, sold: s.soldFor)
        }
    }

    static let wishlistHeader = ["card_id", "name", "set_id", "set_name", "number",
                                 "market_usd", "as_of", "priority", "target_usd", "notes",
                                 // Appended: a target typed in euros, as typed. target_usd holds
                                 // it converted at the saved rate, or blank with no rate.
                                 "target_eur"]

    /// Wishlist export: one row per wanted card, raw (ungraded) market price + wishlist metadata.
    static func exportWishlist(cards: [CardRecord], sets: [String: SetRecord],
                               prices: [String: PriceRecord],
                               entries: [String: WantEntry] = [:],
                               usdPerEur: Double? = nil) -> Data {
        let rows = cards.map { c -> [String] in
            let p = prices[c.id]
            let e = entries[c.id]
            return [c.id, c.name, c.setId, sets[c.setId]?.name ?? "", c.number,
                    money(p?.rawUsd), p?.rawUsd == nil ? "" : (p?.asOf ?? ""),
                    e.map { $0.priority.label } ?? "",
                    e.map { dollars($0.targetUsd, $0.currencyValue, usdPerEur) } ?? "", e?.notes ?? "",
                    e?.currencyValue == .eur ? money(e?.targetUsd) : ""]
        }
        return data([wishlistHeader] + rows)
    }
}
