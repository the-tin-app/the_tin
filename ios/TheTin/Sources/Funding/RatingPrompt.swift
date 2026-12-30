import Foundation
import Observation

/// One ask per visit. A visit runs from the app coming to the foreground until it goes to the
/// background. The tip note (`SupportPromptModel`) and the App Store rating pop-up
/// (`RatingPromptModel`) both land on the same moment, a scan tray just filed, so whichever
/// asks first spends the visit and the other waits for another one.
@MainActor
final class AskVisit {
    private(set) var askShown = false
    nonisolated init() {}
    func spend() { askShown = true }
    /// The app went to the background.
    func newVisit() { askShown = false }
}

/// Decides when to ask iOS for Apple's own App Store rating pop-up (`requestReview`).
///
/// The one modal ask in the app, and only because Apple offers no other in-app way to rate (see
/// DESIGN.md, "The rating request"). It is asked for only at the end of a good scan session:
/// - **A good scan session**: the review tray emptied by filing, at least `minFiled` cards filed
///   from this review, and no card in it failed to file.
/// - **Not before the app has earned it**: the same wait as the tip note (`SupportAsk`: 10+ cards
///   in the tin, the app opened on 3+ days).
/// - **Once per app version, and at most every `cooldown`.** iOS adds its own limit (three
///   appearances in 365 days) and may show nothing at all; asking spends our slot either way.
/// - **Never in the same visit as a tip note** (`AskVisit`), in either order.
/// - **Never on launch**: only the scan review calls it, after filing.
/// - Settings → Testing → "Show rating request" skips all of that once, on the next scan filed.
///   The pop-up itself only appears in Xcode builds: iOS never shows it in TestFlight builds.
@MainActor @Observable
final class RatingPromptModel {
    static let minFiled = 3
    static let cooldown: TimeInterval = 120 * 86_400
    static let lastRequestKey = "ratingPrompt.lastRequest"
    static let lastVersionKey = "ratingPrompt.lastVersion"
    /// Set only by Settings → Testing → "Show rating request"; cleared when it is used.
    static let forcedKey = "ratingPrompt.forced"

    private let defaults: UserDefaults
    private let now: () -> Date
    private let cardCount: () -> Int
    private let version: String
    let visit: AskVisit

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         cardCount: @escaping () -> Int, visit: AskVisit,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.defaults = defaults
        self.now = now
        self.cardCount = cardCount
        self.visit = visit
        self.version = version
    }

    var lastRequest: Date? {
        let t = defaults.double(forKey: Self.lastRequestKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// The scan review's tray just emptied by filing. `filed` counts cards filed from this review,
    /// `failed` the cards that couldn't be written. Returns true when the pop-up should be asked
    /// for now; the slot and the visit are spent at that moment.
    func scanSessionFinished(filed: Int, failed: Int) -> Bool {
        if defaults.bool(forKey: Self.forcedKey) {
            defaults.removeObject(forKey: Self.forcedKey)
            record()
            return true
        }
        guard filed >= Self.minFiled, failed == 0, !visit.askShown,
              SupportAsk.isEligible(cardCount: cardCount,
                                    activeDays: defaults.integer(forKey: SupportAsk.activeDaysKey),
                                    forced: false),
              defaults.string(forKey: Self.lastVersionKey) != version
        else { return false }
        let t = now()
        if let last = lastRequest, t.timeIntervalSince(last) < Self.cooldown { return false }
        record()
        return true
    }

    private func record() {
        defaults.set(now().timeIntervalSince1970, forKey: Self.lastRequestKey)
        defaults.set(version, forKey: Self.lastVersionKey)
        visit.spend()
    }
}
