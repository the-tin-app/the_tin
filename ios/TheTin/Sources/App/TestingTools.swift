import Foundation
import StoreKit
import TipKit

/// Settings → Testing: show the support ask on demand, and put every prompt, nudge and tip back
/// to its first-launch state so a tester can watch them arrive again.
///
/// ⚠️ **Why this is a runtime gate and not `#if DEBUG`.** TestFlight builds are Release builds,
/// and the binary uploaded to TestFlight is the same one that is promoted to the App Store. A
/// compile-time flag either hides these tools from TestFlight (where they are needed) or ships
/// them to the store. So the build asks StoreKit where it is running:
///
/// - **Xcode** (any configuration run from Xcode): always visible.
/// - **TestFlight** (`AppTransaction.environment == .sandbox`): visible only after tapping the
///   Version row in Settings five times. App Review also runs in the sandbox, so the section must
///   not be sitting in plain sight for a reviewer; behind the tap it is invisible to them.
/// - **App Store** (`.production`), or StoreKit can't answer, or the answer fails verification:
///   never visible. Failing closed is the point.
///
/// Nothing here touches the tin, the wishlist, photos, backups, sign-in or preferences. A real
/// reinstall would wipe the tin too, and that is the one part of "new install" a tester playing
/// with their own collection does not want. To test a truly empty app, delete it and reinstall
/// from TestFlight.
enum TestingTools {
    enum Channel: Equatable {
        case xcode, testFlight, appStore
    }

    /// Where this binary is running. Only call from a user-initiated screen (Settings): on the
    /// App Store channel `AppTransaction.shared` may go to the network the first time.
    static func channel() async -> Channel {
        #if DEBUG
        return .xcode
        #else
        guard case .verified(let transaction)? = try? await AppTransaction.shared else { return .appStore }
        switch transaction.environment {
        case .xcode: return .xcode
        case .sandbox: return .testFlight
        default: return .appStore
        }
        #endif
    }

    /// Set by five taps on the Version row on the TestFlight channel. Survives the reset below, so
    /// a tester doesn't have to unlock the section again after every run.
    static let unlockedKey = "testing.toolsUnlocked"
    static let unlockTaps = 5

    static func isVisible(channel: Channel, unlocked: Bool) -> Bool {
        switch channel {
        case .xcode: return true
        case .testFlight: return unlocked
        case .appStore: return false
        }
    }

    /// Whether the Testing section is showing for this person right now. Asks StoreKit only on a
    /// phone where someone has unlocked it, so nobody else pays for the question.
    static func isVisibleNow(defaults: UserDefaults = .standard) async -> Bool {
        let unlocked = defaults.bool(forKey: unlockedKey)
        #if !DEBUG
        guard unlocked else { return false }
        #endif
        return isVisible(channel: await channel(), unlocked: unlocked)
    }

    // MARK: Support ask

    /// Let the next tip note show now, skipping `SupportAsk`'s card/day wait, the cooldown and the
    /// store check. It appears on the next tip moment the tester opens (filing a scan, Watching
    /// price drops, Portfolio, My Cards movers) and the flag clears once it has.
    static func showSupportAsk(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: SupportAsk.forcedKey)
    }

    /// Let the next scan filed ask for the App Store rating pop-up, skipping every rule once. iOS
    /// shows the pop-up in Xcode builds only; TestFlight builds never show it.
    static func showRatingRequest(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: RatingPromptModel.forcedKey)
    }

    // MARK: First-launch reset

    /// Every UserDefaults key that records "the user has already seen / dismissed / been asked".
    /// Add a key here whenever a new prompt, nudge or first-run state is introduced, or this
    /// button quietly stops resetting it. Preferences (appearance, collecting mode, price tiers,
    /// catalog size…), backup bookkeeping and sign-in tokens are deliberately NOT listed.
    static let firstRunKeys: [String] = [
        SupportPromptModel.nextEligibleKey,    // tip note: cooldown cleared
        SupportAsk.activeDaysKey,              // tip note: days-of-use count back to zero
        SupportAsk.lastActiveDayKey,
        SupportAsk.forcedKey,                  // tip note: undo "Show support ask"
        RatingPromptModel.lastRequestKey,      // rating pop-up: cooldown cleared
        RatingPromptModel.lastVersionKey,      // rating pop-up: may ask again in this version
        RatingPromptModel.forcedKey,           // rating pop-up: undo "Show rating request"
        AppConfig.scannerPromptDismissedKey,   // Discover's "Add cards with your camera" banner
        AppConfig.watchingSeenKey,             // Watching tile's "something new" dot
    ]

    /// TipKit's datastore can only be reset BEFORE `Tips.configure()`, i.e. at launch. The reset
    /// leaves this flag; `applyPendingTipsReset` honours it on the next cold launch.
    static let tipsResetPendingKey = "testing.resetTipsOnNextLaunch"

    static func resetToFirstLaunch(defaults: UserDefaults = .standard) {
        for key in firstRunKeys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: tipsResetPendingKey)
    }

    /// Call once at launch, before `Tips.configure()`.
    static func applyPendingTipsReset(defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: tipsResetPendingKey) else { return }
        defaults.removeObject(forKey: tipsResetPendingKey)
        try? Tips.resetDatastore()
    }
}
