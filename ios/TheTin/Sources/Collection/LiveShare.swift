import CryptoKit
import Foundation
import Gzip

/// A **living** share link: `https://thetinapp.com/l/<id>#<key>`.
///
/// A snapshot link (`ShareList`) carries the list in its URL, so it is frozen the moment it is
/// pasted. A living link carries only an id and a key; the list itself is uploaded, encrypted,
/// and re-uploaded whenever it changes, so whoever holds the link always sees the current list —
/// and deleting the upload revokes it.
///
/// ## The privacy contract (extends ShareList's — read that first)
///
/// - **The server never sees the list.** The payload is the same gzip JSON a snapshot carries,
///   sealed with AES-256-GCM under a fresh per-link key. The key lives in the URL **fragment**,
///   which browsers never transmit, so the tin-backup Worker, R2 and every log hold only
///   ciphertext under a random id. `site/assets/live-list.js` decrypts in the recipient's browser.
/// - **No identity.** The id is 128 random bits; it is not derived from the device, the install,
///   or the list. Ownership is a separate random write secret that never leaves this device; the
///   Worker stores only its SHA-256.
/// - **Revocable.** "Stop sharing" deletes the object. A link the app stops refreshing expires by
///   the bucket's lifecycle rule (SHARING.md), so a lost phone doesn't leave a list up forever.
///
/// ## Wire format v1 (mirrors `site/assets/live-list.js` — change both or neither)
///
///     blob      = 0x01 || nonce(12) || ciphertext || tag(16)      // = 0x01 || SealedBox.combined
///     AAD       = UTF-8 "thetin-share-v1:" + id
///     plaintext = ShareList.encodeRaw(payload)                     // gzip(JSON), sorted keys
enum LiveShare {
    static let formatVersion: UInt8 = 0x01
    static let refreshAfter: TimeInterval = 60 * 24 * 60 * 60   // re-upload before the 90-day expiry

    enum LiveShareError: Error { case malformed, unknownFormat }

    /// Everything this device needs to update or revoke one living link. Kept in the Keychain,
    /// device-local: the write secret is the only proof of ownership there is.
    struct Link: Codable, Equatable {
        var kind: ShareList.Kind
        /// 16 random bytes, base64url (22 chars). The object name on the server.
        var id: String
        /// 32 random bytes, base64url (43 chars). Goes in the fragment; never sent to our server.
        var key: String
        /// 32 random bytes, base64url (43 chars). Sent as `X-Share-Write`; never in the link.
        var writeSecret: String
        var createdAt: Date
        /// When the current contents last reached the server. nil = never (upload pending).
        var uploadedAt: Date?
        /// SHA-256 of the last uploaded plaintext, so an unchanged list isn't re-uploaded. The
        /// ciphertext can't be compared — a fresh nonce makes every seal different.
        var uploadedDigest: String?

        func url(host: String = CardShareLink.host) -> URL {
            // Built by hand: URLComponents would percent-encode nothing here (base64url is
            // URL-safe), and a fragment set through it has been known to pick up encoding quirks.
            URL(string: "https://\(host)/l/\(id)#\(key)")!
        }
    }

    static func randomBase64URL(bytes: Int) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Base64URL.encode(data)
    }

    static func newLink(kind: ShareList.Kind, now: Date = Date()) -> Link {
        Link(kind: kind, id: randomBase64URL(bytes: 16), key: randomBase64URL(bytes: 32),
             writeSecret: randomBase64URL(bytes: 32), createdAt: now)
    }

    static func aad(id: String) -> Data { Data("thetin-share-v1:\(id)".utf8) }

    static func symmetricKey(_ link: Link) throws -> SymmetricKey {
        guard let raw = Base64URL.decode(link.key), raw.count == 32 else { throw LiveShareError.malformed }
        return SymmetricKey(data: raw)
    }

    static func seal(_ plaintext: Data, for link: Link) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: try symmetricKey(link), nonce: AES.GCM.Nonce(),
                                   authenticating: aad(id: link.id))
        // `combined` is non-nil for the default 12-byte nonce, which is the only one used here.
        guard let combined = box.combined else { throw LiveShareError.malformed }
        return Data([formatVersion]) + combined
    }

    static func open(_ blob: Data, for link: Link) throws -> Data {
        guard blob.count >= 1 + 12 + 16 else { throw LiveShareError.malformed }
        guard blob.first == formatVersion else { throw LiveShareError.unknownFormat }
        let box = try AES.GCM.SealedBox(combined: Data(blob.dropFirst()))
        return try AES.GCM.open(box, using: try symmetricKey(link), authenticating: aad(id: link.id))
    }

    /// `https://<host>/l/<id>#<key>` → (id, key), or nil for anything that isn't a well-formed
    /// living link. Host-agnostic, like the rest of `handleDeepLink`.
    static func parse(_ url: URL) -> (id: String, key: String)? {
        let parts = url.pathComponents   // ["/", "l", "<id>"]
        guard parts.count == 3, parts[1] == "l", let key = url.fragment else { return nil }
        let id = parts[2]
        guard id.count == 22, key.count == 43,
              Base64URL.decode(id)?.count == 16, Base64URL.decode(key)?.count == 32 else { return nil }
        return (id, key)
    }

    /// A received blob → the list, for a link we did NOT create (no write secret needed to read).
    static func openPayload(_ blob: Data, id: String, key: String) throws -> ShareList.Payload {
        let link = Link(kind: .want, id: id, key: key, writeSecret: "", createdAt: Date())
        let plain = try open(blob, for: link)
        return try JSONDecoder().decode(ShareList.Payload.self, from: plain.gunzipped())
    }

    /// GET `/share/<id>`. nil = 404 (revoked or expired). No auth: reading is public by design.
    static func fetch(id: String, base: URL = AppConfig.backupBaseURL,
                      http: HTTPClient = URLSessionHTTPClient()) async throws -> Data? {
        var req = URLRequest(url: base.appendingPathComponent("share").appendingPathComponent(id))
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, res) = try await http.send(req)
        if res.statusCode == 404 { return nil }
        guard (200..<300).contains(res.statusCode) else { throw LiveShareTransportError.status(res.statusCode) }
        return data
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
