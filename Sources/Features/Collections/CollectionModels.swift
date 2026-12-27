import SwiftUI
import AppKit
import CoreGraphics
import CoreServices
import ImageIO
import UniformTypeIdentifiers

/// An ordered story reference; unresolved entries deliberately remain in the sequence.
struct ReadingListEntry: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var year: String = ""
    var series: String?
    var comicPath: String?
    var chapterKey: String?
    /// Optional exclusive end boundary for stories spanning several marked chapters.
    var endChapterKey: String?
    var completed = false
    var resumePageKey: String?
    var lastIndex: Int?
}

enum ReadingListSupport {
    enum Failure: LocalizedError {
        case unlinked, missingFile, missingChapter, invalidRange
        var errorDescription: String? {
            switch self {
            case .unlinked: "This story needs a comic or chapter. Choose Edit to link it."
            case .missingFile: "The linked comic could not be found. Edit this story to reconnect it."
            case .missingChapter: "The linked chapter page could not be found. Edit this story to reconnect it."
            case .invalidRange: "The story's end must be after its first page."
            }
        }
    }

    @MainActor static func comic(at path: String, library suppliedLibrary: LibraryModel? = nil) -> Comic {
        let library = suppliedLibrary ?? .shared
        let url = URL(fileURLWithPath: path)
        if let comic = library.comics.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) { return comic }
        let state = CentralStore.loadState(forKey: CentralStore.key(for: url))
        return Comic(url: url, series: url.deletingLastPathComponent().lastPathComponent,
                     isArchive: ArchiveExtractor.isArchive(url), coverURL: nil,
                     pageCount: state?.pageCount ?? 0, progress: nil,
                     chapterCount: state?.chapters.count ?? 0, metaTitle: nil, tooltip: nil)
    }

    static func pageIndex(for key: String, in pages: [URL]) -> Int? {
        let matches = pages.indices.filter {
            pages[$0].absoluteString == key || pages[$0].path.hasSuffix("/" + key)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func bounds(for entry: ReadingListEntry, pages: [URL], chapterIndices: [Int]) throws -> Range<Int> {
        guard !pages.isEmpty else { throw Failure.missingChapter }
        let start: Int
        if let key = entry.chapterKey {
            guard let index = pageIndex(for: key, in: pages) else { throw Failure.missingChapter }
            start = index
        } else { start = 0 }
        let end: Int
        if let key = entry.endChapterKey {
            guard let index = pageIndex(for: key, in: pages) else { throw Failure.missingChapter }
            end = index
        } else if entry.chapterKey != nil {
            end = chapterIndices.sorted().first { $0 > start } ?? pages.count
        } else { end = pages.count }
        guard start < end, end <= pages.count else { throw Failure.invalidRange }
        return start..<end
    }

    static func resumeIndex(for entry: ReadingListEntry, pages: [URL], bounds: Range<Int>) -> Int {
        if let key = entry.resumePageKey {
            return pageIndex(for: key, in: pages).flatMap { bounds.contains($0) ? $0 : nil } ?? bounds.lowerBound
        }
        return entry.lastIndex.flatMap { bounds.contains($0) ? $0 : nil } ?? bounds.lowerBound
    }

    /// Read page identities without extracting comic images. One inspection per source file.
    static func pageCounts(for entries: [ReadingListEntry]) async -> [String: Int] {
        await pageRanges(for: entries).mapValues(\.count)
    }

    static func pageRanges(for entries: [ReadingListEntry]) async -> [String: Range<Int>] {
        let worker = Task.detached(priority: .utility) {
            var counts: [String: Range<Int>] = [:]
            let groups = Dictionary(grouping: entries.filter { $0.comicPath != nil }, by: { $0.comicPath! })
            for (path, stories) in groups {
                guard !Task.isCancelled else { break }
                let source = URL(fileURLWithPath: path)
                let archive = ArchiveExtractor.isArchive(source)
                let pages: [URL]
                if archive {
                    guard let listing = ArchiveExtractor.list(source) else { continue }
                    pages = listing.entries.map { URL(fileURLWithPath: "/ComicViewerArchivePages").appendingPathComponent($0) }
                        .filter(SupportedTypes.isSupported)
                        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                } else { pages = FileScanner.scan(source) }
                let state = CentralStore.loadState(forKey: CentralStore.key(for: source))
                let manual = (state?.chapters ?? []).compactMap { pageIndex(for: $0, in: pages) }
                let info = archive ? ComicInfo.load(fromArchive: source) : ComicInfo.load(fromFolder: source)
                let bookmarks = (info?.bookmarks ?? []).map(\.imageIndex).filter { pages.indices.contains($0) }
                let indices = Array(Set(manual + bookmarks)).sorted()
                for entry in stories {
                    if let range = try? bounds(for: entry, pages: pages, chapterIndices: indices) {
                        counts[entry.id] = range
                    }
                }
            }
            return counts
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }
}

// MARK: - Model

/// One entry in a user collection. It can point at a local library comic or an online catalog
/// comic; enough is stored to render a cover and re-open it later (a file path for library items,
/// a page/mirror links for online items).
struct CollectionItem: Identifiable, Codable, Hashable {
    /// `online` = a remote catalog comic; `library` = a local comic.
    enum Kind: String, Codable {
        case online, library

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = raw == Self.library.rawValue ? .library : .online
        }
    }
    var id: String            // online RemoteComic.id or library path
    var kind: Kind
    var title: String
    var cover: String?        // absolute URL string: https (online) or file (library cover image)
    var page: String?         // online source page
    var path: String?         // library comic path
    var source: String?       // online source name
    var mirrors: [String]     // online download links
    var mustRead: Bool
    /// Preserve the source's in-app action and protected cover request for saved entries.
    var remoteComic: RemoteComic? = nil
    var onlineIdentity: OnlineIssueIdentity? = nil

    @MainActor var comicReadingKey: String? {
        if let remote = remoteComic, remote.canRead, !remote.opensCatalog { return remote.readingKey }
        if kind == .library, let path {
            return onlineIdentity?.key ?? CentralStore.key(for: URL(fileURLWithPath: path))
        }
        return nil
    }

    /// Older favorites stored the plugin identity only in their stable item ID.
    var savedPluginID: String? {
        if let id = remoteComic?.sourceID { return id }
        guard id.hasPrefix("plugin:"), let separator = id.firstIndex(of: "#") else { return nil }
        let value = String(id[id.index(id.startIndex, offsetBy: 7)..<separator])
        return value.isEmpty ? nil : value
    }

    /// Very old cards predate plugin-prefixed IDs. Recover only an unambiguous readable
    /// installed source on the exact homepage host; never guess by title or a partial domain.
    func openingPluginID(in plugins: [SourcePlugin]) -> String? {
        if let savedPluginID { return savedPluginID }
        guard kind == .online, let raw = page, let host = SourcePluginContract.httpURL(raw)?.host?.lowercased() else { return nil }
        let matches = plugins.filter { plugin in
            plugin.capabilities?.contains("read") == true
                && plugin.homepage.flatMap { SourcePluginContract.httpURL($0)?.host?.lowercased() } == host
        }
        return matches.count == 1 ? matches[0].id : nil
    }

    func matchesSavedReference(_ other: CollectionItem) -> Bool {
        if id == other.id { return true }
        guard kind == .online, other.kind == .online,
              let left = page.flatMap({ SourcePluginContract.httpURL($0) }),
              let right = other.page.flatMap({ SourcePluginContract.httpURL($0) }), left == right,
              let action = other.remoteComic, action.canRead || action.opensCatalog,
              let owner = action.sourceID else { return false }
        if let remoteComic, remoteComic.id != action.id { return false }
        if let savedPluginID { return savedPluginID == owner }
        return source?.caseInsensitiveCompare(action.sourceName) == .orderedSame
    }

    func resolvedRemote(in comics: [RemoteComic]) -> RemoteComic? {
        if let remoteComic { return remoteComic }
        guard kind == .online, let page else { return nil }
        return comics.first { $0.id == id }
            ?? comics.first { $0.pageURL?.absoluteString == page && (savedPluginID == nil || $0.sourceID == savedPluginID) }
    }

    init(remote c: RemoteComic) {
        id = c.id; kind = .online; title = c.title
        cover = c.coverURL?.absoluteString; page = c.pageURL?.absoluteString
        path = nil; source = c.sourceName
        mirrors = c.mirrors.map(\.absoluteString); mustRead = c.mustRead
        remoteComic = c.standalone
    }

    init(library c: Comic) {
        id = c.url.path; kind = .library; title = c.title
        cover = c.coverURL?.absoluteString; page = nil; path = c.url.path
        source = nil; mirrors = []; mustRead = false
        onlineIdentity = c.onlineIdentity
    }

}

enum CollectionDisplayMode: String, CaseIterable, Identifiable {
    case grid
    case shelves

    var id: String { rawValue }
    var label: String { self == .grid ? "Grid" : "Shelves" }
}

enum CollectionOrder: String, CaseIterable, Identifiable {
    case titleAscending, titleDescending, mostItems, fewestItems, newest, oldest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .titleAscending: "Title A–Z"
        case .titleDescending: "Title Z–A"
        case .mostItems: "Most comics"
        case .fewestItems: "Fewest comics"
        case .newest: "Newest collections"
        case .oldest: "Oldest collections"
        }
    }
}

enum CollectionItemOrder: String, CaseIterable, Identifiable {
    case added, titleAscending, titleDescending, downloadedFirst, recentlyRead, mostProgress
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: "Custom order"
        case .titleAscending: "Title A–Z"
        case .titleDescending: "Title Z–A"
        case .downloadedFirst: "Downloaded first"
        case .recentlyRead: "Recently read"
        case .mostProgress: "Most progress"
        }
    }
}

enum CollectionSortSupport {
    static func ordered(_ collections: [Collection], by order: CollectionOrder) -> [Collection] {
        let sorted = regularOrder(collections, by: order)
        return sorted.filter(\.isWhatsNew) + sorted.filter { !$0.isWhatsNew }
    }

    private static func regularOrder(_ collections: [Collection], by order: CollectionOrder) -> [Collection] {
        switch order {
        case .titleAscending:
            return collections.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .titleDescending:
            return collections.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        case .mostItems:
            return collections.sorted {
                $0.items.count == $1.items.count
                    ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    : $0.items.count > $1.items.count
            }
        case .fewestItems:
            return collections.sorted {
                $0.items.count == $1.items.count
                    ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    : $0.items.count < $1.items.count
            }
        case .newest:
            return collections.sorted { $0.created > $1.created }
        case .oldest:
            return collections.sorted { $0.created < $1.created }
        }
    }

    static func ordered(_ comics: [Comic], by order: CollectionItemOrder) -> [Comic] {
        switch order {
        case .added: return comics
        case .titleAscending:
            return comics.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleDescending:
            return comics.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .downloadedFirst:
            return comics.sorted { $0.isRemote == $1.isRemote
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : !$0.isRemote }
        case .recentlyRead:
            return comics
                .map { (comic: $0, date: CentralStore.lastReadDate(forKey: CentralStore.key(for: $0.url)) ?? .distantPast) }
                .sorted { a, b in
                    if a.date != b.date { return a.date > b.date }
                    return a.comic.title.localizedStandardCompare(b.comic.title) == .orderedAscending
                }
                .map(\.comic)
        case .mostProgress:
            return comics.sorted {
                let a = $0.progress?.fraction ?? 0
                let b = $1.progress?.fraction ?? 0
                return a == b ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : a > b
            }
        }
    }
}

enum CollectionSpecialRole: String, Codable, Hashable {
    case whatsNew
}

/// A named, ordered list of comics the user is organizing (e.g. "Wonder Woman must-reads").
struct Collection: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var items: [CollectionItem] = []
    var created: Date = Date()
    /// A reading list preserves this sequence independently of collection sorting settings.
    var readingOrder: [ReadingListEntry]? = nil
    /// A compact, owned image in custom-covers; independent of the selected book's path.
    var customCover: String? = nil
    /// Explicit identity, so the special collection survives later renames.
    var specialRole: CollectionSpecialRole? = nil
    var pinned: Bool? = nil
    var isWhatsNew: Bool { specialRole == .whatsNew }
    var entryCount: Int { readingOrder?.count ?? items.count }
}

// MARK: - Store

/// Persists user collections as one JSON file per collection under `…/collections/<id>.json`, and
/// is the single source of truth for the Collections UI and the "Add to Collection" menus.
///
