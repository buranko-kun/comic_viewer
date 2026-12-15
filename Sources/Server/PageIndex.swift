import Foundation

/// Fingerprinted archive generations. A request retains its generation while reading files;
/// replacement, eviction, and server shutdown cannot delete a directory still in use.
final class PageIndex: @unchecked Sendable {
    static let shared = PageIndex()
    private let lock = NSLock()
    private final class ArchiveState {
        let fingerprint: ArchiveFingerprint
        let entries: [String]
        var dir: URL
        var retiredDirectories: [URL] = []
        var completedEntries: Set<String> = []
        let lock = NSLock()
        var fullyExtracted: Bool
        init(fingerprint: ArchiveFingerprint, entries: [String], dir: URL, fullyExtracted: Bool = false) {
            self.fingerprint = fingerprint; self.entries = entries; self.dir = dir
            self.fullyExtracted = fullyExtracted
            if fullyExtracted { completedEntries = Set(entries) }
        }
        deinit {
            for directory in retiredDirectories + [dir] { try? FileManager.default.removeItem(at: directory) }
        }
    }
    private var archives: [String: ArchiveState] = [:]
    private var order: [String] = []

    func pageCount(forComicPath path: String, isArchive: Bool) -> Int {
        isArchive ? archiveState(path)?.entries.count ?? 0 : folderPages(path).count
    }

    /// Keep the extraction generation alive until the consumer finishes decoding/reading.
    func withPageFile<T>(forComicPath path: String, isArchive: Bool, index: Int, _ read: (URL) -> T?) -> T? {
        guard isArchive else {
            let pages = folderPages(path)
            return pages.indices.contains(index) ? read(pages[index]) : nil
        }
        guard let state = archiveState(path) else { return nil }
        return withExtendedLifetime(state) {
            guard let file = materialize(state, path: path, index: index) else { return nil }
            return read(file)
        }
    }

    func withAllPageFiles<T>(forComicPath path: String, isArchive: Bool, _ read: ([URL]) -> T?) -> T? {
        guard isArchive else { return read(folderPages(path)) }
        guard let state = archiveState(path) else { return nil }
        return withExtendedLifetime(state) {
            state.lock.lock(); defer { state.lock.unlock() }
            guard unchanged(state, path: path), extractAll(state, path: path) else { return nil }
            let files = state.entries.compactMap { completed($0, state: state) }
            guard files.count == state.entries.count, unchanged(state, path: path) else { return nil }
            return read(files)
        }
    }

    // URL-only conveniences are for short-lived listing callers. File consumers use scoped access.
    func pageFile(forComicPath path: String, isArchive: Bool, index: Int) -> URL? {
        withPageFile(forComicPath: path, isArchive: isArchive, index: index) { $0 }
    }
    func coverFile(forComicPath path: String, isArchive: Bool) -> URL? {
        pageFile(forComicPath: path, isArchive: isArchive, index: 0)
    }
    func allPageFiles(forComicPath path: String, isArchive: Bool) -> [URL] {
        withAllPageFiles(forComicPath: path, isArchive: isArchive) { $0 } ?? []
    }
    func pages(forComicPath path: String, isArchive: Bool) -> [URL] {
        guard isArchive else { return folderPages(path) }
        guard let state = archiveState(path) else { return [] }
        state.lock.lock(); defer { state.lock.unlock() }
        return state.entries.compactMap { ArchiveExtractor.containedURL($0, under: state.dir) }
    }
    func pageKey(forComicPath path: String, isArchive: Bool, index: Int) -> String? {
        if isArchive {
            guard let state = archiveState(path), state.entries.indices.contains(index) else { return nil }
            return state.entries[index]
        }
        let pages = folderPages(path)
        guard pages.indices.contains(index) else { return nil }
        let prefix = URL(fileURLWithPath: path).standardizedFileURL.path + "/"
        return pages[index].path.hasPrefix(prefix) ? String(pages[index].path.dropFirst(prefix.count)) : nil
    }

    private func folderPages(_ path: String) -> [URL] {
        let dir = URL(fileURLWithPath: path)
        let top = FileScanner.scan(dir)
        return top.isEmpty ? FileScanner.scanRecursive(dir) : top
    }
    private func unchanged(_ state: ArchiveState, path: String) -> Bool {
        ArchiveFingerprint(archive: URL(fileURLWithPath: path)) == state.fingerprint
    }
    private func completed(_ entry: String, state: ArchiveState) -> URL? {
        guard state.completedEntries.contains(entry),
              let file = ArchiveExtractor.containedURL(entry, under: state.dir, requireFile: true),
              ArchiveExtractor.fileSize(file) > 0 else { return nil }
        return file
    }
    private func materialize(_ state: ArchiveState, path: String, index: Int) -> URL? {
        state.lock.lock(); defer { state.lock.unlock() }
        guard state.entries.indices.contains(index), unchanged(state, path: path) else { return nil }
        let entry = state.entries[index]
        if let file = completed(entry, state: state) { return file }
        let success = ArchiveExtractor.extractEntries(URL(fileURLWithPath: path), [entry], into: state.dir)
        guard unchanged(state, path: path) else { return nil }
        if success {
            state.completedEntries.insert(entry)
            if let file = completed(entry, state: state) { return file }
            state.completedEntries.remove(entry)
        }
        // Failed tools can leave nonempty, corrupt output. It is never published or reused.
        if let partial = ArchiveExtractor.containedURL(entry, under: state.dir, requireFile: true) {
            try? FileManager.default.removeItem(at: partial)
        }
        guard extractAll(state, path: path), unchanged(state, path: path) else { return nil }
        return completed(entry, state: state)
    }
    private func extractAll(_ state: ArchiveState, path: String) -> Bool {
        if state.fullyExtracted { return true }
        guard let staging = try? TemporaryWorkStore.shared.makeURL(directory: true) else { return false }
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: staging) } }
        guard ArchiveExtractor.extractAllInto(URL(fileURLWithPath: path), dir: staging),
              state.entries.allSatisfy({ entry in
                  guard let file = ArchiveExtractor.containedURL(entry, under: staging, requireFile: true) else { return false }
                  return ArchiveExtractor.fileSize(file) > 0
              }), unchanged(state, path: path) else { return false }
        // Retain the old directory for any consumer already decoding one of its pages.
        state.retiredDirectories.append(state.dir)
        state.dir = staging
        state.completedEntries = Set(state.entries)
        state.fullyExtracted = true
        committed = true
        return true
    }

    private func archiveState(_ path: String) -> ArchiveState? {
        // Serialize creation; individual page extraction uses the generation's own lock.
        lock.lock(); defer { lock.unlock() }
        let archive = URL(fileURLWithPath: path)
        guard let fingerprint = ArchiveFingerprint(archive: archive) else {
            archives[path] = nil; order.removeAll { $0 == path }; return nil
        }
        if let state = archives[path], state.fingerprint == fingerprint {
            order.removeAll { $0 == path }; order.append(path)
            return state
        }
        archives[path] = nil; order.removeAll { $0 == path }
        let state: ArchiveState
        if let listing = ArchiveExtractor.list(archive) {
            let entries = listing.entries.filter {
                SupportedTypes.extensions.contains(($0 as NSString).pathExtension.lowercased())
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            guard !entries.isEmpty,
                  let dir = try? TemporaryWorkStore.shared.makeURL(directory: true) else { return nil }
            state = ArchiveState(fingerprint: fingerprint, entries: entries, dir: dir)
        } else {
            guard let dir = ArchiveExtractor.extract(archive) else { return nil }
            let prefix = dir.standardizedFileURL.path + "/"
            let entries = FileScanner.scanRecursive(dir).map { String($0.standardizedFileURL.path.dropFirst(prefix.count)) }
            state = ArchiveState(fingerprint: fingerprint, entries: entries, dir: dir, fullyExtracted: true)
            guard !entries.isEmpty else { return nil }
        }
        guard unchanged(state, path: path) else { return nil }
        archives[path] = state; order.append(path)
        while order.count > 8 { archives[order.removeFirst()] = nil }
        return state
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        archives.removeAll(); order.removeAll()
    }
}
