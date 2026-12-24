import Foundation

/// The recovery code as a QR, for the printable recovery page (Tomas, 2026-12-24: "have it be a
/// QR code restore as well that someone can print out").
///
/// The QR holds `TINSYNC:1:` and the same 55-symbol code that is typed, dashes included. Two
/// choices behind that:
///
/// - **Not a link.** A URL would make the phone's own camera offer to open it, and opening it
///   would send the code to a web server, ours or not. Plain text with a prefix does nothing
///   outside the app: the camera shows it as text. Only The Tin's own scanner acts on it.
/// - **The same code, not a second format.** The page carries the code typed out under the QR,
///   so a QR that won't scan still restores by typing, and both can be checked against each
///   other. The checksum in `RecoveryCode` is what tells a damaged scan from a good one.
enum RecoveryQR {
    static let prefix = "TINSYNC:1:"

    enum Reading: Equatable {
        /// A good recovery code. The root key it carries.
        case root(Data)
        /// Ours, but the code doesn't check out: smudged, cut off, or mis-scanned.
        case damaged
        /// One of our own card labels, scanned by mistake.
        case cardLabel
        /// Another app's code, or a newer recovery format this build can't read.
        case notRecovery
    }

    static func payload(code: String) -> String { prefix + code }

    static func read(_ scanned: String) -> Reading {
        let text = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.uppercased().hasPrefix(prefix) {
            return RecoveryCode.decode(String(text.dropFirst(prefix.count))).map(Reading.root) ?? .damaged
        }
        if text.uppercased().hasPrefix("TINSYNC:") { return .notRecovery }   // a later format
        if let url = URL(string: text), url.host?.lowercased() == LabelPayload.host { return .cardLabel }
        // A QR someone made from the typed code by hand still restores.
        if let root = RecoveryCode.decode(text) { return .root(root) }
        return .notRecovery
    }
}
