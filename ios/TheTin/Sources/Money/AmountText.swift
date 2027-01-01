import Foundation

/// A typed amount, as text: what a price field shows, and what it reads back.
///
/// The two halves live together because they have to agree. A form used to fill its field with
/// `String(12.99)`, which is always "12.99", and read it back in the phone's own language. In
/// German, French, Italian, Spanish or Portuguese a dot groups thousands, so opening a card and
/// tapping Save turned 12.99 into 1,299.
enum AmountText {
    /// A saved amount as the person would type it: "12,99" on a German phone, "12.99" on an
    /// American one, "40" for a whole number. Never grouped, so it can't be misread.
    static func field(_ amount: Double?, locale: Locale = .current) -> String {
        guard let amount else { return "" }
        let whole = amount == amount.rounded()
        return amount.formatted(.number.grouping(.never)
            .precision(.fractionLength(whole ? 0...0 : 2...2)).locale(locale))
    }

    /// What was typed, in the phone's own language: "1,234.56" in English, "1.234,56" in German.
    ///
    /// A single dot or comma that isn't this language's decimal mark still means decimals unless
    /// exactly three digits follow it, the only place a thousands mark can go: "12.99" pasted on a
    /// German phone is 12.99, and "1.234" there is 1234.
    static func parse(_ text: String, locale: Locale = .current) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let decimal = locale.decimalSeparator ?? "."
        for mark in [".", ","] where mark != decimal && !t.contains(decimal) {
            let parts = t.components(separatedBy: mark)
            if parts.count == 2, parts[1].count != 3, let v = Double(parts.joined(separator: ".")) { return v }
        }
        return (try? Double(t, format: .number.locale(locale)))
            ?? Double(t.replacingOccurrences(of: ",", with: "."))
    }

    /// The amount to save from a field that was filled with `saved`. Untouched text gives back the
    /// saved number itself: the field shows cents, and a card's share of a box can be finer.
    static func parse(_ text: String, saved: Double?, locale: Locale = .current) -> Double? {
        if let saved, text == field(saved, locale: locale) { return saved }
        return parse(text, locale: locale)
    }
}
