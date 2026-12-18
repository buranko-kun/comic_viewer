import Foundation
import CryptoKit

/// Central on-disk location for the app's data, under
/// `~/Library/Application Support/ComicViewer/`:
///   • `state/<sha256(comicKey)>.json` — one `ComicState` per comic (chapters, resume, rotation)
///   • `library.json`                  — the configured library folders
///
/// A comic's **key** is its canonical filesystem path (the leaf image folder, or the archive
/// file). Hashing it keeps filenames flat and safe; the `path` inside each `ComicState` keeps
/// the file human-readable.
enum CentralStore {
    static let appName = "ComicViewer"

    static var baseDir: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent(appName, isDirectory: true)
    }
    static var stateDir: URL { baseDir.appendingPathComponent("state", isDirectory: true) }
    static var libraryConfigURL: URL { baseDir.appendingPathComponent("library.json") }

    /// Create the base/state directories if needed (cheap, idempotent).
    static func ensureDirs() {
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    }

    /// Local keys stay stable across upgrades. Online identities retain the host, query and
    /// fragment because sources can use any of them to distinguish issues.
    static func key(for url: URL) -> String {
        if url.isFileURL { return url.standardizedFileURL.path }
        return "online:v1:" + url.absoluteString
    }

    /// Copy a legacy online state only when its saved page proves which retained issue owns it.
    /// Keep the original file for backups and older installations.
    static func migrateOnlineStates(_ issues: [RemoteReadingHistory.ReadIssue], directory: URL) {
        let groups = Dictionary(grouping: issues) { issue in
            URL(string: issue.key)?.standardizedFileURL.path ?? ""
        }
        for (legacyKey, candidates) in groups where !legacyKey.isEmpty {
            let oldURL = directory.appendingPathComponent(sha256(legacyKey) + ".json")
            guard let data = try? Data(contentsOf: oldURL),
                  var state = try? JSONDecoder().decode(ComicState.self, from: data),
                  let lastPage = state.lastPage else { continue }
            let owners = candidates.filter { issue in
                issue.pages.contains(lastPage) || (issue.pageResources ?? []).contains { $0.url.absoluteString == lastPage }
            }
            guard owners.count == 1, let issue = owners.first, let url = URL(string: issue.key) else { continue }
            let newKey = key(for: url)
            let destination = directory.appendingPathComponent(sha256(newKey) + ".json")
            let marker = directory.appendingPathComponent(sha256(newKey) + ".online-migrated")
            guard !FileManager.default.fileExists(atPath: marker.path),
                  !FileManager.default.fileExists(atPath: destination.path) else { continue }
            state.path = newKey
            guard let encoded = try? JSONEncoder().encode(state) else { continue }
            do {
                try encoded.write(to: destination, options: .atomic)
                try Data().write(to: marker, options: .atomic)
                if let attributes = try? FileManager.default.attributesOfItem(atPath: oldURL.path),
                   let modified = attributes[.modificationDate] {
                    try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
                }
            } catch { continue }
        }
    }

    /// Where a comic's state file lives, given its key.
    static func stateURL(for comicKey: String) -> URL {
        ensureDirs()
        return stateDir.appendingPathComponent(sha256(comicKey) + ".json")
    }

    static func migrateOnlineState(from oldKey: String, to newKey: String, directory: URL) {
        guard oldKey != newKey else { return }
        let source = directory.appendingPathComponent(sha256(oldKey) + ".json")
        let destination = directory.appendingPathComponent(sha256(newKey) + ".json")
        let marker = directory.appendingPathComponent(sha256(newKey) + ".online-migrated")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            try? Data().write(to: marker, options: .atomic)
            return
        }
        guard let data = try? Data(contentsOf: source),
              var state = try? JSONDecoder().decode(ComicState.self, from: data) else { return }
        state.path = newKey
        do {
            try JSONEncoder().encode(state).write(to: destination, options: .atomic)
            try Data().write(to: marker, options: .atomic)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
               let modified = attributes[.modificationDate] {
                try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
            }
        } catch { return }
    }

    static func sha256(_ s: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(s.utf8)) {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Per-comic state

    /// Read a comic's saved state (chapters/resume/rotation), or nil if none.
    static func loadState(forKey comicKey: String) -> ComicState? {
        guard let data = try? Data(contentsOf: stateURL(for: comicKey)) else { return nil }
        return try? JSONDecoder().decode(ComicState.self, from: data)
    }

    /// When a comic was last read — the state file's modification time (nil if never opened).
    /// Used to order the library's "Continue Reading" shelf by recency.
    static func lastReadDate(forKey comicKey: String) -> Date? {
        ensureDirs() // Preserve the existing state-directory setup side effect.
        return lastReadDate(forKey: comicKey, stateDirectory: stateDir)
    }

    /// Resolve from an explicit state directory for isolated callers and tests.
    static func lastReadDate(forKey comicKey: String, stateDirectory: URL) -> Date? {
        let url = stateDirectory.appendingPathComponent(sha256(comicKey) + ".json")
        if let data = try? Data(contentsOf: url),
           let state = try? JSONDecoder().decode(ComicState.self, from: data) {
            if state.readingQualified == false { return nil }
            if let date = state.lastReadAt { return date }
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: - Library config

    private struct LibraryConfig: Codable { var folders: [String] }

    static func loadLibraryFolders() -> [URL] {
        guard let data = try? Data(contentsOf: libraryConfigURL),
              let cfg = try? JSONDecoder().decode(LibraryConfig.self, from: data) else { return [] }
        return cfg.folders.map { URL(fileURLWithPath: $0) }
    }

    static func saveLibraryFolders(_ urls: [URL]) {
        ensureDirs()
        let cfg = LibraryConfig(folders: urls.map { $0.standardizedFileURL.path })
        if let data = try? JSONEncoder().encode(cfg) {
            try? data.write(to: libraryConfigURL, options: .atomic)
        }
    }

    // MARK: - Hidden comics (removed from the library but left on disk)

    static var hiddenConfigURL: URL { baseDir.appendingPathComponent("hidden.json") }

    /// Standardized paths the user removed from the library — filtered out of every scan so they
    /// stay gone even though their files remain in a scanned folder.
    static func loadHiddenPaths() -> Set<String> {
        guard let data = try? Data(contentsOf: hiddenConfigURL),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(arr)
    }

    static func saveHiddenPaths(_ paths: Set<String>) {
        ensureDirs()
        if let data = try? JSONEncoder().encode(Array(paths).sorted()) {
            try? data.write(to: hiddenConfigURL, options: .atomic)
        }
    }
}
