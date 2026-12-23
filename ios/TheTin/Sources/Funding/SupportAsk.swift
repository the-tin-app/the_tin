import Foundation

/// When The Tin may first ask for a tip. Decided 2026-12-08: not on day one. A new user hasn't
/// had anything from the app yet, and an ask that arrives before the app has earned it turns into
/// wallpaper. So no tip note (`SupportPromptModel`) appears until both of these hold:
///
/// - **`minCards`** cards in the tin (copies counted, so 10 of one card counts as 10), and
/// - **`minActiveDays`** different calendar days on which the app was opened.
///
/// After that, `SupportPromptModel`'s cooldowns decide how often. Settings → Support carries the
/// full ask throughout, so the option to support is never hidden. Settings → Testing can force
/// the next note (`forcedKey`) and reset all of this (`TestingTools`).
///
/// Existing installs start counting days from the update. Deliberate: the alternative was
/// guessing a history we don't have.
enum SupportAsk {
    static let minCards = 10
    static let minActiveDays = 3

    /// Number of distinct days the app has been opened.
    static let activeDaysKey = "supportAsk.activeDays"
    /// The local day (yyyy-MM-dd) last counted, so opening the app ten times today counts once.
    static let lastActiveDayKey = "supportAsk.lastActiveDay"
    /// Set only by Settings → Testing → "Show support ask"; cleared when the note shows.
    static let forcedKey = "supportAsk.forced"

    static func isEligible(cardCount: () -> Int, activeDays: Int, forced: Bool) -> Bool {
        if forced { return true }
        guard activeDays >= minActiveDays else { return false }
        return cardCount() >= minCards
    }

    /// Call on launch and whenever the app becomes active. Idempotent within a local day.
    static func recordActiveDay(now: Date = Date(), calendar: Calendar = .current,
                                defaults: UserDefaults = .standard) {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        guard defaults.string(forKey: lastActiveDayKey) != day else { return }
        defaults.set(day, forKey: lastActiveDayKey)
        defaults.set(defaults.integer(forKey: activeDaysKey) + 1, forKey: activeDaysKey)
    }
}
