import Foundation

/// What the server publishes for the small scanner, at `fingerprint/small/manifest.json`.
///
/// A second download beside today's scanner pack, never a replacement for it: today's two manifests
/// (`fingerprint/manifest.json`, `fingerprint/parts/manifest.json`) are untouched, and 1.0.8 and
/// older have no code that asks for anything under `fingerprint/small/`.
///
/// Plain files rather than one archive, so each is checked on its own, a broken download carries on
/// from the file it stopped at, and nothing on the phone has to unpack anything.
struct SmallScannerManifest: Codable, Equatable {
    struct File: Codable, Equatable {
        /// Where it goes inside the installed folder, e.g. `embedder.mlpackage/Manifest.json`.
        let name: String
        /// Where it is on the server, `fingerprint/` prefix included (same rule as the pack's).
        let path: String
        let sha256: String
        let bytes: Int
    }

    let version: Int
    /// The recipe the files were made for: picture sizes, crops, scoring. An app only installs the
    /// format it knows, so a later recipe can be published without breaking this one.
    let format: Int
    let generatedAt: String
    let files: [File]

    static let path = "fingerprint/small/manifest.json"
    /// The one recipe this app implements — see `SmallScannerFormat`.
    static let supportedFormat = 1

    var totalBytes: Int { files.reduce(0) { $0 + $1.bytes } }

    /// A name that stays inside the folder it is installed to. The manifest comes from a server, so
    /// it is checked before any of it becomes a path.
    static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count < 200,
              name.range(of: #"\A[A-Za-z0-9._\-/]+\z"#, options: .regularExpression) != nil else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
