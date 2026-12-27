import Foundation

/// The language a physical card is printed in.
///
/// The catalog is English and keyed by TCGdex card id. A German or Italian printing of the same
/// card shares that id — same set, same number, same art — so a copy's language is a fact about
/// the COPY (like its condition), not a different catalog card. `CollectionEntry.language` and
/// `ScanDraft.language` store the rawValue; missing means English, which is what every copy
/// recorded before this existed is.
enum CardLanguage: String, Codable, CaseIterable, Identifiable {
    case en, de, it, fr, es, pt

    var id: String { rawValue }

    /// Everything the app knows about telling one language from another, in ONE table. Adding a
    /// language is mostly a row here plus its names in `card-names.json`
    /// (`ios/scripts/build_card_names.py`).
    struct Words {
        /// The English word for the language ("German"), shown in pickers and printed on labels.
        let label: String
        /// Other spellings an importer's Language column uses for it.
        let importNames: [String]
        /// What the card prints where an English card says "HP". Read as HP by `OcrFields`.
        let hp: String
        /// Words and phrases the language prints that no other language prints the same way once
        /// accents, case and spaces are dropped — and that are not part of another language's
        /// (`CardLanguageTests.testPrintedWordsBelongToOneLanguage` checks both). The bottom line
        /// (weakness, retreat), the type line, trainer headers and the rules grammar ("your
        /// opponent", "Flip a coin"), so a trainer or a worn card with no bottom line still says
        /// which language it is. Left out on purpose: "Resistance" (pt and es fold to the same
        /// word), "Basic" (inside "Básico"), "Supporter" (French prints it too), "Trainer" (so
        /// does German) and "Fase" (Italian and Spanish).
        let printed: [String]
        /// The two-letter mark Scarlet & Violet-era cards print beside the set code
        /// ("SVI DE 025/198").
        let mark: String
    }

    static let table: [CardLanguage: Words] = [
        .en: Words(label: "English", importNames: ["english", "en", "eng"], hp: "HP",
                   printed: ["Weakness", "Retreat", "Evolves from", "Flip a coin", "Ability",
                             "your opponent", "your deck", "damage", "Supporter card", "Stage"],
                   mark: "EN"),
        .de: Words(label: "German", importNames: ["german", "deutsch", "de", "ger"], hp: "KP",
                   printed: ["Schwäche", "Rückzug", "Unterstützer", "Fähigkeit", "Entwickelt sich",
                             "Wirf eine Münze", "deines Gegners", "dein Deck", "Schaden"],
                   mark: "DE"),
        .it: Words(label: "Italian", importNames: ["italian", "italiano", "it", "ita"], hp: "PS",
                   printed: ["Debolezza", "Ritirata", "Allenatore", "Abilità", "Si evolve da",
                             "Lancia una moneta", "tuo avversario", "tuo mazzo", "danni"],
                   mark: "IT"),
        .fr: Words(label: "French", importNames: ["french", "français", "francais", "fr", "fre"], hp: "PV",
                   printed: ["Faiblesse", "Retraite", "Dresseur", "Talent", "Évolue de",
                             "Lancez une pièce", "votre adversaire", "votre deck", "dégâts"],
                   mark: "FR"),
        .es: Words(label: "Spanish", importNames: ["spanish", "español", "espanol", "es", "spa"], hp: "PS",
                   printed: ["Debilidad", "Retirada", "Entrenador", "Partidario", "Evoluciona de",
                             "Lanza una moneda", "tu rival", "tu baraja", "puntos de daño"],
                   mark: "ES"),
        .pt: Words(label: "Portuguese", importNames: ["portuguese", "português", "portugues", "pt",
                                                      "brazilian portuguese", "por"], hp: "PS",
                   printed: ["Fraqueza", "Recuo", "Treinador", "Apoiador", "Estágio", "Evolui de",
                             "Jogue uma moeda", "Habilidade", "seu oponente", "seu baralho",
                             "pontos de dano"],
                   mark: "PT"),
    ]

    var words: Words { Self.table[self]! }
    /// The plain name, "German". What paper and files carry: printed labels, PDFs, CSV files and
    /// eBay searches. Screens use `appLabel`.
    var label: String { words.label }

    // MARK: Beta
    //
    // The beta mark lives here and only here. Languages other than English ship in 1.0.8 as beta:
    // the scanner reads them from the card, and they have not yet been tested on real cards. To
    // take the mark off, set `inBeta` to false — every screen reads it through `appLabel` and
    // `betaNote`, and nothing printed or exported ever carries it.

    /// Whether languages other than English are still in beta.
    static let inBeta = true
    var isBeta: Bool { Self.inBeta && self != .en }
    /// The name as the app shows it: "German (beta)" while in beta, "English" always.
    var appLabel: String { isBeta ? "\(label) (beta)" : label }
    /// The line under the language picker, shown while a language other than English is picked.
    static let betaNote = "Languages other than English are in beta. Check the card and its language before you save."
    /// `betaNote` for `language`, or nil when there's nothing to say (English, or out of beta).
    static func betaNote(for language: CardLanguage) -> String? { language.isBeta ? betaNote : nil }

    /// Picker order: English first, then the rest alphabetically by their English name.
    static let pickerOrder: [CardLanguage] = [.en] + allCases.filter { $0 != .en }.sorted { $0.label < $1.label }

    /// A stored rawValue → language. nil and anything unrecognised read as English, the same
    /// "missing means English" rule as the stored field.
    init(stored: String?) { self = stored.flatMap(CardLanguage.init(rawValue:)) ?? .en }

    /// What to store for this language: nil for English, so copies that were always English
    /// stay byte-identical on disk and in sync.
    var stored: String? { self == .en ? nil : rawValue }

    /// An importer's Language column ("German", "Deutsch", "DE") → a language this app supports,
    /// or nil for one it doesn't (Japanese, Korean, …).
    init?(importName: String) {
        let n = importName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased().trimmingCharacters(in: .whitespaces)
        guard let hit = Self.table.first(where: { $0.value.importNames.contains {
            $0.folding(options: .diacriticInsensitive, locale: nil) == n } }) else { return nil }
        self = hit.key
    }

    /// What a non-English copy's euro price is: Cardmarket's price across all languages of the
    /// card. Said wherever that price is shown, so it can't be read as this copy's own.
    static let euroSource = "Cardmarket, all languages"

    /// The line under a dollar total that leaves non-English copies out.
    static func leftOutLine(_ cards: Int) -> String? {
        guard cards > 0 else { return nil }
        return cards == 1 ? "1 card in another language isn't in this dollar total"
                          : "\(cards) cards in other languages aren't in this dollar total"
    }

    /// Every word a card can print for HP ("HP", "KP", "PS", "PV").
    static let hpWords: [String] = Array(Set(table.values.map(\.hp))).sorted()
}

/// The bundled card id → translated names file (`card-names.json`, built from TCGdex by
/// `ios/scripts/build_card_names.py`). Only names that differ from the English are in it.
final class CardNames: @unchecked Sendable {
    /// id → language → name. Immutable after init, hence the unchecked Sendable.
    let names: [String: [CardLanguage: String]]

    init(names: [String: [CardLanguage: String]]) { self.names = names }

    private struct File: Decodable { let names: [String: [String: String]] }

    convenience init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        var out: [String: [CardLanguage: String]] = [:]
        out.reserveCapacity(file.names.count)
        for (id, row) in file.names {
            var langs: [CardLanguage: String] = [:]
            for (k, v) in row { if let l = CardLanguage(rawValue: k) { langs[l] = v } }
            if !langs.isEmpty { out[id] = langs }
        }
        self.init(names: out)
    }

    /// The app's bundled file, read once. Empty (never a crash) if it's missing or unreadable:
    /// the scanner then simply behaves as it did before languages existed.
    static let bundled: CardNames = {
        guard let url = Bundle.main.url(forResource: "card-names", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let names = try? CardNames(data: data) else { return CardNames(names: [:]) }
        return names
    }()

    static let empty = CardNames(names: [:])

    func translations(of cardId: String) -> [CardLanguage: String] { names[cardId] ?? [:] }
}

/// Which language a scanned card is printed in, read from the frame's OCR text.
///
/// Three kinds of evidence, each scored per language:
/// - the matched card's own name in that language, when it differs from the English one;
/// - words every card of the language prints (Schwäche, Debolezza, Faiblesse, Debilidad, Fraqueza)
///   and its HP abbreviation (KP, PV; PS is shared by three languages);
/// - the language mark modern cards print beside the set code ("SVI DE 025/198").
/// The best-scoring language wins only when it clearly leads; otherwise the answer is English and
/// `sure` is false, so the review screen can say it guessed.
struct CardLanguageReading: Equatable {
    let language: CardLanguage
    let sure: Bool

    static func read(text: String, cardId: String, englishName: String?,
                     names: CardNames = .bundled) -> CardLanguageReading {
        let folded = Self.fold(text)
        let squashed = Self.squash(folded)
        var score: [CardLanguage: Int] = [:]

        // 1. The mark beside the number. Case-sensitive on the raw text: it is printed in capitals,
        //    and lowercase "de"/"es" are ordinary words in the very languages being told apart.
        let ns = text as NSString
        if let re = try? NSRegularExpression(pattern: #"\b(EN|DE|IT|FR|ES|PT)\s*[0-9]{1,3}\s*/\s*[0-9]"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let l = CardLanguage.table.first(where: { $0.value.mark == ns.substring(with: m.range(at: 1)) })?.key {
                    score[l, default: 0] += 3
                }
            }
        }

        // 2. Printed words and the HP abbreviation. The first word a language prints is worth 2,
        //    each further one 1 more: a worn card can carry one stray look-alike, rarely several.
        for (lang, words) in CardLanguage.table {
            let hits = words.printed.filter { squashed.contains(Self.squash(Self.fold($0))) }.count
            if hits > 0 { score[lang, default: 0] += 2 + (hits - 1) }
        }
        if let re = try? NSRegularExpression(pattern: #"\b(HP|KP|PV)\s*[0-9]{2,3}\b|\b[0-9]{2,3}\s*(HP|KP|PV)\b"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                switch ns.substring(with: r) {
                case "KP": score[.de, default: 0] += 1
                case "PV": score[.fr, default: 0] += 1
                case "HP": score[.en, default: 0] += 1
                default: break
                }
            }
        }

        // 3. The matched card's name. A translated name only counts where it differs from the
        //    English once accents, case and punctuation are dropped: the file keeps "Pluméria" and
        //    "Umbreon-ex", which read exactly like the English "Plumeria" and "Umbreon ex". The
        //    English name counts only when ALL five languages have a different name and none of
        //    them matched — the file has no entry where a language's name is the same as English
        //    or where TCGdex has no name for it, so with a language missing, reading the English
        //    name can't tell English from that language.
        let englishBase = englishName.map { Self.squash(Self.fold($0)) }
        let translated = names.translations(of: cardId).filter { Self.squash(Self.fold($0.value)) != englishBase }
        var nameHit = false
        for (lang, name) in translated {
            let base = Self.squash(Self.fold(name))
            if base.count >= 3, squashed.contains(base) { score[lang, default: 0] += 2; nameHit = true }
        }
        if !nameHit, translated.count == CardLanguage.allCases.count - 1, let englishName {
            let base = Self.squash(Self.fold(englishName))
            if base.count >= 3, squashed.contains(base),
               !translated.values.contains(where: { Self.squash(Self.fold($0)) == base }) {
                score[.en, default: 0] += 2
            }
        }

        let ranked = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
        guard let best = ranked.first, best.value >= 2,
              ranked.count == 1 || ranked[1].value < best.value else {
            return CardLanguageReading(language: .en, sure: false)
        }
        return CardLanguageReading(language: best.key, sure: true)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    static func squash(_ s: String) -> String {
        String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}
