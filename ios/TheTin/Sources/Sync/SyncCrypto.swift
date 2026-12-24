import CryptoKit
import Foundation

/// The crypto half of encrypted sync (SYNC.md). Everything the server ever receives is derived
/// here from one random 256-bit **root key** that exists only on the person's devices and in the
/// recovery code they wrote down.
///
/// ## Derivation (HKDF-SHA256, salt "thetin-sync-v1")
///
///     space = HKDF(root, info "space", 32)   → base64url, the storage label on the Worker
///     auth  = HKDF(root, info "auth", 32)    → base64url, sent as X-Sync-Auth (server keeps SHA-256)
///     enc   = HKDF(root, info "enc", 32)     → AES-256-GCM key, never sent anywhere
///
/// Separate subkeys mean the two values that do reach the server (space, auth) say nothing about
/// `enc`: HKDF outputs are independent, so the server holding both still cannot decrypt.
///
/// ## Wire format v1 (an Android client must match this byte for byte)
///
///     blob      = 0x01 || nonce(12) || ciphertext || tag(16)        // = 0x01 || SealedBox.combined
///     AAD       = UTF-8 "thetin-sync-v1:" + space + "/" + objectName
///     plaintext = gzip(JSON SyncDocument, sorted keys)
///
/// The AAD binds each blob to its slot, so the server cannot swap one device's segment into
/// another's name, or replay an old snapshot under a segment name, without failing the tag.
enum SyncCrypto {
    static let formatVersion: UInt8 = 0x01
    static let salt = Data("thetin-sync-v1".utf8)

    enum SyncCryptoError: Error, Equatable { case malformed, unknownFormat }

    struct Keys {
        let space: String
        let auth: String
        let enc: SymmetricKey
    }

    static func newRootKey() -> Data {
        var data = Data(count: 32)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return data
    }

    static func derive(root: Data) -> Keys {
        let ikm = SymmetricKey(data: root)
        func sub(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data(label.utf8), outputByteCount: 32)
        }
        func b64(_ k: SymmetricKey) -> String { k.withUnsafeBytes { Base64URL.encode(Data($0)) } }
        return Keys(space: b64(sub("space")), auth: b64(sub("auth")), enc: sub("enc"))
    }

    static func aad(space: String, name: String) -> Data { Data("thetin-sync-v1:\(space)/\(name)".utf8) }

    static func seal(_ plaintext: Data, name: String, keys: Keys) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: keys.enc, nonce: AES.GCM.Nonce(),
                                   authenticating: aad(space: keys.space, name: name))
        guard let combined = box.combined else { throw SyncCryptoError.malformed }
        return Data([formatVersion]) + combined
    }

    static func open(_ blob: Data, name: String, keys: Keys) throws -> Data {
        guard blob.count >= 1 + 12 + 16 else { throw SyncCryptoError.malformed }
        guard blob.first == formatVersion else { throw SyncCryptoError.unknownFormat }
        let box = try AES.GCM.SealedBox(combined: Data(blob.dropFirst()))
        return try AES.GCM.open(box, using: keys.enc, authenticating: aad(space: keys.space, name: name))
    }
}

/// The printable recovery code: the root key, plus a 2-byte checksum, in Crockford base32.
///
///     34 bytes = root(32) || SHA-256(root)[0..<2]   → 55 symbols, shown as 11 groups of 5
///
/// Crockford because it is the alphabet built for people copying by hand: no I, L, O or U, and the
/// decoder reads I/L as 1 and O as 0, so the commonest misreadings still decode. The checksum turns
/// a typo into "that code isn't right" instead of silently joining an empty, different space.
///
/// ⚠️ The format is one of SYNC.md's open questions (Tomas's call). This is a reasonable default,
/// versioned by its length: a future format with a different length cannot be confused with it.
enum RecoveryCode {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let groupSize = 5
    static let symbolCount = 55

    static func encode(root: Data) -> String {
        precondition(root.count == 32)
        let bytes = [UInt8](root + SHA256.hash(data: root).prefix(2))
        var out: [Character] = []
        var buffer = 0, bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[(buffer >> bits) & 31]) }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return stride(from: 0, to: out.count, by: groupSize)
            .map { String(out[$0..<min($0 + groupSize, out.count)]) }
            .joined(separator: "-")
    }

    /// nil for anything that isn't a valid code: wrong length, a symbol outside the alphabet, or a
    /// checksum mismatch. Spaces, dashes and case are ignored.
    static func decode(_ text: String) -> Data? {
        var values: [Int] = []
        for ch in text.uppercased() {
            if ch == " " || ch == "-" || ch == "\n" { continue }
            let mapped: Character = ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch
            guard let v = alphabet.firstIndex(of: mapped) else { return nil }
            values.append(v)
        }
        guard values.count == symbolCount else { return nil }
        var bytes: [UInt8] = []
        var buffer = 0, bits = 0
        for v in values {
            buffer = (buffer << 5) | v; bits += 5
            if bits >= 8 { bits -= 8; bytes.append(UInt8((buffer >> bits) & 0xFF)) }
            buffer &= (1 << bits) - 1
        }
        guard bytes.count == 34 else { return nil }
        let root = Data(bytes[0..<32])
        guard Data(bytes[32..<34]) == Data(SHA256.hash(data: root).prefix(2)) else { return nil }
        return root
    }
}
