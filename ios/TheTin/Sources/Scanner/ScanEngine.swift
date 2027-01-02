import CoreVideo
import Foundation

/// Which scanner is looking.
enum ScannerKind: String, Codable, CaseIterable, Identifiable {
    /// The one the app ships with: the big pack of picture points, plus reading the card's text.
    case standard
    /// The trained models being tried out, with their own small download.
    case small

    var id: String { rawValue }
    var label: String { self == .standard ? "Today's" : "Small" }
}

/// What `ScanModel` needs from a scanner. Everything after the answer (the four choices, the tray,
/// prices, Undo) is the model's and is the same whichever scanner gave it.
protocol ScanEngine: Actor {
    nonisolated var kind: ScannerKind { get }
    func process(_ pb: CVPixelBuffer) -> FrameOutcome
    func acknowledgeChoice(cardId: String)
    func dismissChooser()
    func reset()
    func reject(cardId: String)
    /// The card just named, cropped with margin, for the centring editor.
    func currentPlate() -> Data?
    /// The text already read off the card, when reading it is part of how this scanner works.
    func currentFields() -> OcrFields?
    /// The straightened card, for a scanner that reads no text. Which language a card is printed in
    /// is told from its words, so the app reads them once, after the card has been named.
    func unreadPlate() -> CanonicalFrame?
}

/// The last answer and how long it took, shown to testers only.
struct ScanReading: Equatable {
    let scanner: ScannerKind
    /// From the first picture the card was in to the answer.
    let scanSeconds: Double
    /// The last picture alone.
    let lookSeconds: Double
    let asked: Bool

    /// "Small · 0.4 s · 38 ms a look · asked"
    var summary: String {
        var parts = [scanner.label, String(format: "%.1f s", scanSeconds),
                     "\(Int((lookSeconds * 1000).rounded())) ms a look"]
        if asked { parts.append("asked") }
        return parts.joined(separator: " · ")
    }
}
