import Foundation
import UIKit

/// Your own photographs of the copies you own, on disk.
///
/// One directory per entry: `Application Support/CardPhotos/<entryId>/<uuid>.jpg`. `EntryPhotos`
/// persists FILENAMES, not paths, so relocating the container never invalidates a reference.
///
/// There is deliberately NO per-entry delete. `prune(keeping:)` at launch removes every directory
/// whose entry is gone, which covers entry deletion, a cancelled form, a CSV "Replace collection"
/// and a restore in one mechanism — instead of four call sites that each have to remember.
/// ponytail: orphans therefore live until the next launch. Cheap and invisible; add an eager
/// delete only if photo volume ever makes that matter.
struct PhotoStore: Sendable {
    /// Longest side of a saved photo, in pixels. A 48 MP original is ~12 MB and buys nothing at
    /// 126 pt in a PDF; this lands around 250 KB — which is also what gets mirrored to the
    /// user's own iCloud quota.
    static let maxDimension: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.8

    let root: URL
    /// iCloud mirror target. nil = local only.
    var mirror: BackupStore? = nil

    static func `default`(mirror: BackupStore? = nil) -> PhotoStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PhotoStore(root: base.appendingPathComponent("CardPhotos", isDirectory: true),
                          mirror: mirror)
    }

    func directory(for entryId: String) -> URL {
        root.appendingPathComponent(entryId, isDirectory: true)
    }

    func url(entryId: String, file: String) -> URL {
        directory(for: entryId).appendingPathComponent(file)
    }

    /// Downscale, encode, write. Returns the FILENAME to store on the entry.
    func save(_ image: UIImage, entryId: String) throws -> String {
        let dir = directory(for: entryId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = Self.downscaled(image).jpegData(compressionQuality: Self.jpegQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let name = UUID().uuidString + ".jpg"
        try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        // ⚠️ **Mirrored HERE, not by the caller.** This used to be the caller's job and exactly one
        // of the two callers remembered: the photo-tile capture did, and filing a measured scan
        // (`CollectionModel.adoptedPlate`) did not — so a centring picture written by the scan path
        // existed locally, was referenced by the entry, and was never uploaded. Restore then had
        // nothing to bring back, which is a saved ratio with no picture behind it: the one outcome
        // `EntryCenteringSection` exists to prevent (Tomas, device restore, 2026-08-17).
        //
        // A rule every caller has to remember is a rule that gets forgotten the moment a third
        // caller appears. Saving a photo and keeping it are the same operation.
        //
        // Detached because the copy into the iCloud container is disk work and `save` is called
        // from the UI; `mirrorSweep` is what covers this failing (offline, no container yet).
        let store = self
        Task.detached(priority: .utility) { store.mirrorUp(entryId: entryId, file: name) }
        return name
    }

    func image(entryId: String, file: String) -> UIImage? {
        UIImage(contentsOfFile: url(entryId: entryId, file: file).path)
    }

    /// Remove every directory whose entry id is gone. Best-effort: a failed delete leaves a stale
    /// directory, which costs disk and nothing else.
    func prune(keeping entryIds: Set<String>) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for dir in dirs where !entryIds.contains(dir.lastPathComponent) {
            try? fm.removeItem(at: dir)
        }
    }

    /// Longest side clamped to `maxDimension`, aspect preserved, at scale 1.
    ///
    /// ⚠️ `format.scale = 1` is load-bearing. `UIGraphicsImageRendererFormat.default()` inherits
    /// the SCREEN scale, so on a 3× device the "1600 pt" render would be a 4800 px bitmap and the
    /// downscale would silently do nothing.
    static func downscaled(_ image: UIImage) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension else { return image }
        let ratio = maxDimension / longest
        let size = CGSize(width: (image.size.width * ratio).rounded(),
                          height: (image.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// The production store: local disk plus the user's own iCloud container.
    static func live() -> PhotoStore { .default(mirror: ICloudBackupStore()) }

    // MARK: iCloud mirror
    //
    // Photos ride the BackupStore seam rather than BackupSnapshot: the snapshot is one JSON
    // rewritten on a 5 s debounce, and base64 photos in it would push megabytes on every
    // quantity edit. Every call here is best-effort and never surfaces an error — the same rule
    // BackupService follows for all iCloud failure.
    //
    // ⚠️ Both are blocking file IO. Call them off the main thread.

    private func remoteURL(container: URL, entryId: String, file: String) -> URL {
        container.appendingPathComponent("photos", isDirectory: true)
            .appendingPathComponent(entryId, isDirectory: true)
            .appendingPathComponent(file)
    }

    /// Copy one photo up to `<container>/photos/<entryId>/<file>`.
    func mirrorUp(entryId: String, file: String) {
        guard let mirror, let container = mirror.containerURL() else {
            PhotoDiag.record("mirrorUp", "no iCloud container")
            return
        }
        guard let data = try? Data(contentsOf: url(entryId: entryId, file: file)) else {
            PhotoDiag.record("mirrorUp", "local file missing \(entryId)/\(file)")
            return
        }
        do {
            try mirror.write(data, to: remoteURL(container: container, entryId: entryId, file: file))
            PhotoDiag.record("mirrorUp", "\(entryId)/\(file) \(data.count) bytes")
        } catch {
            PhotoDiag.record("mirrorUp", "FAILED \(entryId)/\(file): \(error)")
        }
    }

    /// Upload every file an entry references that iCloud does not have yet. The mirror image of
    /// `mirrorDown`, and driven by the same `needed` map for the same reason.
    ///
    /// `mirrorUp` at save time is fire-and-forget with no retry, so a photo taken while iCloud was
    /// unavailable — offline, container not yet provisioned, a failed write — was **never uploaded
    /// again, ever**. There was no pass anywhere that noticed. Restore would then bring back an
    /// entry whose photo simply did not exist in the cloud.
    ///
    /// It also repairs data already on disk, which is why it exists rather than just fixing `save`:
    /// every centring picture filed from the scan tray before that fix is sitting locally, unknown
    /// to iCloud, and nothing else would ever send it.
    ///
    /// Cheap to re-run: it only writes what is missing remotely, so the steady state is one
    /// `fileExists` per referenced photo.
    func mirrorSweep(needed: [String: [String]]) {
        guard !needed.isEmpty else { return }
        guard let mirror, let container = mirror.containerURL() else {
            PhotoDiag.record("mirrorSweep", "no iCloud container")
            return
        }
        let fm = FileManager.default
        var pushed = 0, alreadyThere = 0, noLocalCopy = 0
        for (entryId, files) in needed {
            for file in files {
                guard fm.fileExists(atPath: url(entryId: entryId, file: file).path) else {
                    // Normal on a freshly restored device: the entry references a photo this
                    // device has not pulled yet. `mirrorDown` owns that direction.
                    noLocalCopy += 1
                    continue
                }
                let remote = remoteURL(container: container, entryId: entryId, file: file)
                guard !fm.fileExists(atPath: remote.path) else { alreadyThere += 1; continue }
                mirrorUp(entryId: entryId, file: file)
                pushed += 1
            }
        }
        PhotoDiag.record("mirrorSweep",
                         "pushed=\(pushed) alreadyInICloud=\(alreadyThere) localMissing=\(noLocalCopy)")
    }

    /// The files these entries reference, as `entryId → [filename]`. Entries with no photos are
    /// dropped, so an all-photoless collection produces an empty pull.
    static func needed(from entries: [CollectionEntry]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for entry in entries {
            guard let photos = entry.photos, !photos.isEmpty else { continue }
            out[entry.id] = photos.all
        }
        return out
    }

    /// Everything a tin references: its cards' photos and its binders' covers, which are kept in
    /// the same store under the binder's id.
    static func needed(from entries: [CollectionEntry], places: [Place]) -> [String: [String]] {
        var out = needed(from: entries)
        for place in places {
            if let photo = place.cover?.photo { out[place.id] = [photo] }
        }
        return out
    }

    /// Pull the photos `needed` names. Files that already exist locally are left ALONE, so this
    /// is safe to re-run and can never overwrite a newer local capture — which is the point: it
    /// runs after a restore AND at every launch, and the launch pass is what eventually gets a
    /// slow-arriving file.
    ///
    /// `requestDownload` then a coordinated `read` is the same not-yet-local materialisation
    /// dance `BackupService.loadBackup` does.
    ///
    /// ⚠️ **Driven by the entries, never by listing the container.** Listing was the first design
    /// and it failed on precisely the device it exists for: a device that has just restored has
    /// never touched `photos/`, so its metadata has not enumerated yet, `contentsOfDirectory`
    /// throws, and a one-shot pass ends silently — iPad, 2026-08-10, which came out of the restore
    /// without so much as a `CardPhotos` directory. Undownloaded files also enumerate under
    /// placeholder names (`.name.jpg.icloud`), so even a listing that worked would have written
    /// them under names no entry references. A known path needs neither. The tests missed all of
    /// this because their double is a plain temp dir, where enumeration is instant and total.
    func mirrorDown(needed: [String: [String]]) {
        guard !needed.isEmpty else {
            // Recorded, not silent. This returned quietly once and the empty trail read as "the
            // pull never ran" when it had run and found nothing to want (iPad, 2026-08-10).
            PhotoDiag.record("mirrorDown", "no entry references a photo")
            return
        }
        guard let mirror, let container = mirror.containerURL() else {
            PhotoDiag.record("mirrorDown", "no iCloud container")
            return
        }
        let fm = FileManager.default
        var pulled = 0, waiting = 0, had = 0
        for (entryId, files) in needed {
            for file in files {
                let dest = url(entryId: entryId, file: file)
                guard !fm.fileExists(atPath: dest.path) else { had += 1; continue }
                let remote = remoteURL(container: container, entryId: entryId, file: file)
                mirror.requestDownload(remote)
                guard let data = try? mirror.read(remote) else { waiting += 1; continue }
                try? fm.createDirectory(at: directory(for: entryId),
                                        withIntermediateDirectories: true)
                try? data.write(to: dest, options: .atomic)
                pulled += 1
            }
        }
        PhotoDiag.record("mirrorDown", "pulled=\(pulled) local=\(had) notYetInICloud=\(waiting)")
    }
}
