import Foundation
import Observation
import ImageIO
import UniformTypeIdentifiers

/// Permanent, app-owned copies of plugin issues. Only complete downloads are published.
/// Source/page identities stay unchanged so streamed and offline reading share their state.
@MainActor
@Observable
final class OfflineComicStore {
    static let shared = OfflineComicStore()

    struct Entry: Codable, Identifiable, Sendable, Equatable {
        let comic: RemoteComic
        let resources: [PluginResourceRequest]
        let filenames: [String]
        let savedAt: Date
        var id: String { Self.identity(comic) }
        static func identity(_ comic: RemoteComic) -> String {
            CentralStore.sha256((comic.sourceID ?? "") + "|" + (comic.pageURL?.absoluteString ?? comic.id))
        }
    }

    enum StoreError: LocalizedError {
        case invalidIssue, incomplete, invalidImage, unsafePath
        var errorDescription: String? {
            switch self {
            case .invalidIssue: return "This item does not contain readable issue pages."
            case .incomplete: return "The offline copy is incomplete. Download it again."
            case .invalidImage: return "A downloaded page is not a readable image."
            case .unsafePath: return "The offline copy is outside the app's offline folder."
            }
        }
    }

    private(set) var revision = 0
    private struct Reference: Hashable {
        let source: String?
        let page: String
        init(_ comic: RemoteComic) {
            source = comic.sourceID
            page = comic.id
        }
    }
    private(set) var entries: [Entry] = [] {
        didSet {
            byReference = Dictionary(entries.map { (Reference($0.comic), $0) }, uniquingKeysWith: { first, _ in first })
            entryFolders = Dictionary(entries.map { (Reference($0.comic), directory.appendingPathComponent($0.id, isDirectory: true)) },
                                      uniquingKeysWith: { first, _ in first })
            revision &+= 1
        }
    }
    @ObservationIgnored private var byReference: [Reference: Entry] = [:]
    @ObservationIgnored private var entryFolders: [Reference: URL] = [:]
    let directory: URL

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
         .appendingPathComponent("ComicViewer/Offline", isDirectory: true)) {
        self.directory = directory.standardizedFileURL
        reload()
    }

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        entries = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.id == folder.lastPathComponent, Self.valid(entry, in: folder) else { return nil }
            return entry
        }.sorted { $0.savedAt > $1.savedAt }
    }

    func entry(for comic: RemoteComic) -> Entry? {
        guard let entry = displayEntry(for: comic), Self.valid(entry, in: folder(for: entry)) else { return nil }
        return entry
    }

    func entry(for url: URL) -> Entry? {
        guard let entry = displayEntry(for: url), Self.valid(entry, in: folder(for: entry)) else { return nil }
        return entry
    }

    /// Entries are validated when loaded or committed. Rendering badges/covers only needs that
    /// snapshot; opening a book still checks every page through `entry(for:)`.
    func displayEntry(for comic: RemoteComic) -> Entry? {
        _ = revision
        return byReference[Reference(comic)]
    }

    func displayEntry(for url: URL) -> Entry? {
        _ = revision
        let matches = entries.filter { $0.comic.pageURL == url }
        return matches.count == 1 ? matches.first : nil
    }

    func entry(for comic: Comic) -> Entry? {
        if let identity = comic.onlineIdentity {
            return entries.first { $0.comic.onlineIdentity == identity && Self.valid($0, in: folder(for: $0)) }
        }
        let matches = entries.filter { $0.comic.pageURL == comic.url && Self.valid($0, in: folder(for: $0)) }
        return matches.count == 1 ? matches.first : nil
    }

    func refreshAvailability() async {
        let version = revision, snapshot = entries, root = directory
        guard !snapshot.isEmpty else { return }
        let worker = Task.detached(priority: .utility) {
            snapshot.filter { !Task.isCancelled && Self.valid($0, in: root.appendingPathComponent($0.id)) }
        }
        let available = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, version == revision, available != entries else { return }
        entries = available
    }

    func folder(for entry: Entry) -> URL {
        entryFolders[Reference(entry.comic)] ?? directory.appendingPathComponent(entry.id, isDirectory: true)
    }

    func coverURL(for entry: Entry) -> URL? {
        entry.filenames.first.map { folder(for: entry).appendingPathComponent($0) }
    }

    func localPages(for entry: Entry) -> [URL] {
        let directory = folder(for: entry)
        return entry.filenames.map { directory.appendingPathComponent($0) }
    }

    func readingComic(for entry: Entry) -> Comic {
        let pages = entry.resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }
        let url = entry.comic.pageURL!
        let state = CentralStore.loadState(forKey: entry.comic.readingKey)
        return Comic(url: url, series: entry.comic.series ?? entry.comic.title, isArchive: false,
                     coverURL: coverURL(for: entry), pageCount: pages.count,
                     progress: state?.lastIndex.map { ComicProgress(page: $0 + 1, count: pages.count) },
                     chapterCount: 0, metaTitle: entry.comic.title, tooltip: "Available offline",
                     remotePages: pages, onlineIdentity: entry.comic.onlineIdentity)
    }

    var comics: [Comic] {
        entries.filter { Self.valid($0, in: folder(for: $0)) }.map { readingComic(for: $0) }
    }

    /// Network work is bounded to three pages per issue. Writes use a private staging folder;
    /// errors/cancellation discard it, and a directory rename commits the complete copy.
    func download(_ comic: RemoteComic, resources: [PluginResourceRequest],
                  fetch: @escaping @Sendable (PluginResourceRequest) async throws -> Data = { try await PluginResourceTransport.data(for: $0) },
                  onProgress: (Int, Int) -> Void = { _, _ in }) async throws {
        guard comic.canRead, !comic.opensCatalog, comic.pageURL != nil, !resources.isEmpty else { throw StoreError.invalidIssue }
        if entry(for: comic) != nil { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = try TemporaryWorkStore.shared.makeURL(beside: directory, directory: true)
        defer {
            try? FileManager.default.removeItem(at: staging)
            TemporaryWorkStore.shared.release(staging)
        }
        var filenames = Array(repeating: "", count: resources.count)
        var completed = 0
        onProgress(0, resources.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var next = 0
            func enqueue(_ index: Int) {
                let resource = resources[index]
                group.addTask {
                    try Task.checkCancellation()
                    let data = try await fetch(resource)
                    try Task.checkCancellation()
                    let filename = try Self.writePage(data, index: index, in: staging)
                    return (index, filename)
                }
            }
            while next < min(3, resources.count) { enqueue(next); next += 1 }
            while let (index, filename) = try await group.next() {
                try Task.checkCancellation()
                filenames[index] = filename; completed += 1
                onProgress(completed, resources.count)
                if next < resources.count { enqueue(next); next += 1 }
            }
        }
        try Task.checkCancellation()
        let entry = Entry(comic: comic, resources: resources, filenames: filenames, savedAt: Date())
        guard Self.valid(entry, in: staging) else { throw StoreError.incomplete }
        try JSONEncoder().encode(entry).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        let destination = folder(for: entry)
        // Replace a stale incomplete owned copy rather than mixing it with the new pages.
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staging, to: destination)
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
    }

    /// Deletes only the owned issue directory, including its manifest and all downloaded pages.
    func remove(_ entry: Entry) throws {
        let target = folder(for: entry)
        guard target.deletingLastPathComponent().resolvingSymlinksInPath() == directory.resolvingSymlinksInPath(),
              target.lastPathComponent == entry.id else { throw StoreError.unsafePath }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        entries.removeAll { $0.id == entry.id }
    }

    nonisolated static func valid(_ entry: Entry, in folder: URL) -> Bool {
        guard entry.comic.canRead, !entry.comic.opensCatalog, entry.comic.pageURL != nil,
              !entry.resources.isEmpty, entry.resources.count == entry.filenames.count else { return false }
        return entry.filenames.enumerated().allSatisfy { index, filename in
            guard filename.hasPrefix(String(format: "%06d.", index + 1)),
                  filename == (filename as NSString).lastPathComponent,
                  SupportedTypes.extensions.contains((filename as NSString).pathExtension) else { return false }
            let url = folder.appendingPathComponent(filename)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0) > 0
        }
    }

    nonisolated private static func writePage(_ data: Data, index: Int, in folder: URL) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 32] as CFDictionary) != nil,
              let type = CGImageSourceGetType(source),
              let ext = UTType(type as String)?.preferredFilenameExtension,
              SupportedTypes.extensions.contains(ext) else { throw StoreError.invalidImage }
        let filename = String(format: "%06d", index + 1) + "." + ext
        try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
        return filename
    }
}
