import Foundation

/// The owner's own words on a copy: "OG collection", "Gift from Dad", "Sell first". A copy can
/// carry several, and a tag never moves a card, so one tin can be read many ways without filing
/// anything behind another divider.
///
/// There is no list of tags anywhere. A tag exists because a copy carries it, so backup, sync and
/// CSV carry tags with no plumbing of their own, and removing one from its last card removes it.
///
/// Private, like a copy's story: never on a published record (`CopyRecord`), a shared list or tin
/// (`ShareItems`), or a printed label.
struct CardTags: Hashable {
    /// Clean, unique ignoring case, in A to Z order, when made by `make`. Kept exactly as read when
    /// decoded, so a sync between two builds can't rewrite each other's order forever.
    let names: [String]

    static let maxLength = 40

    private init(names: [String]) { self.names = names }

    /// nil when nothing usable is left, so an untagged copy stays byte-identical to one written
    /// before tags existed.
    ///
    /// `known` is the spellings already in the tin: typing "og collection" when "OG collection"
    /// exists puts the card with the others instead of starting a second tag that looks the same.
    static func make(_ raw: [String], known: [String] = []) -> CardTags? {
        let spelling = Dictionary(known.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let names = raw.compactMap(clean).filter { seen.insert(key($0)).inserted }
            .map { spelling[key($0)] ?? $0 }
        return names.isEmpty ? nil : CardTags(names: names.sorted { (key($0), $0) < (key($1), $1) })
    }

    /// One tag as it is stored: single spaces, no line breaks, at most `maxLength` characters.
    /// ";" becomes "," because the CSV column separates tags with it. nil when nothing is left.
    static func clean(_ raw: String) -> String? {
        func tidy(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let name = tidy(String(tidy(raw.replacingOccurrences(of: ";", with: ",")).prefix(maxLength)))
        return name.isEmpty ? nil : name
    }

    /// Two spellings with the same key are the same tag.
    static func key(_ name: String) -> String { name.lowercased() }

    var keys: Set<String> { Set(names.map(Self.key)) }

    /// Every tag these copies carry, A to Z, one spelling each: the commonest, where an import or
    /// another device brought in a second.
    static func used(in entries: [CollectionEntry]) -> [String] {
        var counts: [String: [String: Int]] = [:]
        for entry in entries {
            for name in entry.tagNames { counts[key(name), default: [:]][name, default: 0] += 1 }
        }
        return counts.sorted { $0.key < $1.key }.compactMap { _, spellings in
            spellings.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key
        }
    }

    // MARK: CSV

    /// "OG collection; Sell first" for the CSV column.
    var csv: String { names.compactMap(Self.clean).joined(separator: "; ") }

    static func fromCSV(_ field: String?) -> CardTags? {
        make((field ?? "").split(separator: ";").map(String.init))
    }
}

extension CardTags: Codable {
    /// A plain JSON array of strings. Anything else (a shape a later build might use) reads as no
    /// tags instead of throwing: `LocalCollectionRepository` treats a file it can't decode as an
    /// empty tin, so one unreadable tag would otherwise cost every card. The same rule, for the
    /// same reason, as `WantPriority`'s decoder.
    init(from decoder: any Decoder) throws {
        names = (try? decoder.singleValueContainer().decode([String].self)) ?? []
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(names)
    }
}

extension CollectionEntry {
    var tagNames: [String] { tags?.names ?? [] }

    func hasTag(_ name: String) -> Bool {
        let key = CardTags.key(name)
        return tagNames.contains { CardTags.key($0) == key }
    }
}
