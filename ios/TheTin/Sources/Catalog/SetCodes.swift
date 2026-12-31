import Foundation

/// The short code printed on a card and used in deck lists ("MEW 63") ↔ the catalog's set id.
///
/// The catalog has no column for it, so this is a table, taken from TCGdex's own set files
/// (github.com/tcgdex/cards-database, December 2026). A set newer than this build has no code here:
/// a pasted list still finds its cards by name and number, and a list written out names them
/// without the code.
enum SetCodes {
    /// Release order. Where the online game and the printed abbreviation differ, the online one.
    private static let table: [(set: String, code: String)] = [
        ("base1", "BS"), ("base2", "JU"), ("basep", "PR"), ("base3", "FO"), ("base4", "B2"), ("base5", "TR"),
        ("gym1", "G1"), ("gym2", "G2"), ("neo1", "N1"), ("neo2", "N2"), ("si1", "SI"), ("neo3", "N3"),
        ("neo4", "N4"), ("lc", "LC"), ("ecard1", "EX"), ("ecard2", "AQ"), ("ecard3", "SK"), ("ex1", "RS"),
        ("ex2", "SS"), ("np", "PR-NP"), ("ex3", "DR"), ("ex4", "MA"), ("ex5", "HL"), ("ex6", "RG"),
        ("pop1", "P1"), ("ex7", "RR"), ("ex8", "DX"), ("ex9", "EM"), ("pop2", "P2"), ("ex10", "UF"),
        ("ex11", "DS"), ("ex12", "LM"), ("pop3", "P3"), ("ex13", "HP"), ("pop4", "P4"), ("ex14", "CG"),
        ("ex15", "DF"), ("ex16", "PK"), ("pop5", "P5"), ("dp1", "DP"), ("dpp", "PR-DPP"), ("dp2", "MT"),
        ("pop6", "P6"), ("dp3", "SW"), ("dp4", "GE"), ("pop7", "P7"), ("dp5", "MD"), ("dp6", "LA"),
        ("pop8", "P8"), ("dp7", "SF"), ("pl1", "PL"), ("pop9", "P9"), ("pl2", "RR"), ("pl3", "SV"),
        ("pl4", "AR"), ("ru1", "RM"), ("hgss1", "HS"), ("hgssp", "PR-HS"), ("hgss2", "UL"), ("hgss3", "UD"),
        ("hgss4", "TM"), ("col1", "CL"), ("bw1", "BLW"), ("bwp", "PR-BLW"), ("bw2", "EPO"), ("bw3", "NVI"),
        ("bw4", "NXD"), ("bw5", "DEX"), ("bw6", "DRX"), ("dv1", "DRV"), ("bw7", "BCR"), ("bw8", "PLS"),
        ("bw9", "PLF"), ("bw10", "PLB"), ("xyp", "PR-XY"), ("bw11", "LTR"), ("xy0", "KSS"), ("xy1", "XY"),
        ("xy2", "FLF"), ("xy3", "FFI"), ("xy4", "PHF"), ("xy5", "PRC"), ("dc1", "DCR"), ("xy6", "ROS"),
        ("xy7", "AOR"), ("xy8", "BKT"), ("xy9", "BKP"), ("g1", "GEN"), ("xy10", "FCO"), ("xy11", "STS"),
        ("xy12", "EVO"), ("sm1", "SUM"), ("smp", "PR-SM"), ("sm2", "GRI"), ("sm3", "BUS"), ("sm3.5", "SLG"),
        ("sm4", "CIN"), ("sm5", "UPR"), ("sm6", "FLI"), ("sm7", "CES"), ("sm7.5", "DRM"), ("sm8", "LOT"),
        ("sm9", "TEU"), ("det1", "DET"), ("sm10", "UNB"), ("sm11", "UNM"), ("sm115", "HIF"), ("sma", "HIF"),
        ("sm12", "CEC"), ("swshp", "PR-SW"), ("swsh1", "SSH"), ("swsh2", "RCL"), ("swsh3", "DAA"),
        ("fut2020", "FUT20"), ("swsh3.5", "CPA"),
        ("swsh4", "VIV"), ("swsh4.5", "SHF"), ("swsh4.5sv", "SHF"), ("swsh5", "BST"), ("swsh6", "CRE"),
        ("swsh7", "EVS"), ("cel25", "CEL"), ("cel25cc", "CEL"), ("swsh8", "FST"), ("swsh9", "BRS"),
        ("swsh9tg", "BRS"), ("swsh10", "ASR"), ("swsh10tg", "ASR"), ("swsh10.5", "PGO"), ("swsh11", "LOR"),
        ("swsh11tg", "LOR"), ("swsh12", "SIT"), ("swsh12tg", "SIT"), ("swsh12.5", "CRZ"),
        ("swsh12.5gg", "CRZ"), ("sv01", "SVI"), ("sve", "SVE"), ("svp", "SVP"), ("sv02", "PAL"),
        ("sv03", "OBF"), ("sv03.5", "MEW"), ("mfb", "MFB"), ("sv04", "PAR"), ("sv04.5", "PAF"),
        ("sv05", "TEF"), ("sv06", "TWM"), ("sv06.5", "SFA"), ("sv07", "SCR"), ("sv08", "SSP"),
        ("sv08.5", "PRE"), ("sv09", "JTG"), ("sv10", "DRI"), ("sv10.5b", "BLK"), ("sv10.5w", "WHT"),
        ("mee", "MEE"), ("me01", "MEG"), ("mep", "MEP"), ("me02", "PFL"), ("me02.5", "ASC"), ("me03", "POR"),
        ("me04", "CRI"), ("me05", "PBL"), ("30th", "30C"), ("30th-c", "30C"), ("me06", "DLR"),
    ]

    /// Other ways lists write a set.
    private static let aliases: [String: String] = ["PR-SV": "SVP", "PR-ME": "MEP", "SWSHP": "PR-SW", "SMP": "PR-SM"]

    private static let codeBySet = Dictionary(table.map { ($0.set, $0.code) }, uniquingKeysWith: { a, _ in a })
    private static let setsByCode = Dictionary(grouping: table, by: \.code).mapValues { $0.map(\.set) }

    static func code(forSet id: String) -> String? { codeBySet[id] }

    /// The sets a code can mean, and the number to look for in them. "BRS-TG 23" is Trainer
    /// Gallery card TG23 of Brilliant Stars, whichever set the catalog files the gallery under.
    static func lookup(code: String?, number: String) -> (sets: Set<String>, number: String) {
        guard let code else { return ([], number) }
        let known = aliases[code] ?? code
        if let sets = setsByCode[known] { return (Set(sets), number) }
        let parts = known.split(whereSeparator: { $0 == "-" || $0 == ":" }).map(String.init)
        if parts.count == 2, let sets = setsByCode[parts[0]] {
            let suffix = parts[1]
            return (Set(sets), number.hasPrefix(suffix) ? number : suffix + number)
        }
        return ([], number)
    }
}
