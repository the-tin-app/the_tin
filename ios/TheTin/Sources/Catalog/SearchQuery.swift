import Foundation

enum HPFilter: Equatable {
    case exact(Int)
    case range(min: Int?, max: Int?)

    func matches(_ hp: Int?) -> Bool {
        guard let hp else { return false }
        switch self {
        case .exact(let v): return hp == v
        case .range(let min, let max):
            if let min, hp < min { return false }
            if let max, hp > max { return false }
            return true
        }
    }
}

/// A card's printed number, e.g. "58/112" → local "58", total 112 (the set's printed count).
struct CardNumberFilter: Equatable {
    let local: String
    let total: Int?
}

struct SearchQuery: Equatable {
    var nameTokens: [String] = []
    var hp: HPFilter? = nil
    var textPhrase: String? = nil
    var number: CardNumberFilter? = nil
    /// A bare alphanumeric token containing a digit ("25", "025", "swsh123"), normalized —
    /// it stays a name token AND additionally matches the card-number column, so promos with
    /// numerator-only numbers surface without stealing name search. Never set without a
    /// name token, so it doesn't participate in `isEmpty`.
    var numberCandidate: String? = nil

    var isEmpty: Bool { nameTokens.isEmpty && hp == nil && textPhrase == nil && number == nil }

    /// Mirror of the pipeline's normalizeNumber: numerator only, uppercased, leading zeros
    /// stripped ("025/198" → "25", "#tg20" → "TG20"). All-zero input normalizes to "" — the
    /// SQL side (LTRIM) does the same, so the comparison stays consistent.
    static func normalizeNumber(_ s: String) -> String {
        var t = s.uppercased()
        if t.hasPrefix("#") { t.removeFirst() }
        if let slash = t.firstIndex(of: "/") { t = String(t[..<slash]) }
        return String(t.drop(while: { $0 == "0" }))
    }

    static func parse(_ raw: String) -> SearchQuery {
        var query = SearchQuery()
        var rest = raw

        if let match = rest.range(of: "\"[^\"]+\"", options: .regularExpression) {
            let phrase = rest[match].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .trimmingCharacters(in: .whitespaces)
            if !phrase.isEmpty { query.textPhrase = phrase }
            rest.removeSubrange(match)
        }
        rest = rest.replacingOccurrences(of: "\"", with: " ")

        for token in rest.split(whereSeparator: \.isWhitespace) {
            let t = String(token)
            if t.lowercased().hasPrefix("hp:"), let filter = Self.parseHP(String(t.dropFirst(3))) {
                query.hp = filter
            } else if let number = Self.parseNumber(t) {
                query.number = number
            } else {
                query.nameTokens.append(t)
                if query.numberCandidate == nil, t.contains(where: \.isNumber),
                   t.allSatisfy({ $0.isLetter || $0.isNumber }) {
                    query.numberCandidate = Self.normalizeNumber(t)
                }
            }
        }
        return query
    }

    /// "58/112" (numerator/denominator, the printed convention) or "#58" / "#TG20" (numerator
    /// only, letters allowed for promo numbers). Bare digits ("58") are left as a name token —
    /// too ambiguous with HP or card names — but become `numberCandidate` above. `local` is
    /// stored normalized (uppercase, zero-stripped); the search side normalizes the column the
    /// same way, so "008", "8", and "#08" all match a card numbered "008".
    private static func parseNumber(_ value: String) -> CardNumberFilter? {
        if value.hasPrefix("#") {
            let body = value.dropFirst()
            guard !body.isEmpty, body.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            return CardNumberFilter(local: normalizeNumber(String(body)), total: nil)
        }
        guard let slash = value.firstIndex(of: "/") else { return nil }
        let localStr = value[..<slash]
        let totalStr = value[value.index(after: slash)...]
        // Letters then digits on both sides: "58/112", "TG12/TG30", "SV001/SV122", "GG44/GG70".
        func isNumber(_ s: Substring) -> Bool {
            let digits = s.drop(while: \.isLetter)
            return !digits.isEmpty && digits.allSatisfy(\.isNumber)
        }
        guard isNumber(localStr), isNumber(totalStr) else { return nil }
        // "TG30" counts the gallery, not the set its cards are filed in, so it can't narrow by the
        // set's total the way "112" does. The letters on the number already say which cards.
        return CardNumberFilter(local: normalizeNumber(String(localStr)), total: Int(totalStr))
    }

    /// "Charizard 4", "4 charizard", "umbreon swsh123": a name and the number beside it. Each way
    /// to read the words as one number and the rest a name; empty unless there are two or more.
    var namedNumbers: [(names: [String], number: String)] {
        guard nameTokens.count > 1 else { return [] }
        return nameTokens.indices.compactMap { i in
            let t = nameTokens[i]
            guard t.contains(where: \.isNumber), t.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            var names = nameTokens
            names.remove(at: i)
            return (names, Self.normalizeNumber(t))
        }
    }

    private static func parseHP(_ value: String) -> HPFilter? {
        // Check for a range separator first: Int("-200") would otherwise parse as
        // the exact value -200 instead of the range "min nil, max 200".
        if let dash = value.firstIndex(of: "-") {
            let loStr = value[..<dash]
            let hiStr = value[value.index(after: dash)...]
            let loEmpty = loStr.isEmpty
            let hiEmpty = hiStr.isEmpty
            let lo = loEmpty ? nil : Int(loStr)
            let hi = hiEmpty ? nil : Int(hiStr)
            guard (lo != nil || loEmpty), (hi != nil || hiEmpty), lo != nil || hi != nil else { return nil }
            return .range(min: lo, max: hi)
        }
        if let exact = Int(value) { return .exact(exact) }
        return nil
    }
}
