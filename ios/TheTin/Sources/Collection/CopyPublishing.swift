import CryptoKit
import Foundation
import Gzip

/// Per-card publishing (COPIES.md §4, decided by Tomas 2026-12-23: "only if I publish it").
///
/// A card with a copy ID can be **published**: its public record is uploaded so that anyone who
/// scans its label sees it. Unpublished cards stay on the phone. Off by default, per card, undoable.
///
/// ## How a label printed BEFORE publishing starts working without a reprint
///
/// When a copy ID is issued, a **record link** is minted with it — a random object id, a random
/// key and a write secret — and the label's QR carries `i=<copyId>` plus `#r=<id>.<key>` in the
/// fragment. Until the card is published, `/copy/<id>` is a 404 and the scan opens the ordinary
/// card page, as labels always have. Publishing uploads to that same id, so the same sticker now
/// shows the record. Unpublishing deletes it, and the sticker goes back to the ordinary page.
///
/// ## Who can read a published record
///
/// Only someone holding the label (or its link): the record is AES-256-GCM sealed under the key in
/// the fragment, which browsers never send. Typing `TT-7K3M-Q9XD` into a search box finds nothing,
/// and the server holds ciphertext under a random id. Same construction as living share links
/// (`LiveShare`), with its own AAD so a blob can't cross between the two.
///
/// ## What a record says — and what it never does
///
/// `CopyRecord` is the whole public surface. Deliberately absent: where the card is kept (a public
/// page locating a valuable card is a burglary aid), what was paid, who it came from, private
/// notes, photos (we host no user images — SYNC.md), and sale details.
enum CopyPublishing {
    /// Settings → Card labels → "Copy IDs". Off by default (COPIES.md §4): no card gets an ID
    /// until the owner turns this on, and even then nothing is published until they say so per card.
    static let idsEnabledKey = "copyIDsEnabled"
    static var idsEnabled: Bool { UserDefaults.standard.bool(forKey: idsEnabledKey) }

    /// Which copies a label run gives an ID to: single cards without one. A ×3 row is three
    /// interchangeable cards on one record, so it can't carry "it is THIS card".
    static func needingID(_ entries: [CollectionEntry]) -> [CollectionEntry] {
        entries.filter { !$0.isSold && $0.qty == 1 && $0.copyId == nil }
    }

    /// Re-upload an unchanged record after this long so the 400-day expiry (`COPY_TTL_DAYS`) only
    /// ever claims records whose phone is gone.
    static let refreshAfter: TimeInterval = 300 * 24 * 60 * 60
    static let formatVersion: UInt8 = 0x01

    enum PublishError: Error, Equatable { case noCopyID, malformed, unknownFormat }

    /// Issue an ID (and its record link) for a copy that doesn't have one. Idempotent.
    static func issueID(_ entry: CollectionEntry, now: Date = Date()) -> CollectionEntry {
        var e = entry
        if e.copyId == nil { e.copyId = CopyID.make() }
        if e.copyLink == nil {
            e.copyLink = CopyLink(id: LiveShare.randomBase64URL(bytes: 16),
                                  key: LiveShare.randomBase64URL(bytes: 32),
                                  writeSecret: LiveShare.randomBase64URL(bytes: 32))
        }
        return e
    }

    static func aad(id: String) -> Data { Data("thetin-copy-v1:\(id)".utf8) }

    static func seal(_ record: CopyRecord, link: CopyLink) throws -> Data {
        guard let raw = Base64URL.decode(link.key), raw.count == 32 else { throw PublishError.malformed }
        let box = try AES.GCM.seal(try record.encoded(), using: SymmetricKey(data: raw), nonce: AES.GCM.Nonce(),
                                   authenticating: aad(id: link.id))
        guard let combined = box.combined else { throw PublishError.malformed }
        return Data([formatVersion]) + combined
    }

    static func open(_ blob: Data, id: String, key: String) throws -> CopyRecord {
        guard blob.count >= 1 + 12 + 16 else { throw PublishError.malformed }
        guard blob.first == formatVersion else { throw PublishError.unknownFormat }
        guard let raw = Base64URL.decode(key), raw.count == 32 else { throw PublishError.malformed }
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: Data(blob.dropFirst())),
                                     using: SymmetricKey(data: raw), authenticating: aad(id: id))
        return try JSONDecoder().decode(CopyRecord.self, from: plain.gunzipped())
    }

    /// The public record for a copy. `pulledFrom` is the sealed product's display name, when the
    /// copy was pulled from one in this tin.
    static func record(for e: CollectionEntry, cardName: String?, setName: String?,
                       pulledFrom: String?, now: Date = Date()) throws -> CopyRecord {
        guard let copyId = e.copyId else { throw PublishError.noCopyID }
        let day = CopyRecord.day
        let history = CopyTimeline.publishable(e)
        // A card added to the app years after it was pulled usually has its acquisition written
        // in by hand, not in the entry's own fields — the record's summary follows that too.
        let hand = CopyTimeline.handAcquisition(e)
        return CopyRecord(i: copyId, c: e.cardId, n: cardName, s: setName,
                          p: e.variant, d: e.condition,
                          g: e.gradeValue.map { String($0.rawValue.dropFirst(3)) },
                          gr: e.graderValue?.rawValue, gl: e.gradeLabel, cert: e.certNumber,
                          via: e.acquiredVia ?? hand?.via, from: pulledFrom,
                          on: (e.acquiredAt ?? hand?.at).map(day), pub: day(now),
                          d0: CopyTimeline.conditionAtAcquisition(e).flatMap { $0 == e.condition ? nil : $0 },
                          h: history.isEmpty ? nil : history)
    }
}

extension CopyPublishing {
    /// GET `/copy/<id>`. nil = 404: never published, unpublished, or expired — the label then
    /// just opens the card. No auth: reading is public by design; the key never leaves the phone.
    static func fetch(id: String, base: URL = AppConfig.backupBaseURL,
                      http: HTTPClient = URLSessionHTTPClient()) async throws -> Data? {
        var req = URLRequest(url: base.appendingPathComponent("copy").appendingPathComponent(id))
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, res) = try await http.send(req)
        if res.statusCode == 404 { return nil }
        guard (200..<300).contains(res.statusCode) else { throw LiveShareTransportError.status(res.statusCode) }
        return data
    }

    /// The record a scanned label points at, or nil. Checked against the label itself: a record
    /// that names another copy or card isn't shown, whatever key opened it.
    static func lookUp(_ payload: LabelPayload,
                       fetch: (String) async throws -> Data? = { try await CopyPublishing.fetch(id: $0) }) async -> CopyRecord? {
        guard let link = payload.record,
              let blob = try? await fetch(link.id),
              let record = try? open(blob, id: link.id, key: link.key),
              record.c == payload.cardId,
              payload.copyId == nil || payload.copyId == record.i else { return nil }
        return record
    }
}

/// Everything this phone needs to publish, update or unpublish one copy's record. Lives on the
/// entry, so it moves with the card through backup and sync — a restored phone can still
/// unpublish. The write secret is the only proof of ownership the server knows.
struct CopyLink: Equatable, Codable {
    /// 16 random bytes, base64url: the server object name (`/copy/<id>`).
    var id: String
    /// 32 random bytes, base64url: in the label's QR fragment, never sent to our server.
    var key: String
    /// 32 random bytes, base64url: sent as `X-Share-Write`; never printed.
    var writeSecret: String
    /// When the current record last reached the server. nil = not published.
    var publishedAt: Date? = nil
    /// SHA-256 of the last published plaintext, so an unchanged record isn't re-uploaded.
    var publishedDigest: String? = nil

    var isPublished: Bool { publishedAt != nil }
    /// The QR fragment: `r=<id>.<key>`.
    var fragment: String { "r=\(id).\(key)" }

    static func parse(fragment: String?) -> (id: String, key: String)? {
        guard let f = fragment, f.hasPrefix("r=") else { return nil }
        let parts = f.dropFirst(2).split(separator: ".")
        guard parts.count == 2, parts[0].count == 22, parts[1].count == 43,
              Base64URL.decode(String(parts[0]))?.count == 16, Base64URL.decode(String(parts[1]))?.count == 32
        else { return nil }
        return (String(parts[0]), String(parts[1]))
    }
}

/// The published record. Short keys, mirrored by `site/assets/copy-record.js` — change both or
/// neither. Condition and grade are the OWNER'S statement; the page says so.
struct CopyRecord: Codable, Equatable {
    var v = 1
    var i: String            // copy ID, "TT-7K3M-Q9XD"
    var c: String            // card id
    var n: String?           // card name
    var s: String?           // set name
    var p: String?           // printing (CardVariant rawValue)
    var d: String?           // condition, owner's opinion: NM/LP/MP/HP/DMG
    var g: String?           // grade number "1"…"10", when slabbed
    var gr: String?          // grader (GradingCompany rawValue)
    var gl: String?          // the grader's own label: "9.5", "Pristine 10 · 994"
    var cert: String?        // slab cert number
    var via: String?         // AcquiredVia: pulled / bought / traded / gift
    var from: String?        // sealed product it was pulled from
    var on: String?          // acquired, yyyy-MM-dd
    var pub: String          // published, yyyy-MM-dd
    var d0: String? = nil    // condition when acquired, when it differs from `d` now
    /// The copy's public history (`CopyTimeline.publishable`): how and when it was got, grading
    /// sends and results, and condition changes. Never moves, notes, prices, sellers or sales.
    var h: [Event]? = nil

    struct Event: Codable, Equatable {
        var k: String         // acquired / sent / graded / condition
        var at: String        // yyyy-MM-dd
        var gr: String? = nil // grader
        var g: String? = nil  // grade number
        var gl: String? = nil // grader's own label
        var d: String? = nil  // condition at the time
        var via: String? = nil // acquired: pulled / bought / traded / gift
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return try e.encode(self).gzipped()
    }
}

/// `/copy/<id>` on the tin-backup Worker — the share route under its own prefix and lifetime.
protocol CopyPublishTransport {
    func upload(_ blob: Data, link: CopyLink) async throws
    func remove(_ link: CopyLink) async throws
}

struct WorkerCopyPublishTransport: CopyPublishTransport {
    var baseURL: URL = AppConfig.backupBaseURL
    var http: HTTPClient = URLSessionHTTPClient()
    var appCheckToken: @Sendable (Bool) async -> String? = { await StorageAuth.appCheckToken(forcingRefresh: $0) }

    private func request(_ link: CopyLink, method: String) -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("copy").appendingPathComponent(link.id))
        req.httpMethod = method
        req.setValue(link.writeSecret, forHTTPHeaderField: "X-Share-Write")
        return req
    }

    func upload(_ blob: Data, link: CopyLink) async throws {
        for refresh in [false, true] {
            guard let token = await appCheckToken(refresh) else { throw LiveShareTransportError.noAppCheck }
            var req = request(link, method: "PUT")
            req.setValue(token, forHTTPHeaderField: "X-Firebase-AppCheck")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = blob
            let (_, res) = try await http.send(req)
            if (200..<300).contains(res.statusCode) { return }
            if res.statusCode == 401 && !refresh { continue }
            throw LiveShareTransportError.status(res.statusCode)
        }
    }

    /// No App Check, like share revocation: unpublishing must work when attestation doesn't.
    func remove(_ link: CopyLink) async throws {
        let (_, res) = try await http.send(request(link, method: "DELETE"))
        guard (200..<300).contains(res.statusCode) || res.statusCode == 404 else {
            throw LiveShareTransportError.status(res.statusCode)
        }
    }
}

/// Publish / update / unpublish one copy. Pure over the transport: returns the updated entry,
/// which the caller saves. Nothing is written to the entry if the network step fails.
struct CopyPublisher {
    var transport: CopyPublishTransport = WorkerCopyPublishTransport()
    var now: () -> Date = { Date() }

    /// Publish, or re-publish if the record changed or is getting old. Issues an ID if needed.
    func publish(_ entry: CollectionEntry, cardName: String?, setName: String?,
                 pulledFrom: String?) async throws -> CollectionEntry {
        var e = CopyPublishing.issueID(entry, now: now())
        let record = try CopyPublishing.record(for: e, cardName: cardName, setName: setName,
                                               pulledFrom: pulledFrom, now: now())
        var link = e.copyLink!
        // Compare without the publish date, or every call would look like a change.
        var stable = record; stable.pub = ""
        let digest = LiveShare.digest(try stable.encoded().gunzipped())
        if link.publishedDigest == digest, let at = link.publishedAt,
           now().timeIntervalSince(at) < CopyPublishing.refreshAfter { return e }
        try await transport.upload(try CopyPublishing.seal(record, link: link), link: link)
        link.publishedAt = now()
        link.publishedDigest = digest
        e.copyLink = link
        return e
    }

    /// Take the record down. The ID and the label stay valid — publishing again reuses them, so a
    /// sticker already on a slab starts working again without a reprint.
    func unpublish(_ entry: CollectionEntry) async throws -> CollectionEntry {
        guard var link = entry.copyLink, link.isPublished else { return entry }
        try await transport.remove(link)
        link.publishedAt = nil
        link.publishedDigest = nil
        var e = entry
        e.copyLink = link
        return e
    }
}
