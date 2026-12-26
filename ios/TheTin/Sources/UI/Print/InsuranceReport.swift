import Foundation

/// Cover/appendix numbers for the insurance report. Pure aggregation over GroupStats — the
/// report never invents a price the app wouldn't show.
struct ReportTotals: Equatable {
    let totalValue: Double
    let pricedCards: Int     // cover coverage note: "Valued: X of Y cards" (Σ qty, exact-priced)
    let totalEntries: Int
    let totalCards: Int      // Σ qty
    let costBasis: Double    // Σ pricePaid (pricePaid is the entry TOTAL — spec-locked)
    /// The total the report prints, in the display currency, copies in every language included
    /// (`GroupStats.totalMoney`). `totalValue` stays the English dollar total it always was.
    var value: Money = .zero
    /// Cards (Σ qty) in a language other than English, valued at Cardmarket's price for every
    /// language of the card. The cover says how many (the table marks them "†").
    var otherLanguageCards: Int = 0
    /// What you paid, each amount in the currency it was typed in, shown in the display currency.
    var basis: Money = .zero
    /// The rate behind any converted amount, for the cover's note.
    var rate: ExchangeRate? = nil
    var display: Currency = .usd
    /// The context every page of the report prints with.
    var ctx: MoneyContext { MoneyContext(display: display, rate: rate) }
}

/// One appendix line: a divider's card count and value.
struct DividerSubtotal: Identifiable, Equatable {
    let id: String           // group id; "" = ungrouped ("No divider")
    let name: String
    let cards: Int           // Σ qty
    let value: Double
    /// `value` in the display currency, every language included.
    var money: Money = .zero
}

/// One sealed line in the report. Sealed has no condition, grade or printing to put in a `detail`
/// column and no divider to subtotal it under, so it gets its own row shape rather than a
/// `ReportRow` with four permanently-empty cells.
struct SealedReportRow: Identifiable, Equatable {
    let id: String              // sealed entry id
    let name: String            // product name, or a readable stand-in when the catalog lost it
    let productType: String     // "Booster Box", "Elite Trainer Box" — "" when unknown
    let qty: Int
    let acquiredAt: Date?
    let acquiredFrom: String?
    let pricePaid: Double?
    let currentValue: Double?   // market × qty; nil when this catalog can't price it
    /// The currency `pricePaid` was typed in.
    var paidCurrency: Currency = .usd
}

enum InsuranceReport {
    /// Sealed lines, most valuable first (unpriced last), sold boxes excluded — an insurance
    /// inventory lists what you HOLD.
    ///
    /// A product the catalog no longer carries still prints, named by its id: you own the box
    /// whether or not the price feed still lists it, and an inventory that drops rows it can't
    /// price is exactly the wrong failure for this document.
    static func sealedRows(_ sealed: [SealedEntry],
                           products: [Int: SealedProduct]) -> [SealedReportRow] {
        sealed.filter { !$0.isSold }.map { entry in
            let p = products[entry.productId]
            return SealedReportRow(
                id: entry.id,
                name: p?.name ?? "Sealed product \(entry.productId)",
                productType: p?.productType ?? "",
                qty: entry.qty,
                acquiredAt: entry.acquiredAt, acquiredFrom: entry.acquiredFrom,
                pricePaid: entry.pricePaid,
                currentValue: p?.marketUsd.map { $0 * Double(entry.qty) },
                paidCurrency: entry.currencyValue)
        }
        .sorted { ($0.currentValue ?? -1) > ($1.currentValue ?? -1) }
    }

    static func totals(entries: [CollectionEntry], prices: [String: PriceRecord],
                       variantsByCard: [String: [VariantPrice]],
                       conditionsByCard: [String: [ConditionPrice]],
                       matrixByCard: [String: [MatrixPrice]] = [:],
                       gradedByPrintingByCard: [String: [GradedPrintingPrice]] = [:],
                       ctx: MoneyContext = .dollars) -> ReportTotals {
        let v = GroupStats.totalValue(entries: entries, prices: prices,
                                      variantsByCard: variantsByCard,
                                      conditionsByCard: conditionsByCard,
                                      matrixByCard: matrixByCard,
                                      gradedByPrintingByCard: gradedByPrintingByCard)
        let m = GroupStats.totalMoney(entries: entries, prices: prices,
                                      variantsByCard: variantsByCard,
                                      conditionsByCard: conditionsByCard,
                                      matrixByCard: matrixByCard,
                                      gradedByPrintingByCard: gradedByPrintingByCard, ctx: ctx)
        let basis = entries.compactMap { e in ctx.typed(e.pricePaid, e.currencyValue) }.sum()
        return ReportTotals(totalValue: v.total, pricedCards: m.pricedCards,
                            totalEntries: entries.count, totalCards: v.totalCards,
                            costBasis: entries.filter { $0.currencyValue == .usd }
                                .compactMap(\.pricePaid).reduce(0, +),
                            value: m.total, otherLanguageCards: entries.otherLanguageCardCount,
                            basis: basis.isEmpty ? Money(0, ctx.display) : basis,
                            rate: ctx.rate, display: ctx.display)
    }

    /// Per-divider subtotals in tin order; ungrouped cards last as "No divider". Empty dividers
    /// are skipped — nothing to insure.
    static func subtotals(entries: [CollectionEntry], groups: [CardGroup],
                          prices: [String: PriceRecord],
                          variantsByCard: [String: [VariantPrice]],
                          conditionsByCard: [String: [ConditionPrice]],
                          matrixByCard: [String: [MatrixPrice]] = [:],
                          gradedByPrintingByCard: [String: [GradedPrintingPrice]] = [:],
                          ctx: MoneyContext = .dollars) -> [DividerSubtotal] {
        var buckets = [(id: String, name: String)]()
        buckets.append(contentsOf: groups.map { ($0.id, $0.name) })
        buckets.append(("", "No divider"))
        return buckets.compactMap { id, name in
            let inGroup = entries.filter { $0.groupId == id }
            guard !inGroup.isEmpty else { return nil }
            let v = GroupStats.totalValue(entries: inGroup, prices: prices,
                                          variantsByCard: variantsByCard,
                                          conditionsByCard: conditionsByCard,
                                          matrixByCard: matrixByCard,
                                          gradedByPrintingByCard: gradedByPrintingByCard)
            let m = GroupStats.totalMoney(entries: inGroup, prices: prices,
                                          variantsByCard: variantsByCard,
                                          conditionsByCard: conditionsByCard,
                                          matrixByCard: matrixByCard,
                                          gradedByPrintingByCard: gradedByPrintingByCard, ctx: ctx)
            return DividerSubtotal(id: id, name: name, cards: inGroup.cardCount, value: v.total,
                                   money: m.total)
        }
    }
}

/// One inventory-table row — everything the report prints for a collection entry. Missing
/// provenance stays nil and prints blank (honest gaps); missing prices print "—".
struct ReportRow: Identifiable, Equatable {
    let id: String            // entry id
    let card: CardRecord?     // nil when the catalog no longer resolves the id (row still prints)
    let name: String          // card name, or the raw card id when unresolved
    let setLine: String       // "Evolving Skies · #215"; "" when unresolved
    let detail: String        // "Holo · LP · PSA 9" — printing/condition/grade, only what's set
    let qty: Int
    let acquiredAt: Date?
    let acquiredFrom: String?
    let pricePaid: Double?    // entry total (spec-locked)
    let currentValue: Double? // entry total — GroupStats.entryValue, qty-inclusive
    /// A non-English copy's value instead: Cardmarket euros, all languages (`GroupStats.euroValue`).
    var euroValue: Double? = nil
    /// The value the report prints, in the display currency (`GroupStats.entryMoney`).
    var value: Money? = nil
    /// What was paid, in the currency it was typed in, shown in the display currency.
    var paid: Money? = nil
    /// The user's own photographs of this copy; nil or empty = nothing to exhibit.
    ///
    /// `var … = nil` rather than `let`: a synthesized memberwise init only gives a parameter a
    /// default when the property has one, and only `var` properties can. That default is what
    /// keeps every existing `ReportRow(...)` call site in the tests compiling.
    var photos: EntryPhotos? = nil
}

extension InsuranceReport {
    /// All entries → table rows, current-value descending (unpriced last).
    static func rows(entries: [CollectionEntry], cards: [String: CardRecord],
                     setNames: [String: String], prices: [String: PriceRecord],
                     variantsByCard: [String: [VariantPrice]],
                     conditionsByCard: [String: [ConditionPrice]],
                     matrixByCard: [String: [MatrixPrice]] = [:],
                     gradedByPrintingByCard: [String: [GradedPrintingPrice]] = [:],
                     ctx: MoneyContext = .dollars) -> [ReportRow] {
        let sorted = GroupStats.sortedByValueDescending(entries: entries, prices: prices,
                                                        variantsByCard: variantsByCard,
                                                        conditionsByCard: conditionsByCard,
                                                        matrixByCard: matrixByCard,
                                                        gradedByPrintingByCard: gradedByPrintingByCard)
        return sorted.map { entry in
            let card = cards[entry.cardId]
            let detail = [entry.languageValue == .en ? nil : entry.languageValue.label,
                          entry.variantValue?.label, entry.condition, entry.gradeValue?.label]
                .compactMap { $0 }.joined(separator: " · ")
            return ReportRow(
                id: entry.id, card: card,
                name: card?.name ?? entry.cardId,
                setLine: card.map { "\(setNames[$0.setId] ?? $0.setId) · #\($0.number)" } ?? "",
                detail: detail, qty: entry.qty,
                acquiredAt: entry.acquiredAt, acquiredFrom: entry.acquiredFrom,
                pricePaid: entry.pricePaid,
                currentValue: GroupStats.entryValue(entry, price: prices[entry.cardId],
                                                    variants: variantsByCard[entry.cardId] ?? [],
                                                    conditions: conditionsByCard[entry.cardId] ?? [],
                                                    matrix: matrixByCard[entry.cardId] ?? [],
                                                    gradedByPrinting: gradedByPrintingByCard[entry.cardId] ?? []),
                euroValue: GroupStats.euroValue(entry, price: prices[entry.cardId]),
                value: GroupStats.entryMoney(entry, price: prices[entry.cardId],
                                             variants: variantsByCard[entry.cardId] ?? [],
                                             conditions: conditionsByCard[entry.cardId] ?? [],
                                             matrix: matrixByCard[entry.cardId] ?? [],
                                             gradedByPrinting: gradedByPrintingByCard[entry.cardId] ?? [],
                                             ctx: ctx),
                paid: ctx.typed(entry.pricePaid, entry.currencyValue),
                photos: entry.photos)
        }
    }
}

extension ReportRow {
    /// The value column, in the display currency: "≈" when converted, "—" when unknown. A copy in
    /// another language carries "†" — Cardmarket's price covers every language of the card — which
    /// the cover explains (`ReportCoverBody`).
    func valueText(_ display: Currency) -> String {
        if let value {
            let text = MoneyFormat.text(value, display: display)
            return euroValue != nil ? text + "†" : text
        }
        if let currentValue { return MoneyFormat.plain(currentValue, .usd) }
        if let euroValue { return MoneyFormat.plain(euroValue, .eur) + "†" }
        return "—"
    }
}

extension SealedReportRow {
    func value(_ ctx: MoneyContext) -> Money? { ctx.usd(currentValue) }
    func paid(_ ctx: MoneyContext) -> Money? { ctx.typed(pricePaid, paidCurrency) }
}
