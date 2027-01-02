import Foundation

/// A binder's list on its own: a name, a page size, and which card goes in which pocket. It is
/// what travels when someone shares a binder and what an import produces (#196, "import someone
/// else's binder list").
///
/// It holds cards and positions only. Never which of them the owner has, what they paid, or where
/// the binder is.
struct BinderList: Equatable, Hashable {
    var name: String
    var shape: BinderShape
    var color: Int? = nil
    var plan: PocketPlan

    static func == (a: BinderList, b: BinderList) -> Bool {
        a.name == b.name && a.shape == b.shape && a.color == b.color && a.plan == b.plan
    }
    func hash(into hasher: inout Hasher) { hasher.combine(name); hasher.combine(plan.slots) }

    /// Long enough for any real binder's label, short enough that a stranger's link can't fill the
    /// screen with one.
    static let maxNameLength = 60

    static func cleanName(_ s: String?) -> String {
        let one = (s ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(one.prefix(maxNameLength))
    }

    /// The new binder this list becomes. Only in the app until the owner says otherwise.
    func place(id: String = UUID().uuidString, sortOrder: Int, now: Date = Date()) -> Place {
        Place(id: id, name: name.isEmpty ? "New binder" : name, kind: .binder, shape: shape,
              sortOrder: sortOrder, createdAt: now, plan: plan,
              cover: color.map { BinderCover(color: $0) }, digital: true)
    }
}

// MARK: - As a shared link (ShareList / LiveShare, kind "binder")

extension BinderList {
    init(binder: Place, entries: [CollectionEntry]) {
        self.init(name: Self.cleanName(binder.name), shape: binder.shape ?? .default,
                  color: binder.cover?.color, plan: BinderPages.list(binder, entries: entries))
    }

    /// Names, set names and art paths ride along so the web page can draw the binder for someone
    /// without the app.
    func payload(cards: [String: CardRecord], setNames: [String: String],
                 art: (CardRecord) -> String?) -> ShareList.Payload {
        let items = plan.slots.enumerated().compactMap { index, slot -> ShareList.Item? in
            guard let slot else { return nil }
            let card = cards[slot.cardId]
            let path = card.flatMap(art)
            var item = ShareList.Item(c: slot.cardId, n: card?.name, s: card.flatMap { setNames[$0.setId] })
            item.u = card?.number
            item.v = slot.variant.flatMap(CardVariant.init(rawValue:))?.label
            item.f = slot.variant
            item.a = path
            item.x = path == nil ? card?.tcgplayerId : nil
            item.o = index
            return item
        }
        return ShareList.Payload(k: .binder, i: items,
                                 b: .init(n: name, r: shape.rows, c: shape.cols, h: color))
    }

    /// nil when the payload isn't a binder. Everything in it was written by a stranger, so sizes
    /// are clamped and a position outside any real binder is dropped, not obeyed.
    init?(payload: ShareList.Payload) {
        guard payload.k == .binder, let info = payload.b else { return nil }
        var plan = PocketPlan()
        for item in payload.i {
            guard let index = item.o, index >= 0, index < PocketPlan.maxPockets, plan[index] == nil else { continue }
            plan.place(PlannedCard(cardId: item.c, variant: item.f), at: index)
        }
        self.init(name: Self.cleanName(info.n), shape: BinderShape(rows: info.r, cols: info.c),
                  color: info.h, plan: plan)
    }
}

// MARK: - As a file or pasted text

enum BinderListText {
    static let header = ["binder", "rows", "columns", "page", "pocket", "card_id", "name",
                         "set_name", "number", "printing"]

    static func csv(_ list: BinderList, cards: [String: CardRecord], setNames: [String: String]) -> Data {
        let per = list.shape.pocketsPerPage
        let rows = list.plan.slots.enumerated().compactMap { index, slot -> [String]? in
            guard let slot else { return nil }
            let card = cards[slot.cardId]
            return [list.name, "\(list.shape.rows)", "\(list.shape.cols)", "\(index / per + 1)", "\(index % per + 1)",
                    slot.cardId, card?.name ?? "", card.flatMap { setNames[$0.setId] } ?? "",
                    card?.number ?? "", slot.variant ?? ""]
        }
        return CollectionCSV.data([header] + rows)
    }

    struct Result: Equatable {
        var list: BinderList
        /// Lines no catalog card could be found for, as they were written.
        var unmatched: [String] = []
    }

    /// Reads a binder list someone sent, or any list of cards:
    /// 1. The Tin's own binder file: every card goes back in the pocket it came from.
    /// 2. A spreadsheet with a header row naming a card id, or a name with a set or number
    ///    (exports from The Tin, Collectr, TCGplayer and TCG Collector included).
    /// 3. Plain lines: "Charizard, Base Set, 4/102", or a card id by itself.
    /// 2 and 3 go into pockets in the order they're written.
    static func read(_ text: String, matcher: CardMatcher) -> Result {
        // A list copied out of a spreadsheet is tab-separated.
        let tabbed = text.contains("\t")
        var records = CSVRecordIterator(tabbed ? text.replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "\t", with: ",") : text)
        var result = Result(list: BinderList(name: "", shape: .default, plan: PocketPlan()))
        guard let first = records.next() else { return result }

        let head = HeaderIndex(first)
        let columns = Columns(head)
        var ordered: [PlannedCard?] = []
        var positioned: [(page: Int, pocket: Int, card: PlannedCard)] = []

        func add(_ row: ImportedRow, printing: String?, at spot: (page: Int, pocket: Int)?, line: [String]) {
            guard case .matched(let card) = matcher.match(row) else {
                result.unmatched.append(line.map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                return
            }
            let planned = PlannedCard(cardId: card.id, variant: printing)
            if let spot { positioned.append((spot.page, spot.pocket, planned)) } else { ordered.append(planned) }
        }

        var count = 0
        func take(_ fields: [String]) {
            count += 1
            guard count <= PocketPlan.maxPockets else { return }
            guard let columns else {
                if let row = loose(fields, matcher: matcher) { add(row, printing: nil, at: nil, line: fields) }
                return
            }
            var row = ImportedRow()
            row.cardId = columns.id.flatMap { head.value($0, in: fields) }
            row.cardName = columns.name.flatMap { head.value($0, in: fields) }
            row.setName = columns.set.flatMap { head.value($0, in: fields) }
            row.number = columns.number.flatMap { head.value($0, in: fields) }
            guard row.cardId != nil || row.cardName != nil || row.number != nil else { return }
            // Our own file writes the exact printing; anyone else's word for one goes through the
            // four finishes, as a card import does.
            let printing = columns.printing.flatMap { head.value($0, in: fields) }
            let variant = columns.isBinderFile ? printing : CSVField.variant(printing)
            var spot: (Int, Int)?
            if columns.isBinderFile {
                if let r = head.value("rows", in: fields).flatMap(Int.init),
                   let c = head.value("columns", in: fields).flatMap(Int.init) {
                    result.list.shape = BinderShape(rows: r, cols: c)
                }
                if result.list.name.isEmpty { result.list.name = BinderList.cleanName(head.value("binder", in: fields)) }
                if let page = head.value("page", in: fields).flatMap(Int.init),
                   let pocket = head.value("pocket", in: fields).flatMap(Int.init) { spot = (page, pocket) }
            }
            add(row, printing: variant, at: spot, line: fields)
        }

        if columns == nil { take(first) }
        while let fields = records.next() { take(fields) }

        let per = result.list.shape.pocketsPerPage
        for p in positioned {
            guard (1...PocketPlan.maxPockets).contains(p.page), (1...per).contains(p.pocket) else { ordered.append(p.card); continue }
            let index = (p.page - 1) * per + p.pocket - 1
            if index < PocketPlan.maxPockets, result.list.plan[index] == nil {
                result.list.plan.place(p.card, at: index)
            } else {
                ordered.append(p.card)
            }
        }
        result.list.plan.append(ordered)
        return result
    }

    /// Which columns a header row names. nil when the first row isn't a header.
    private struct Columns {
        var id: String?, name: String?, set: String?, number: String?, printing: String?
        var isBinderFile: Bool

        init?(_ h: HeaderIndex) {
            // Exact names only: `HeaderIndex` also answers to a prefix, and "Name" must not be
            // found in a first line that is really a card.
            let have = Set(h.headers.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} ")) })
            func first(_ options: [String]) -> String? { options.first { have.contains($0) } }
            id = first(["card_id", "card id"])
            name = first(["name", "card name", "product name", "card", "pokemon", "pokémon"])
            set = first(["set_name", "set name", "set", "expansion"])
            number = first(["number", "card number", "no.", "#"])
            printing = first(["printing", "variant", "variance", "finish"])
            isBinderFile = have.contains("card_id") && have.contains("page") && have.contains("pocket")
            guard id != nil || (name != nil && (set != nil || number != nil)) || (set != nil && number != nil) else { return nil }
        }
    }

    /// One line with no header: a card id, or the card's name, set and number in any order.
    private static func loose(_ fields: [String], matcher: CardMatcher) -> ImportedRow? {
        let parts = fields.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return ImportedRow(cardId: parts[0]) }
        var row = ImportedRow()
        for part in parts {
            if row.setName == nil, matcher.knowsSet(named: part) { row.setName = part }
            else if row.number == nil, looksLikeNumber(part) { row.number = part.hasPrefix("#") ? String(part.dropFirst()) : part }
            else if row.cardName == nil { row.cardName = part }
        }
        return row
    }

    /// "4", "#4", "4/102", "TG20", "SWSH123": digits, at most a short prefix or suffix, no spaces.
    static func looksLikeNumber(_ s: String) -> Bool {
        let body = s.hasPrefix("#") ? String(s.dropFirst()) : s
        let main = body.split(separator: "/").first.map(String.init) ?? ""
        return !main.isEmpty && main.count <= 8 && main.contains(where: \.isNumber)
            && main.allSatisfy { $0.isLetter || $0.isNumber }
    }
}
