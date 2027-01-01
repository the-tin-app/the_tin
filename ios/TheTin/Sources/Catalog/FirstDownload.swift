import Foundation

/// The one download the app can't start without: the card catalog, on a new install.
///
/// That screen used to be a spinner and "One-time download", with no size and no sign of movement
/// for what is tens of megabytes. Later updates have always shown both.
struct FirstDownload: Equatable {
    let totalBytes: Int
    /// 0…1, and only ever forward: progress reaches the main actor through unordered hops.
    private(set) var fraction: Double = 0

    mutating func advance(to newValue: Double) {
        let next = min(1, max(0, newValue))
        // Whole percents, so the screen isn't redrawn for every network buffer.
        if Int(next * 100) > Int(fraction * 100) { fraction = next }
    }

    /// Everything has arrived. What's left is unpacking and checking it, which takes a few seconds
    /// on an older phone, so a bar resting at 100% needs to say what it is doing.
    var isUnpacking: Bool { fraction >= 1 }

    var sizeText: String { Self.size(totalBytes) }

    var summary: String {
        if isUnpacking { return "Getting your cards ready…" }
        guard fraction > 0 else { return "\(sizeText) to download" }
        return "\(Self.size(Int(Double(totalBytes) * fraction))) of \(sizeText)"
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// What to say when it didn't work. "Check your connection" was the answer to everything, and
    /// sent people to their Wi-Fi settings over a full phone or a server that was down.
    static func failureMessage(for error: Error) -> String {
        if isOutOfSpace(error) {
            return "There isn't enough room on this device for the card catalog. Free up some space and try again."
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return "You're offline. The card catalog needs one download before the app works without a connection."
            case .timedOut, .networkConnectionLost:
                return "The connection dropped before the card catalog finished downloading. Try again, on Wi-Fi if you can."
            default:
                return "Couldn't reach the card catalog. Check your connection and try again. If other apps are online, it's probably our server, so try again in a few minutes."
            }
        }
        switch error as? CatalogError {
        case .checksumMismatch, .corruptArtifact:
            return "The card catalog arrived damaged, so it wasn't used. Try again."
        case .httpStatus, .badResponse, .incompatibleCodebook:
            return "The card catalog's server isn't answering properly right now. Your connection looks fine, so try again in a few minutes."
        case nil:
            return "Couldn't set up the card catalog. Try again, and restart the app if it keeps happening."
        }
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace { return true }
        if let posix = error as? POSIXError, posix.code == .ENOSPC { return true }
        // Foundation wraps the POSIX error more often than it throws it bare.
        if let under = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(under) }
        return false
    }
}
