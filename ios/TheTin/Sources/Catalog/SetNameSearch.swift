import Foundation

/// Finding a set by its name, for Search and the Sets page.
enum SetNameSearch {
    /// Every typed word starts a word of the name, in any order, accents and punctuation aside:
    /// "evol" and "skies evolving" find Evolving Skies, "pokemon go" finds Pokémon GO. The order
    /// of `sets` is kept, except that the phone game's go last. Empty text matches nothing.
    static func matches(_ text: String, in sets: [SetRecord]) -> [SetRecord] {
        let wanted = words(text)
        guard !wanted.isEmpty else { return [] }
        let found = sets.filter { set in
            let name = words(set.name)
            return wanted.allSatisfy { w in name.contains { $0.hasPrefix(w) } }
        }
        return found.filter { !CatalogStore.isPhoneGameSet($0) } + found.filter(CatalogStore.isPhoneGameSet)
    }

    private static func words(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "'", with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
