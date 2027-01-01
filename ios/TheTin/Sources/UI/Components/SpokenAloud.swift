import SwiftUI
import UIKit

/// How long the "Undo" and "View" toasts stay up.
///
/// Six seconds is plenty to glance down and tap. It isn't enough to hear what happened, find the
/// toast by swiping and double tap it, so with VoiceOver or Switch Control on they wait longer.
enum ToastWindow {
    static let undo: Duration = .seconds(6)
    static let confirmation: Duration = .seconds(5)
    static let assisted: Duration = .seconds(30)

    static func undo(assisted isAssisted: Bool) -> Duration { isAssisted ? assisted : undo }
    static func confirmation(assisted isAssisted: Bool) -> Duration { isAssisted ? assisted : confirmation }

    @MainActor static var isAssisted: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    }
}

/// Says something that happened without the focus moving to it: a card landing in the scan tray, a
/// removal that can be undone. Silent unless VoiceOver is on.
enum SpokenAloud {
    @MainActor static func say(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        var spoken = AttributedString(text)
        // High, because these arrive just as a sheet closes or a row leaves, and VoiceOver reading
        // out its new position would otherwise talk over them.
        spoken.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(spoken).post()
    }

    /// A card that just landed in the scan tray.
    static func scanned(name: String, number: String?, isWanted: Bool) -> String {
        let card = [name, number.map { "number \($0)" }].compactMap { $0 }.joined(separator: ", ")
        return isWanted ? "Added \(card). It's on your wishlist." : "Added \(card)."
    }

    static func undoOffer(_ message: String) -> String { "\(message). Undo is at the bottom of the screen." }
}
