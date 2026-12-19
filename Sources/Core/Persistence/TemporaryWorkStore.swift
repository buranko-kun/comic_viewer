import Foundation
import Darwin

/// Disposable work only. A process-held lease distinguishes abandoned runs from other live
/// instances. Same-volume staging paths are recorded before creating/writing them.
final class TemporaryWorkStore: @unchecked Sendable {
    private struct ExternalWork: Codable, Equatable {
        var url: URL
        var volumeUUID: String?
    }
    static let shared = TemporaryWorkStore()
    let root: URL
    private let lock = NSLock()
    private var session: URL?
    private var lease: Int32 = -1
    private var external: [ExternalWork] = []

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("ComicViewer-Work", isDirectory: true)) {
        self.root = root
    }

    deinit { if lease >= 0 { Darwin.close(lease) } }

    func makeURL(beside parent: URL? = nil, extension ext: String = "", directory: Bool = false) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        try startLocked()
        let name = (parent == nil ? "" : ".ComicViewer-work-") + UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
        let url = (parent ?? session!).appendingPathComponent(name, isDirectory: directory)
        if let parent {
            let volumeUUID = try? parent.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            external.append(ExternalWork(url: url, volumeUUID: volumeUUID ?? nil))
            do { try writeJournalLocked() }
            catch { external.removeLast(); throw error }
        }
        if directory {
            do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
            catch { if parent != nil { releaseLocked(url) }; throw error }
        }
        return url
    }

    /// Retire a staging path after it has been moved or deleted, keeping the journal bounded.
    func release(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        releaseLocked(url)
    }

    private func releaseLocked(_ url: URL) {
        let oldCount = external.count
        external.removeAll { $0.url.standardizedFileURL == url.standardizedFileURL }
        guard external.count != oldCount else { return }
        try? writeJournalLocked()
    }

    private func writeJournalLocked() throws {
        guard let session else { throw CocoaError(.fileNoSuchFile) }
        let journal = session.appendingPathComponent("external.json")
        if external.isEmpty { try? FileManager.default.removeItem(at: journal) }
        else { try JSONEncoder().encode(external).write(to: journal, options: .atomic) }
    }

    /// Called at launch before reader/download work. A locked session is always skipped.
    @discardableResult func removeAbandoned() -> Int {
        lock.lock(); defer { lock.unlock() }
        return removeAbandonedLocked()
    }

    private func startLocked() throws {
        guard session == nil else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Self.owned(root, type: .typeDirectory) else { throw CocoaError(.fileWriteNoPermission) }
        _ = removeAbandonedLocked()
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(folder.appendingPathComponent("lease").path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { try? fm.removeItem(at: folder); throw CocoaError(.fileWriteUnknown) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd); try? fm.removeItem(at: folder); throw CocoaError(.fileWriteUnknown)
        }
        lease = fd
        session = folder
    }

    private func removeAbandonedLocked() -> Int {
        let fm = FileManager.default
        guard Self.owned(root, type: .typeDirectory),
              let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return 0 }
        var removed = 0
        for folder in folders {
            guard UUID(uuidString: folder.lastPathComponent) != nil, folder != session,
                  Self.owned(folder, type: .typeDirectory) else { continue }
            let file = folder.appendingPathComponent("lease")
            guard Self.owned(file, type: .typeRegular) else { continue }
            let fd = Darwin.open(file.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }
            var failed = false
            let journal = folder.appendingPathComponent("external.json")
            if fm.fileExists(atPath: journal.path) {
                guard Self.owned(journal, type: .typeRegular),
                      let bytes = try? Data(contentsOf: journal), bytes.count <= 5_000_000,
                      let records = Self.decodeJournal(bytes) else { continue }
                for record in records {
                    let url = record.url
                    // A damaged record must never turn cleanup into deletion of a finished book.
                    guard Self.isStagingURL(url) else { failed = true; continue }
                    guard Self.sameVolumeIsAvailable(for: record) else { failed = true; continue }
                    if fm.fileExists(atPath: url.path) {
                        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                        let type: FileAttributeType? = values?.isDirectory == true ? .typeDirectory
                            : values?.isRegularFile == true ? .typeRegular : nil
                        guard let type, Self.owned(url, type: type) else { failed = true; continue }
                        do { try fm.removeItem(at: url) } catch { failed = true }
                    } else if let parent = try? fm.attributesOfItem(atPath: url.deletingLastPathComponent().path),
                              parent[.type] as? FileAttributeType == .typeDirectory {
                        // fileExists returns false for inaccessible paths too. Enumerate the
                        // verified-volume parent to distinguish absence from a failed lookup.
                        guard let names = try? fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) else {
                            failed = true; continue
                        }
                        if names.contains(url.lastPathComponent) { failed = true }
                    }
                }
            }
            guard !failed else { continue } // Keep the journal so a later launch can retry deletion.
            do { try fm.removeItem(at: folder); removed += 1 } catch { }
        }
        return removed
    }

    static func isStagingURL(_ url: URL) -> Bool {
        guard url.isFileURL, url.lastPathComponent.hasPrefix(".ComicViewer-work-") else { return false }
        let name = String(url.lastPathComponent.dropFirst(".ComicViewer-work-".count))
        return UUID(uuidString: name) != nil || UUID(uuidString: (name as NSString).deletingPathExtension) != nil
    }

    private static func decodeJournal(_ bytes: Data) -> [ExternalWork]? {
        if let records = try? JSONDecoder().decode([ExternalWork].self, from: bytes) { return records }
        // Older versions stored bare paths. Preserve an unresolved old record until that exact
        // path is visible again; without a saved volume ID we cannot prove a mount is the same.
        return try? JSONDecoder().decode([URL].self, from: bytes).map { ExternalWork(url: $0, volumeUUID: nil) }
    }

    private static func sameVolumeIsAvailable(for record: ExternalWork) -> Bool {
        let fm = FileManager.default
        var ancestor = record.url.deletingLastPathComponent().standardizedFileURL
        while true {
            if let values = try? ancestor.resourceValues(forKeys: [.volumeUUIDStringKey]),
               let currentUUID = values.volumeUUIDString {
                guard let expectedUUID = record.volumeUUID else {
                    return fm.fileExists(atPath: record.url.path)
                }
                return currentUUID == expectedUUID
            }
            let parent = ancestor.deletingLastPathComponent()
            if parent == ancestor { return false }
            ancestor = parent
        }
    }

    private static func owned(_ url: URL, type: FileAttributeType) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return a[.type] as? FileAttributeType == type && (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }
}
