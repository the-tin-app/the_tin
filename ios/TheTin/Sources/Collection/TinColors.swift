import Foundation

/// Which color a divider, binder, display case or deck box has when nobody picked one.
///
/// Within its kind, everything gets a color of its own (Tomas, 2027-01-01: "Dividers should not use
/// the same colors unless you set them that way, same for the others"). A picked color is saved and
/// never changes by itself, even when something else has it too. The rest is worked out from the
/// whole set, oldest first, so a new divider never changes the color of one you already know.
enum TinColors {
    /// The tones of `DividerPalette.colors`, in that order. Saved by index: add at the end only.
    static let names = ["Manila", "Sky", "Sage", "Clay", "Plum", "Sand", "Teal", "Rose",
                        "Apricot", "Denim", "Moss", "Cocoa"]

    /// The order free tones are handed out in: each as unlike the ones before it as the palette
    /// allows. Sand is last, it is the one most easily taken for its neighbor (Manila).
    private static let handedOut = [1, 8, 2, 7, 11, 10, 0, 6, 9, 4, 3, 5]

    /// The tone an id picks when it is free: the one everything had through 1.0.8, so most keep it.
    /// Out of the first eight for that reason, however many there are now. djb2, because Swift's
    /// Hasher is seeded per launch.
    static func own(_ id: String) -> Int {
        var h: UInt64 = 5381
        for b in id.utf8 { h = (h &* 33) &+ UInt64(b) }
        return Int(h % 8)
    }

    /// The best tone beside the ones in use, given in the order they came: `own` if nothing has it,
    /// else a free one. With every tone taken they go round again, the one seen longest ago first, so
    /// two that stand side by side don't match.
    static func choose(beside used: [Int], own: Int? = nil) -> Int {
        var uses = Array(repeating: 0, count: names.count)
        for i in used where uses.indices.contains(i) { uses[i] += 1 }
        let least = uses.min() ?? 0
        if least == 0 {
            if let own, uses.indices.contains(own), uses[own] == 0 { return own }
            return handedOut.first { uses[$0] == 0 } ?? 0
        }
        return handedOut.filter { uses[$0] == least }
            .min { (used.lastIndex(of: $0) ?? 0) < (used.lastIndex(of: $1) ?? 0) } ?? 0
    }

    /// `items` as they are shown: every one that can have a color has one.
    static func filled<T: Tinted>(_ items: [T]) -> [T] {
        var out = items
        for i in out.indices { if let t = out[i].tint, !names.indices.contains(t) { out[i].tint = nil } }
        for kind in Set(out.compactMap(\.tintKind)) {
            let mine = out.indices.filter { out[$0].tintKind == kind }
            var used = mine.compactMap { out[$0].tint }
            let open = mine.filter { out[$0].tint == nil }
                .sorted { (out[$0].createdAt, out[$0].id) < (out[$1].createdAt, out[$1].id) }
            for i in open {
                let tone = choose(beside: used, own: own(out[i].id))
                out[i].tint = tone
                used.append(tone)
            }
        }
        return out
    }

    /// What has to be saved with a change so that nothing else changes color with it. Deleting a
    /// divider frees its color, and picking one takes it: without this, the next one in line would
    /// move to another tone by itself. `shown` is the set as it looks now, `next` as it will be saved.
    static func keeping<T: Tinted>(_ shown: [T], in next: [T]) -> [T] {
        let now = Dictionary(shown.map { ($0.id, $0.tint) }, uniquingKeysWith: { a, _ in a })
        var next = next
        var kept: [T] = []
        while true {
            let after = filled(next)
            let moved = next.indices.filter { i in
                guard next[i].tint == nil, let tone = now[next[i].id] ?? nil else { return false }
                return after[i].tint != tone
            }
            guard !moved.isEmpty else { return kept }
            for i in moved {
                next[i].tint = now[next[i].id] ?? nil
                kept.append(next[i])
            }
        }
    }
}

/// Something with a color from the palette.
protocol Tinted {
    var id: String { get }
    var createdAt: Date { get }
    /// Index into the palette. nil = nobody picked one.
    var tint: Int? { get set }
    /// Colors differ within a kind. nil = has no color at all.
    var tintKind: String? { get }
}

extension CardGroup: Tinted {
    var tint: Int? {
        get { deck == nil ? color : deck?.color }
        set { if deck == nil { color = newValue } else { deck?.color = newValue } }
    }
    var tintKind: String? { isDeck ? "deck" : "divider" }
}

extension Place: Tinted {
    var tint: Int? {
        get { cover?.color }
        set {
            var c = cover ?? BinderCover()
            c.color = newValue
            cover = c.isEmpty ? nil : c
        }
    }
    var tintKind: String? { kind == .binder || kind == .display ? kind.rawValue : nil }
}
