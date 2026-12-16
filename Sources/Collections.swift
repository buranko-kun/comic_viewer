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

    @MainActor static func comic(at path: String) -> Comic {
        let url = URL(fileURLWithPath: path)
        if let comic = LibraryModel.shared.comics.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) { return comic }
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
              let left = page.flatMap { SourcePluginContract.httpURL($0) },
              let right = other.page.flatMap { SourcePluginContract.httpURL($0) }, left == right,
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
        remoteComic = c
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

/// Watches a directory (file-level) via FSEvents and calls `handler` on the main queue whenever
/// anything inside changes — so external edits to the collections folder are picked up live.
final class DirectoryWatcher {
    private let state: State
    var isWatching: Bool { state.isWatching }
    var isStarting: Bool { state.isStarting }

    init(path: String, createIfMissing: Bool = true, handler: @escaping () -> Void) {
        state = State(path: path, createIfMissing: createIfMissing, handler: handler)
    }
    func start() { state.start() }
    deinit { state.stop() }

    /// Stream creation can block in the filesystem (including OS access checks). Its entire
    /// lifecycle and callbacks share a utility queue; only the caller's handler runs on main.
    private final class State {
        let queue = DispatchQueue(label: "org.example.comicviewer.directory-watch", qos: .utility)
        let path: String
        let createIfMissing: Bool
        let handler: () -> Void
        private var stream: FSEventStreamRef?
        private let lock = NSLock()
        private var watching = false
        private var starting = false
        var isStarting: Bool { lock.lock(); defer { lock.unlock() }; return starting }
        var isWatching: Bool { lock.lock(); defer { lock.unlock() }; return watching }

        init(path: String, createIfMissing: Bool, handler: @escaping () -> Void) {
            self.path = path; self.createIfMissing = createIfMissing; self.handler = handler
        }
        func start() {
            lock.lock()
            guard !watching && !starting else { lock.unlock(); return }
            starting = true
            lock.unlock()
            queue.async { [self] in
                defer { lock.lock(); starting = false; lock.unlock() }
                guard stream == nil else { return }
                if createIfMissing { try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
                var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                                  retain: nil, release: nil, copyDescription: nil)
                let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                    guard let info else { return }
                    let handler = Unmanaged<State>.fromOpaque(info).takeUnretainedValue().handler
                    DispatchQueue.main.async(execute: handler)
                }
                guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                    FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)) else { return }
                FSEventStreamSetDispatchQueue(created, queue)
                if FSEventStreamStart(created) {
                    stream = created
                    lock.lock(); watching = true; lock.unlock()
                } else {
                    FSEventStreamInvalidate(created)
                    FSEventStreamRelease(created)
                }
            }
        }
        func stop() {
            queue.async { [self] in
                guard let stream else { return }
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
                lock.lock(); watching = false; lock.unlock()
            }
        }
    }
}

// MARK: - Add-to-collection menu (used in .contextMenu on cards)

/// A submenu listing collections (with a check for membership) plus "New Collection…". Toggling
/// adds/removes the item; "New Collection…" sets `pendingNew` so the host view can prompt a name.
struct AddToCollectionMenu: View {
    let item: CollectionItem
    @Binding var pendingNew: CollectionItem?
    private let store = CollectionStore.shared

    var body: some View {
        Menu("Add to Collection") {
            ForEach(store.collections.filter { $0.readingOrder == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { col in
                Button {
                    store.toggle(item, in: col.id)
                } label: {
                    if store.contains(item, in: col.id) {
                        Label(col.name, systemImage: "checkmark")
                    } else {
                        Text(col.name)
                    }
                }
            }
            if !store.collections.isEmpty { Divider() }
            Button("New Collection…") { pendingNew = item }
        }
    }
}

struct AddToReadingListMenu: View {
    let entry: ReadingListEntry
    private let store = CollectionStore.shared
    var body: some View {
        if store.collections.contains(where: { $0.readingOrder != nil }) {
            Menu("Add to Reading List") {
                ForEach(store.collections.filter { $0.readingOrder != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { list in
                    Button(list.name) {
                        var entries = list.readingOrder ?? []
                        var copy = entry
                        copy.id = UUID().uuidString
                        entries.append(copy)
                        store.setReadingOrder(entries, in: list.id)
                    }
                }
            }
        }
    }
}

/// Sheet to name a new collection; if `item` is set, it's added to the new collection.
struct NewCollectionSheet: View {
    let item: CollectionItem?
    var additionalItems: [CollectionItem] = []
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saveError: String?
    private let store = CollectionStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    let items = ([item].compactMap { $0 } + additionalItems)
                    let id = store.create(name: name, items: items)
                    guard !id.isEmpty else { saveError = store.persistenceError; return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t create collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

/// Sheet to rename an existing collection.
struct RenameCollectionSheet: View {
    let collection: Collection
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saveError: String?
    private let store = CollectionStore.shared

    init(collection: Collection) {
        self.collection = collection
        _name = State(initialValue: collection.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    do { try store.rename(collection.id, to: name); dismiss() }
                    catch { saveError = error.localizedDescription }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t save collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

// MARK: - Cover

/// Renders a collection item's cover from either the remote cache (https) or the thumbnail
/// cache (local file), matching the rest of the app's cover look.
struct DownloadOverlay: View {
    let item: CollectionItem
    var hovering = false
    private let dl = DownloadManager.shared

    var body: some View {
        ZStack {
            if item.kind == .online {
                if let comic = item.remoteComic, comic.canRead, !comic.opensCatalog,
                   let entry = OfflineComicStore.shared.displayEntry(for: comic) {
                    VStack {
                        Spacer()
                        HStack(spacing: 5) {
                            Label("Offline", systemImage: "checkmark.icloud").font(.caption2)
                            Spacer()
                            Button { dl.removeOffline(entry) } label: {
                                Image(systemName: "trash").font(.caption)
                                    .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                            }
                            .buttonStyle(.plain).help("Remove offline copy from disk").pointingHandCursor()
                        }
                        .foregroundStyle(.white).padding(GridStyle.badgeInset).background(.black.opacity(0.75))
                    }
                    readHint
                } else if dl.hasCompletedDownload(for: item) {
                    stateLabel(dl.isUnavailableDownload(for: item) ? "Location unavailable" : "Downloaded",
                               symbol: dl.isUnavailableDownload(for: item) ? "externaldrive.badge.xmark" : "checkmark.circle.fill",
                               color: dl.isUnavailableDownload(for: item) ? .orange : .white)
                        .allowsHitTesting(false)
                    readHint
                } else if (item.remoteComic?.opensCatalog != true && (item.remoteComic?.canRead == true || !item.mirrors.isEmpty))
                            || dl.status(forItem: item.id) != .idle {
                    switch dl.status(forItem: item.id) {
                    case .idle:
                        corner("arrow.down.circle.fill", help: item.remoteComic?.canRead == true ? "Download for offline reading" : "Download") { dl.download(item) }
                    case .failed:
                        stateLabel("Download failed", symbol: "exclamationmark.circle.fill", color: .orange)
                            .allowsHitTesting(false)
                        corner("arrow.clockwise.circle.fill", help: "Retry download") { dl.download(item) }
                    case .queued:
                        stateLabel("Queued", symbol: "clock.fill").allowsHitTesting(false)
                        corner("xmark.circle.fill", help: "Cancel queued download") { dl.cancel(item.id) }
                    case .downloading(let fraction):
                        if fraction == nil {
                            stateLabel("Downloading…", symbol: "arrow.down").allowsHitTesting(false)
                        }
                        DownloadProgressBar(fraction: fraction).allowsHitTesting(false)
                    case .needsBrowser:
                        stateLabel("Browser required", symbol: "globe", color: .orange).allowsHitTesting(false)
                        corner("arrow.up.forward.circle.fill", help: "Open download page in browser") { dl.openInBrowser(item) }
                    case .done:
                        stateLabel("File missing", symbol: "exclamationmark.circle", color: .orange).allowsHitTesting(false)
                        corner("arrow.down.circle.fill", help: "Download again") { dl.download(item) }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
    }

    private var readHint: some View {
        Group {
            if hovering {
                Label("Read", systemImage: "book.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.8), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private func stateLabel(_ title: String, symbol: String, color: Color = .white) -> some View {
        VStack {
            Spacer()
            HStack {
                Label(title, systemImage: symbol).font(.caption2.weight(.medium))
                    .foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 6)
                    .background(.black.opacity(0.85), in: Capsule())
                    .accessibilityLabel(title)
                Spacer(minLength: 32)
            }.padding(GridStyle.badgeInset)
        }
    }

    private func corner(_ system: String, help: String, _ action: @escaping () -> Void) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button(action: action) {
                    HoverDownloadSymbol(systemName: system)
                        .font(.system(size: GridStyle.badgeSize)).foregroundStyle(.white)
                        .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                        .shadow(radius: 2).padding(GridStyle.badgeInset)
                }
                .buttonStyle(.plain).pointingHandCursor().help(help)
            }
        }
    }
}

/// A thin red progress bar hugging the cover's bottom edge (over a faint track) — same look as the
/// reading-progress line — plus a small percentage pill so an active download reads at a glance.
/// A nil fraction (total unknown) shows a full faint track with a small spinner.
struct DownloadProgressBar: View {
    let fraction: Double?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.25))
                    Rectangle().fill(Color.red)
                        .frame(width: g.size.width * CGFloat(fraction ?? 0))
                }
            }
            .frame(height: 3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.easeOut(duration: 0.2), value: fraction)
            if let f = fraction {
                Text("\(Int(f * 100))%")
                    .font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: GridStyle.badgeSize)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(GridStyle.badgeInset)
            } else {
                ProgressView().controlSize(.small).tint(.white)
                    .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                    .background(.black.opacity(0.6), in: Circle())
                    .padding(GridStyle.badgeInset)
            }
        }
    }
}

// MARK: - Reading lists

// MARK: - Collections screen

/// Browse and manage collections. Top level lists the collections; tapping one shows its items.
struct CollectionsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.undoManager) private var undoManager
    private let store = CollectionStore.shared
    @State private var savedRules = SavedSmartCollectionStore.shared
    @State private var keyMonitor = KeyMonitor()

    private var searchText: String {
        get { router.collectionQuery }
        nonmutating set { router.collectionQuery = newValue }
    }
    @State private var showNew = false
    @State private var organizing = false
    @State private var showNewReadingList = false
    @State private var showNewSmartRule = false
    @State private var editingSmartRule: SavedSmartCollection?
    @State private var renaming: Collection?
    @State private var choosingItemCover: CollectionItem?
    @State private var choosingCover: Collection?
    @State private var pendingDelete: Collection?
    @State private var openTask: Task<Void, Never>?
    @State private var opening = false
    @State private var openError: String?
    @State private var failedItem: CollectionItem?
    @State private var recoveryPlugin: SourcePlugin?
    @State private var sessionRecovery = SourceSessionRecovery()
    @AppStorage("collections.displayMode") private var displayModeRawValue = CollectionDisplayMode.grid.rawValue
    @AppStorage("collections.order") private var collectionOrderRawValue = CollectionOrder.titleAscending.rawValue
    @AppStorage("collections.itemOrder") private var itemOrderRawValue = CollectionItemOrder.added.rawValue
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0

    private var displayMode: CollectionDisplayMode {
        CollectionDisplayMode(rawValue: displayModeRawValue) ?? .grid
    }

    private var collectionOrder: CollectionOrder {
        CollectionOrder(rawValue: collectionOrderRawValue) ?? .titleAscending
    }

    private var itemOrder: CollectionItemOrder {
        CollectionItemOrder(rawValue: itemOrderRawValue) ?? .added
    }

    private var openErrorTitle: String {
        if SourceErrorPresentation(openError ?? "").statusCode == 403 { return "Error 403" }
        return "Couldn’t open comic"
    }

    private var orderedCollections: [Collection] {
        CollectionSortSupport.ordered(store.collections, by: collectionOrder)
    }

    private func orderedItems(_ items: [CollectionItem]) -> [CollectionItem] {
        switch itemOrder {
        case .added: return items
        case .titleAscending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleDescending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .downloadedFirst:
            return items.sorted { ($0.kind == .library) == ($1.kind == .library)
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.kind == .library }
        case .recentlyRead:
            return items.sorted { readDate(for: $0) > readDate(for: $1) }
        case .mostProgress:
            return items.sorted { progress(for: $0) > progress(for: $1) }
        }
    }

    private func readDate(for item: CollectionItem) -> Date {
        guard let path = item.path else { return .distantPast }
        return CentralStore.lastReadDate(forKey: CentralStore.key(for: URL(fileURLWithPath: path))) ?? .distantPast
    }

    private func progress(for item: CollectionItem) -> Double {
        guard let path = item.path,
              let state = CentralStore.loadState(forKey: CentralStore.key(for: URL(fileURLWithPath: path))),
              let index = state.lastIndex, let count = state.pageCount, count > 0 else { return 0 }
        return Double(index + 1) / Double(count)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if opening {
                    HStack { ProgressView(); Text("Opening source…"); Button("Cancel") { openTask?.cancel(); opening = false } }
                        .padding(12)
                }
                Divider().overlay(.white.opacity(0.12))
                content
                    .dropDestination(for: String.self) { values, _ in
                        let items = values.compactMap(CollectionItem.fromDrag)
                        guard !items.isEmpty else { return false }
                        if let current, current.readingOrder == nil {
                            for item in items { store.add(item, to: current.id) }
                        } else if current == nil, let name = OrganizationPrompt.name(title: "New Collection") {
                            let id = store.create(name: name, items: items)
                            guard !id.isEmpty else { return false }
                            router.selectedCollection = id
                        } else { return false }
                        return true
                    }
            }
        }
        .tint(.white)
        .sheet(isPresented: $showNew) { NewCollectionSheet(item: nil) }
        .sheet(isPresented: $showNewReadingList) { NewReadingListSheet() }
        .sheet(isPresented: $showNewSmartRule) {
            SmartCollectionRuleSheet { savedRules.save($0) }
        }
        .sheet(item: $editingSmartRule) { rule in
            SmartCollectionRuleSheet(existing: rule) { savedRules.save($0) }
        }
        .alert(store.persistenceError == nil ? openErrorTitle : "Couldn’t save collection", isPresented: Binding(get: {
            openError != nil || store.persistenceError != nil
        }, set: {
            if !$0 { openError = nil; failedItem = nil; store.clearPersistenceError() }
        })) {
            if SourceErrorPresentation(openError ?? "").statusCode == 403,
               let item = failedItem,
               let pluginID = item.openingPluginID(in: SourcePluginStore.shared.plugins),
               let plugin = SourcePluginStore.shared.plugin(id: pluginID) {
                Button("Open source browser") { recover(plugin, retrying: item) }
            }
            Button("OK", role: .cancel) { openError = nil; failedItem = nil }
        } message: { Text(store.persistenceError ?? openError ?? "") }
        .sheet(item: $recoveryPlugin, onDismiss: { sessionRecovery.browserClosed() }) {
            SourcePluginSessionSheet(plugin: $0)
        }
        .sheet(item: $choosingItemCover) { RemoteCoverPickerSheet(item: $0) }
        .sheet(item: $renaming) { RenameCollectionSheet(collection: $0) }
        .sheet(item: $choosingCover) { collection in
            CoverPickerSheet(title: collection.name, candidates: CoverPickerCandidate.items(in: collection)) {
                try store.setCustomCover($0, in: collection.id)
            }
        }
        .confirmationDialog("Delete collection?", isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { col in
            Button("Delete “\(col.name)”", role: .destructive) {
                store.delete(col.id)
                if store.persistenceError == nil { pendingDelete = nil }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { col in
            Text("This removes the “\(col.name)” collection (\(col.items.count) item\(col.items.count == 1 ? "" : "s")). "
                 + "The comics themselves are not deleted.")
        }
        .onAppear {
            keyMonitor.start(key: handleKey)
        }
        .onDisappear { keyMonitor.stop(); openTask?.cancel(); sessionRecovery.cancel() }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard !e.modifierFlags.contains(.command), e.keyCode == 53, NSApp.modalWindow == nil
        else { return false }
        router.escapeBack()
        return true
    }

    // MARK: Top bar

    private var current: Collection? { router.selectedCollection.flatMap { store.collection($0) } }
    private var selectedSavedRule: SavedSmartCollection? {
        guard let key = router.selectedSmartCollection, key.hasPrefix("rule:") else { return nil }
        return savedRules.collection(String(key.dropFirst(5)))
    }

    private var topBarTitle: String {
        if let selectedSavedRule { return selectedSavedRule.name }
        if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) { return kind.title }
        if let current { return current.name }
        return "Collections"
    }

    private var topBarSubtitle: String {
        if let selectedSavedRule {
            return "\(selectedSavedRule.comics(in: LibraryModel.shared).count) comics · \(selectedSavedRule.readState.title.lowercased())"
        }
        if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) { return kind.subtitle }
        if let current {
            let noun = current.readingOrder == nil
                ? (current.entryCount == 1 ? "item" : "items")
                : (current.entryCount == 1 ? "story" : "stories")
            return "\(current.entryCount) \(noun)"
        }
        let count = store.collections.count + savedRules.collections.count
        return String(count) + " collection" + (count == 1 ? "" : "s")
    }

    private var topBar: some View {
        SectionToolbar {
            HStack(spacing: 10) {
                if current != nil || router.selectedSmartCollection != nil {
                    Button { router.escapeBack() } label: { Image(systemName: "chevron.left") }
                        .help("Back to Collections").pointingHandCursor()
                }
                SectionHeading(title: topBarTitle, detail: topBarSubtitle)
            }
        } search: {
            NavigationSearchField(prompt: current != nil || router.selectedSmartCollection != nil ? "Search this collection" : "Search collections", text: Binding(get: { searchText }, set: { searchText = $0 }))
        } actions: {
            CoverSizeMenu(width: $coverWidth)
            NavigationHistoryButtons()
            Button { NotificationCenter.default.post(name: .refreshCurrentSection, object: nil) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh (⌘R)")
            if organizing { Button("Done") { organizing = false } }
            if let current {
                Menu {
                    PinCollectionButton(collection: current)
                    Button("Choose cover…") { choosingCover = current }
                    Button("Rename…") { renaming = current }
                } label: { Image(systemName: "ellipsis.circle") }
                .help("Collection options")
            } else if let selectedSavedRule {
                Menu {
                    Button("Edit Rules…") { editingSmartRule = selectedSavedRule }
                    Button("Delete Smart Collection", role: .destructive) {
                        savedRules.delete(selectedSavedRule.id)
                        router.selectedSmartCollection = nil
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .help("Smart collection options")
            }
            if current == nil && router.selectedSmartCollection == nil {
                Menu {
                    Button("Collection…") { showNew = true }
                    Button("Reading list…") { showNewReadingList = true }
                    Button("Smart Collection…") { showNewSmartRule = true }
                } label: { Label("New", systemImage: "plus") }
                .pointingHandCursor()
            }
        }
    }

    private func matches(_ title: String) -> Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.localizedStandardContains(searchText)
    }

    private var subtitle: String {
        if let c = current { return "\(c.items.count) item\(c.items.count == 1 ? "" : "s")" }
        let n = store.collections.count
        return "\(n) collection\(n == 1 ? "" : "s")"
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let selectedSavedRule {
            SavedSmartCollectionItemsView(collection: selectedSavedRule, query: searchText)
        } else if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) {
            SmartCollectionItemsView(kind: kind, query: searchText)
        } else if let c = current {
            if c.readingOrder != nil { ReadingListDetail(collection: c) }
            else { itemsGrid(c) }
        } else {
            collectionsGrid
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 48))
                .foregroundStyle(.white.opacity(0.5))
            Text("No collections yet").font(.title2.bold())
            Text("Build reading lists from your library or the online catalog.\n"
                 + "Right-click any comic → Add to Collection.")
                .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.6))
            HStack {
                Button { showNew = true } label: { Label("New Collection", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).tint(.red).pointingHandCursor()
                Button { showNewSmartRule = true } label: { Label("Smart Collection…", systemImage: "line.3.horizontal.decrease.circle") }
                    .buttonStyle(.bordered).pointingHandCursor()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }

    private var collectionsGrid: some View {
        Group {
            if store.collections.isEmpty && savedRules.collections.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if !savedRules.collections.isEmpty {
                                savedSmartCollectionsSection(width: geo.size.width)
                            }
                            if !store.collections.isEmpty {
                                if displayMode == .grid {
                                    manualCollectionsSection(width: geo.size.width)
                                } else {
                                    manualCollectionShelves
                                }
                            }
                        }
                        .padding(.horizontal, GridStyle.hPadding)
                        .padding(.top, 24)
                        .padding(.bottom, 24)
                    }
                    .preservingVerticalScrollPosition("collections:list")
                }
            }
        }
    }

    private func savedSmartCollectionsSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Smart Collections").font(.title3.weight(.semibold)).foregroundStyle(.white)
            LazyVGrid(columns: GridStyle.columns(width), alignment: .leading, spacing: GridStyle.rowSpacing) {
                ForEach(savedRules.collections) { rule in
                    let matches = rule.comics(in: LibraryModel.shared)
                    SavedSmartCollectionCard(collection: rule, comics: matches) {
                        router.selectedSmartCollection = "rule:" + rule.id
                    }
                    .contextMenu {
                        Section { Button("Open") { router.selectedSmartCollection = "rule:" + rule.id } }
                        Section("Rules") {
                            Button("Edit Rules…") { editingSmartRule = rule }
                            Button("Delete Smart Collection", role: .destructive) { savedRules.delete(rule.id) }
                        }
                    }
                }
            }
        }
    }

    private func manualCollectionsSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("My Collections")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)

                Spacer()

                Button { showNew = true } label: {
                    Label("New", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
            }

            LazyVGrid(
                columns: GridStyle.columns(width),
                alignment: .leading,
                spacing: GridStyle.rowSpacing
            ) {
            ForEach(orderedCollections.filter { matches($0.name) }) { col in
                    CollectionFolderCard(collection: col) { router.selectedCollection = col.id }
                        .dropDestination(for: String.self) { values, _ in
                            guard col.readingOrder == nil else { return false }
                            let items = values.compactMap(CollectionItem.fromDrag)
                            for item in items { store.add(item, to: col.id) }
                            return !items.isEmpty
                        }
                        .contextMenu {
                            Section { PinCollectionButton(collection: col) }
                            Section("Manage Collection") {
                                Button("Choose cover…") { choosingCover = col }
                                Button("Rename…") { renaming = col }
                                Button("Delete…", role: .destructive) { pendingDelete = col }
                            }
                        }
                }
            }
        }
    }

    private var manualCollectionShelves: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(orderedCollections.filter { collection in
                matches(collection.name) || collection.items.contains { matches($0.title) }
            }) { col in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button { router.selectedCollection = col.id } label: {
                            Text(col.name)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("Open collection \(col.name)")

                        Text("\(col.entryCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Menu {
                            Section {
                                Button("Open collection") { router.selectedCollection = col.id }
                                PinCollectionButton(collection: col)
                            }
                            Section("Manage Collection") {
                                Button("Choose cover…") { choosingCover = col }
                                Button("Rename…") { renaming = col }
                                Button("Delete…", role: .destructive) { pendingDelete = col }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .help("Collection options")

                    }

                    let items = orderedItems(col.items.filter { matches($0.title) })
                    if let order = col.readingOrder {
                        Button { router.selectedCollection = col.id } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "list.number").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Open reading list").font(.callout.weight(.medium))
                                    Text("\(order.count) stories · \(order.filter { $0.comicPath != nil }.count) linked")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(16).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).pointingHandCursor()
                    } else if items.isEmpty {
                        Text("This collection is empty.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.45))
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: GridStyle.spacing) {
                                ForEach(items) { item in
                                    CollectionShelfCard(item: item) { open(item) }
                                        .draggable(item.dragValue)
                                        .contextMenu {
                                            Section {
                                                Button(item.kind == .online ? "Open Page" : "Read") { open(item) }
                                                if let key = item.comicReadingKey { ComicFormatMenu(comicKey: key) }
                                                if item.kind == .online { Button("Choose cover…") { choosingItemCover = item } }
                                            }
                                            Section("Organize") {
                                                Button("Remove from Collection", role: .destructive) {
                                                    store.removeWithUndo(item.id, from: col.id, undoManager: undoManager)
                                                }
                                            }
                                        }
                                }
                            }
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
    }

    private func itemsGrid(_ col: Collection) -> some View {
        GeometryReader { geo in
            ScrollView {
                if col.items.isEmpty {
                    Text("This collection is empty.\nRight-click comics elsewhere to add them here.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.5)).padding(.top, 60)
                }
                LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading,
                          spacing: GridStyle.rowSpacing) {
                    ForEach(orderedItems(col.items.filter { matches($0.title) })) { item in
                        CollectionItemCard(item: item) { if !organizing { open(item) } }
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in organizing = true; itemOrderRawValue = CollectionItemOrder.added.rawValue })
                            .overlay(alignment: .topLeading) {
                                if organizing { Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").padding(8).background(.regularMaterial, in: Circle()).allowsHitTesting(false) }
                            }
                            .draggable(item.dragValue)
                            .dropDestination(for: String.self) { values, _ in
                                guard let source = values.first.flatMap(CollectionItem.fromDrag), source.id != item.id else { return false }
                                if organizing {
                                    store.add(source, to: col.id)
                                    store.reorder(source.id, before: item.id, in: col.id)
                                } else if let name = OrganizationPrompt.name(title: "New Collection for These Comics") {
                                    let id = store.create(name: name, items: [item, source])
                                    guard !id.isEmpty else { return false }
                                    router.selectedCollection = id
                                }
                                return true
                            }
                            .contextMenu {
                                Section {
                                    Button(item.kind == .online ? "Open Page" : "Read") { open(item) }
                                    if let key = item.comicReadingKey { ComicFormatMenu(comicKey: key) }
                                    if item.kind == .online { Button("Choose cover…") { choosingItemCover = item } }
                                }
                                Section("Organize") {
                                    if DownloadManager.shared.hasCompletedDownload(for: item) {
                                        Button("Forget downloaded location", role: .destructive) {
                                            DownloadManager.shared.forgetCompletedDownload(for: item)
                                        }
                                    }
                                    Button("Remove from Collection", role: .destructive) {
                                        store.removeWithUndo(item.id, from: col.id, undoManager: undoManager)
                                    }
                                }
                            }
                    }
                }
                .padding(.horizontal, GridStyle.hPadding).padding(.top, 24).padding(.bottom, 24)
            }
            .preservingVerticalScrollPosition("collections:items:\(col.id)")
            .dropDestination(for: String.self) { values, _ in
                let items = values.compactMap(CollectionItem.fromDrag)
                for item in items { store.add(item, to: col.id) }
                return !items.isEmpty
            }
        }
    }

    private func open(_ item: CollectionItem) {
        openError = nil
        failedItem = nil
        openTask?.cancel()
        opening = false
        switch item.kind {
        case .online:
            if let url = DownloadManager.shared.downloadedURL(for: item, libraryComics: LibraryModel.shared.comics) {
                router.openDownloadedURL(url, title: item.title, origin: .collections)
                return
            }
            openTask?.cancel(); opening = true; openError = nil
            openTask = Task { @MainActor in
                do {
                    if item.remoteComic == nil && item.openingPluginID(in: SourcePluginStore.shared.plugins) == nil && !CatalogAggregator.shared.loadedOnce {
                        await CatalogAggregator.shared.loadRoots()
                    }
                    try Task.checkCancellation()
                    let candidates = CatalogAggregator.shared.comics + BrowseState.shared.stack.flatMap(\.comics)
                    let action = try await CollectionOpening.resolve(item, candidates: candidates,
                        plugins: SourcePluginStore.shared.plugins) { plugin, url in
                            try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url)
                        }
                    try Task.checkCancellation()
                    switch action {
                    case .comic(let comic): try await PluginComicOpener.open(comic, router: router, origin: .collections)
                    case .catalog(let catalog): PluginComicOpener.showCatalog(catalog, router: router, origin: .collections)
                    case .website(let url): NSWorkspace.shared.open(url)
                    }
                } catch {
                    if !Task.isCancelled {
                        failedItem = item
                        openError = error.localizedDescription
                    }
                }
                if !Task.isCancelled { opening = false }
            }
        case .library:
            guard let p = item.path, FileManager.default.fileExists(atPath: p) else {
                openError = "The local comic could not be found. It may have been moved or deleted. Restore the file or add its new location to this collection."
                return
            }
            router.openComic(ReadingListSupport.comic(at: p), origin: .collections)
        }
    }

    private func recover(_ plugin: SourcePlugin, retrying item: CollectionItem) {
        sessionRecovery.prepare { open(item) }
        recoveryPlugin = plugin
        openError = nil
    }
}

/// A collection tile with an optional chosen cover, name, and item count.
struct CollectionFolderCard: View {
    let collection: Collection
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile { cover }
                    .overlay(alignment: .topTrailing) {
                        if collection.pinned == true { CardCornerBadge(symbol: "pin.fill").padding(7) }
                    }
                    .background {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .fill(Color(red: 1, green: 0.65, blue: 0.15).opacity(0.7))
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.85), radius: 9)
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.5), radius: 20)
                                .padding(2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .strokeBorder(Color(red: 1, green: 0.9, blue: 0.65).opacity(0.8), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.name).font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .lineLimit(1).cardCaptionAlignment()
                    Text(collection.readingOrder == nil
                         ? "\(collection.items.count) item\(collection.items.count == 1 ? "" : "s")"
                         : "\(collection.entryCount) stories · Reading list")
                        .font(.caption2).foregroundStyle(.white.opacity(0.5))
                        .cardCaptionAlignment()
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true; NSCursor.pointingHand.set()
            case .ended: hovering = false; NSCursor.arrow.set()
            }
        }
    }

    /// The cover is the collection's first item (its "poster").
    @ViewBuilder private var cover: some View {
        if let custom = collection.customCover {
            CustomCoverImage(filename: custom) {
                if let first = collection.items.first { CollectionCover(item: first) }
                else { Image(systemName: "rectangle.stack").font(.largeTitle) }
            }
        } else if let first = collection.items.first {
            CollectionCover(item: first)
        } else {
            Image(systemName: "rectangle.stack").font(.system(size: 40)).foregroundStyle(.secondary)
        }
    }
}

/// A cover tile for an item inside a collection.
private struct CollectionItemCard: View {
    let item: CollectionItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile(borderColor: item.mustRead ? .orange.opacity(0.9) : GridStyle.hairline,
                          borderWidth: item.mustRead ? 2 : 1) {
                    CollectionCover(item: item)
                }
                .overlay(alignment: .topLeading) { if item.mustRead { star } }
                .overlay { DownloadOverlay(item: item, hovering: hovering) }
                Text(TitleCleaner.clean(item.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true; NSCursor.pointingHand.set()
            case .ended: hovering = false; NSCursor.arrow.set()
            }
        }
    }

    private var star: some View {
        CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
    }
}


/// Resolve legacy saved links through their installed source, independently of loaded root pages.
/// An empty catalog can be a readable issue; a series catalog exposes its issues inside the app.
@MainActor
enum CollectionOpening {
    case comic(RemoteComic)
    case catalog(RemoteCatalog)
    case website(URL)

    static func resolve(_ item: CollectionItem, candidates: [RemoteComic], plugins: [SourcePlugin],
                        catalog: (SourcePlugin, URL) async throws -> RemoteCatalog) async throws -> Self {
        func installed(_ id: String) throws -> SourcePlugin {
            guard let plugin = plugins.first(where: { $0.id == id }) else {
                throw SourcePluginRuntime.PluginError.invalidPlugin("Install the source '\(id)' to open this saved comic in the app.")
            }
            guard plugin.enabled else {
                throw SourcePluginRuntime.PluginError.invalidPlugin("Enable the source '\(plugin.name)' to open this saved comic in the app.")
            }
            return plugin
        }
        if let comic = item.resolvedRemote(in: candidates) {
            if let id = comic.sourceID { _ = try installed(id) }
            return .comic(comic)
        }
        guard let page = item.page, let url = SourcePluginContract.httpURL(page) else {
            throw SourcePluginRuntime.PluginError.invalidResultDetail("The saved comic has no valid source link.")
        }
        guard let id = item.openingPluginID(in: plugins) else { return .website(url) }
        let plugin = try installed(id)
        let result = try await catalog(plugin, url)
        try Task.checkCancellation()
        if !result.comics.isEmpty || !result.childCatalogs.isEmpty || result.continuationURL != nil {
            return .catalog(result)
        }
        guard plugin.capabilities?.contains("read") == true else { throw SourcePluginRuntime.PluginError.invalidResult }
        return .comic(RemoteComic(id: item.id, title: item.title, description: nil,
            coverString: item.cover, series: nil, mirrors: item.mirrors.compactMap(URL.init(string:)),
            format: nil, metadata: [:], sourceName: item.source ?? plugin.name, sourceID: id,
            pageString: url.absoluteString, canRead: true))
    }
}


/// One short gesture on hover; no idle animation or work for offscreen cards.
struct HoverDownloadSymbol: View {
    let systemName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverEvent = 0
    var body: some View {
        Image(systemName: systemName)
            .symbolEffect(.bounce, options: .nonRepeating, value: hoverEvent)
            .onHover { entered in
                if entered && !reduceMotion && systemName.hasPrefix("arrow.down") { hoverEvent += 1 }
            }
    }
}


struct PinCollectionButton: View {
    let collection: Collection
    var body: some View {
        Button(collection.pinned == true ? "Unpin from Home" : "Pin to Home",
               systemImage: collection.pinned == true ? "pin.slash" : "pin") {
            OrganizationPrompt.perform {
                try CollectionStore.shared.setPinned(collection.pinned != true, in: collection.id)
            }
        }
    }
}
