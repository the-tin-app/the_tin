import Foundation
import Observation

/// A trade on the table that hasn't been agreed, kept so a swipe back or a closed app doesn't throw
/// it away.
///
/// Your side is row ids and counts, never the rows: the tin is the truth about what you own, and by
/// the time the trade is picked up again a card may be sold or a stack smaller (`restored`). Theirs
/// are cards you don't own, so they are kept whole, with the condition, printing and grade you set.
struct UnfinishedTrade: Codable, Equatable {
    struct Yours: Codable, Equatable { var entryId: String; var copies: Int }
    struct Theirs: Codable, Equatable { var entry: CollectionEntry; var copies: Int }

    var yours: [Yours]
    var theirs: [Theirs]
    var yourCash: Double
    var theirCash: Double
    /// What the cash was typed in, `Currency.stored`: nil = dollars.
    var currency: String?
    var savedAt: Date

    init(yours: TradeSide, theirs: TradeSide, currency: Currency, savedAt: Date = Date()) {
        self.yours = yours.lines.map { Yours(entryId: $0.entry.id, copies: $0.copies) }
        self.theirs = theirs.lines.map { Theirs(entry: $0.entry, copies: $0.copies) }
        yourCash = yours.cashUsd
        theirCash = theirs.cashUsd
        self.currency = currency.stored
        self.savedAt = savedAt
    }

    var isEmpty: Bool { yours.isEmpty && theirs.isEmpty && yourCash == 0 && theirCash == 0 }

    /// The trade as it can stand today.
    struct Restored: Equatable {
        var yours = TradeSide()
        var theirs = TradeSide()
        /// Cards of yours taken off: sold, deleted, or traded to someone else since.
        var gone = 0
        /// Cards of yours with fewer copies now than were on the table.
        var fewer = 0
        /// The currency the cash was typed in, when that isn't the one the app shows now.
        var cashWas: Currency?
        /// The cash couldn't be converted (no exchange rate yet), so it's off the table.
        var lostCash = false

        var isEmpty: Bool { yours.isEmpty && theirs.isEmpty }

        /// What is different from how you left it, or nil when nothing is.
        var changes: String? {
            var out: [String] = []
            if gone > 0 {
                out.append(gone == 1 ? "1 of your cards isn't in your tin any more, so it's off the table."
                                     : "\(gone) of your cards aren't in your tin any more, so they're off the table.")
            }
            if fewer > 0 {
                out.append("You have fewer copies of \(fewer) \(fewer == 1 ? "card" : "cards") now, so fewer are on the table.")
            }
            if let cashWas {
                out.append(lostCash ? "The cash was typed in \(cashWas.spoken), so type it again."
                                    : "The cash was typed in \(cashWas.spoken) and is converted.")
            }
            return out.isEmpty ? nil : out.joined(separator: " ")
        }
    }

    /// - Parameter owned: the cards in the tin now, sold ones left out.
    func restored(owned: [CollectionEntry], ctx: MoneyContext) -> Restored {
        var out = Restored()
        let byId = Dictionary(owned.filter { !$0.isSold && $0.qty > 0 }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for line in yours {
            guard let entry = byId[line.entryId] else { out.gone += 1; continue }
            if line.copies > entry.qty { out.fewer += 1 }
            out.yours.lines.append(TradeLine(entry: entry, copies: max(1, min(line.copies, entry.qty))))
        }
        out.theirs.lines = theirs.map { TradeLine(entry: $0.entry, copies: max(1, $0.copies)) }

        // Cash is in the display currency, which may have been switched since.
        let typed = Currency(stored: currency)
        func today(_ cash: Double) -> Double {
            guard cash != 0, typed != ctx.display else { return cash }
            out.cashWas = typed
            guard let amount = ctx.money(cash, typed).only(ctx.display) else { out.lostCash = true; return 0 }
            return (amount * 100).rounded() / 100
        }
        out.yours.cashUsd = today(yourCash)
        out.theirs.cashUsd = today(theirCash)
        return out
    }
}

/// The one unfinished trade, in a small file of its own on this phone. Not in the tin's file, the
/// backup or sync: it's half a conversation, and it holds someone else's cards.
///
/// Every trade screen shares it, so a second one opened on top (a friend's link) and the one
/// underneath can't each keep their own idea of what's on the table.
@MainActor @Observable
final class UnfinishedTradeStore {
    static let shared = UnfinishedTradeStore(url: defaultURL())

    private(set) var trade: UnfinishedTrade?
    private let url: URL

    init(url: URL) {
        self.url = url
        trade = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(UnfinishedTrade.self, from: $0) }
    }

    nonisolated static func defaultURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("unfinished-trade.json")
    }

    /// Keep this. A trade with nothing on the table is no trade, so it clears the file. A failed
    /// write costs the trade only if the app is closed: `trade` still holds it until then.
    func save(_ trade: UnfinishedTrade) {
        guard !trade.isEmpty else { return clear() }
        self.trade = trade
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(trade) else { return }
        try? data.write(to: url, options: .atomic)
        // Each time: an atomic write is a new file, and the mark belongs to the file.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
    }

    func clear() {
        trade = nil
        try? FileManager.default.removeItem(at: url)
    }
}
