import Foundation

// What the Tin tab shows and in what order. The rules live here, away from the views, so a test can
// read them. The look is `UI/Collection/TinHomeViews.swift`; DESIGN.md §5 says why.

/// Which way round the Tin tab is laid out (Tomas, 2026-12-31: cards first, with news first as an
/// option to switch to). Chosen in the tin's More menu or in Settings; the two read the same key.
enum TinLayout: String, CaseIterable, Identifiable {
    case cards, news

    static let storageKey = "tinLayout"
    var id: String { rawValue }
    var label: String { self == .cards ? "Cards first" : "News first" }
}

/// The screens beside the dividers: one tile each on the Tin tab.
enum TinDoor: String, CaseIterable, Identifiable {
    case binders, displayCases, wishlist, watching, forTrade
    var id: String { rawValue }

    /// Must match the title of the screen it opens (the One Name Rule).
    var title: String {
        switch self {
        case .binders: return "Binders"
        case .displayCases: return "Display cases"
        case .wishlist: return "Wishlist"
        case .watching: return "Watching"
        case .forTrade: return "For Trade"
        }
    }

    var systemImage: String {
        switch self {
        case .binders: return "book.closed"
        case .displayCases: return "square.grid.3x3.square"
        case .wishlist: return "heart"
        case .watching: return "binoculars"
        case .forTrade: return "arrow.left.arrow.right"
        }
    }
}

/// Which doors stand on the Tin tab. A door shows once there is something behind it, so a part of
/// the app nobody uses takes no room (Tomas, 2026-12-31: "Not using a binder? Hidden."). There is
/// no switch for it: making the first binder is what brings the tile.
struct TinDoors: Equatable {
    var binders = 0
    var displayCases = 0
    /// Single cards plus sets being completed, the number the tile shows.
    var wishlist = 0
    /// Single cards only: Watching is about cards, so sets alone don't bring it.
    var wishlistCards = 0
    var forTrade = 0
    var hidesPrices = false

    var shown: [TinDoor] {
        TinDoor.allCases.filter { door in
            switch door {
            case .binders: return binders > 0
            case .displayCases: return displayCases > 0
            case .wishlist: return wishlist > 0
            // Price drops and trends, nothing else, so it goes in collecting mode.
            case .watching: return wishlistCards > 0 && !hidesPrices
            case .forTrade: return forTrade > 0
            }
        }
    }

    /// The doors with nothing behind them. The More menu lists these, so hiding a tile never takes
    /// a screen away. Not Watching: with no wishlist card it has nothing at all to say.
    var hidden: [TinDoor] {
        TinDoor.allCases.filter { $0 != .watching && !shown.contains($0) }
    }

    /// nil for Watching, on purpose: it isn't a container of N things (see `CollectionView`).
    func count(_ door: TinDoor) -> Int? {
        switch door {
        case .binders: return binders
        case .displayCases: return displayCases
        case .wishlist: return wishlist
        case .watching: return nil
        case .forTrade: return forTrade
        }
    }

    /// Tiles in rows that fill the width. Four fit side by side on an iPhone, but "Display cases"
    /// is too long for a quarter of it; at accessibility type sizes every name is.
    static func rows(_ doors: [TinDoor], largeType: Bool = false) -> [[TinDoor]] {
        let perRow: Int
        if largeType { perRow = 1 }
        else if !doors.contains(.displayCases) { perRow = 4 }
        else { perRow = doors.count == 4 ? 2 : 3 }
        return doors.chunked(into: perRow)
    }
}

/// What News first has to say. Only what the app already knows: the week's price changes behind
/// Movers and Watching, and when each card was added.
enum TinNews {
    static let maxMoves = 8
    /// Less than this reads as "+$0", which isn't news.
    static let minimumMove = 0.5

    /// Your cards that moved the tin most this week.
    static func moves(_ week: Movers.Summary) -> [Movers.Row] {
        Array(week.rows.filter { abs($0.impact) >= minimumMove }.prefix(maxMoves))
    }

    /// Copies added in the last seven days, newest first.
    static func added(_ entries: [CollectionEntry], now: Date = Date()) -> [CollectionEntry] {
        let start = now.addingTimeInterval(-7 * 86_400)
        return entries.filter { $0.addedAt > start }.sorted { $0.addedAt > $1.addedAt }
    }

    struct Drop: Equatable, Identifiable {
        let cardId: String
        /// A fraction: −0.12 is a 12% drop.
        let pct7d: Double
        /// The price has reached the target set on the wishlist.
        let atTarget: Bool
        var id: String { cardId }
    }

    /// Wishlist cards that got cheaper this week. Watching's own threshold, cap and order, so the
    /// two screens never disagree on what a drop is.
    static func drops(wishlist: [String: WantEntry], pct7d: [String: Double],
                      usd: [String: Double], eur: [String: Double]) -> [Drop] {
        WatchingModel.rankedDrops(pct7dById: pct7d.filter { wishlist[$0.key] != nil }).compactMap { id in
            guard let pct = pct7d[id], let want = wishlist[id] else { return nil }
            let market = want.marketForTarget(usd: usd[id], eur: eur[id])
            let reached = want.targetUsd.flatMap { target in market.map { $0 <= target } } ?? false
            return Drop(cardId: id, pct7d: pct, atTarget: reached)
        }
    }
}

/// Where the cards of a spread go: the same overlap whatever the width, so one drawing serves a
/// divider half the screen wide and the row of newest cards across all of it.
enum SpreadGeometry {
    static let cardRatio = 0.717

    /// Left edges and size for `count` cards. The gap comes from `slots`, not from `count`: two
    /// cards lie like the first two of a full spread instead of flying to both ends.
    static func place(count: Int, width: Double, slots: Int, fraction: Double,
                      maxCard: Double) -> (lefts: [Double], card: (width: Double, height: Double)) {
        let card = max(1, min(width * fraction, maxCard))
        let step = slots > 1 ? max(0, (width - card - 2 * inset) / Double(slots - 1)) : 0
        return ((0..<max(count, 0)).map { inset + Double($0) * step }, (card, card / cardRatio))
    }

    /// Room for the tilt at both ends.
    static let inset = 2.0
}
