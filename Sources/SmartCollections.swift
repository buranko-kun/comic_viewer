import SwiftUI
import AppKit
import CoreGraphics
import Observation

enum SavedSmartReadState: String, CaseIterable, Codable, Identifiable {
    case any, unread, inProgress, completed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: "Any progress"
        case .unread: "Unread"
        case .inProgress: "In progress"
        case .completed: "Completed"
        }
    }
}

struct SavedSmartCollection: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var query = ""
    var readState: SavedSmartReadState = .any

    @MainActor func comics(in library: LibraryModel) -> [Comic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.comics.filter { comic in
            guard !comic.isRemote else { return false }
            if !term.isEmpty && !comic.title.localizedStandardContains(term)
                && !comic.series.localizedStandardContains(term)
                && !(comic.tooltip?.localizedStandardContains(term) ?? false) { return false }
            switch readState {
            case .any: return true
            case .unread: return ReadingStatus.of(comic.progress) == .unread
            case .inProgress: return ReadingStatus.of(comic.progress) == .inProgress
            case .completed: return ReadingStatus.of(comic.progress) == .completed
            }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

@MainActor
@Observable
final class SavedSmartCollectionStore {
    static let shared = SavedSmartCollectionStore()
    private(set) var collections: [SavedSmartCollection] = []
    private(set) var revision = 0
    private let key = "savedSmartCollections.rules.v1"

    private init() { reload() }

    func reload() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SavedSmartCollection].self, from: data) else {
            collections = []
            return
        }
        collections = decoded
    }

    func save(_ collection: SavedSmartCollection) {
        if let index = collections.firstIndex(where: { $0.id == collection.id }) {
            collections[index] = collection
        } else { collections.append(collection) }
        persist()
    }

    func delete(_ id: String) {
        collections.removeAll { $0.id == id }
        persist()
    }

    func collection(_ id: String) -> SavedSmartCollection? { collections.first { $0.id == id } }

    private func persist() {
        if let data = try? JSONEncoder().encode(collections) { UserDefaults.standard.set(data, forKey: key) }
        revision &+= 1
    }
}

struct SmartCollectionRuleSheet: View {
    let existing: SavedSmartCollection?
    let onSave: (SavedSmartCollection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var query: String
    @State private var readState: SavedSmartReadState

    init(existing: SavedSmartCollection? = nil, onSave: @escaping (SavedSmartCollection) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _query = State(initialValue: existing?.query ?? "")
        _readState = State(initialValue: existing?.readState ?? .any)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "New Smart Collection" : "Edit Smart Collection")
                .font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Title, series, or credits contains…", text: $query).textFieldStyle(.roundedBorder)
            Picker("Reading progress", selection: $readState) {
                ForEach(SavedSmartReadState.allCases) { state in Text(state.title).tag(state) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    var saved = existing ?? SavedSmartCollection(name: name)
                    saved.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.readState = readState
                    onSave(saved)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 390).background(AppSurface()).preferredColorScheme(.dark)
    }
}

struct SavedSmartCollectionCard: View {
    let collection: SavedSmartCollection
    let comics: [Comic]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                CoverTile {
                    if let comic = comics.first {
                        CollectionCover(item: CollectionItem(library: comic))
                    } else {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 38)).foregroundStyle(.white.opacity(0.35))
                    }
                }
                Text(collection.name).font(.callout.weight(.medium)).lineLimit(2).cardCaptionAlignment()
                Text("\(comics.count) comics").font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
            }
        }.buttonStyle(.plain).pointingHandCursor()
    }
}

struct SavedSmartCollectionItemsView: View {
    let collection: SavedSmartCollection
    var query = ""
    @State private var library = LibraryModel.shared

    private var comics: [Comic] {
        collection.comics(in: library).filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || $0.title.localizedStandardContains(query)
                || $0.series.localizedStandardContains(query)
        }
    }

    var body: some View {
        GeometryReader { geo in
            if comics.isEmpty {
                ContentUnavailableView("No matching comics", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Change this smart collection’s rules or add matching comics to your library."))
            } else {
                ScrollView {
                    LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading, spacing: GridStyle.rowSpacing) {
                        ForEach(comics) { comic in
                            Button { AppRouter.shared.openComic(comic, origin: .collections) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverTile {
                                        if let cover = comic.coverURL {
                                            LocalComicCover(url: cover, archive: nil, comicKey: comic.readingKey)
                                        } else if comic.isArchive {
                                            LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                                        } else { Image(systemName: "book.closed").font(.largeTitle) }
                                    }
                                    Text(comic.title).font(.callout.weight(.medium)).lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                                }
                            }.buttonStyle(.plain).pointingHandCursor()
                                .contextMenu { Button("Read") { AppRouter.shared.openComic(comic, origin: .collections) } }
                        }
                    }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 24)
                }.preservingVerticalScrollPosition("collections:smart:" + collection.id)
            }
        }
    }
}

/// Per-smart-list dismissals. Hiding a comic from one derived list leaves its reading state and
/// other smart-list memberships intact. A new read clears the effective dismissal automatically.
@MainActor
@Observable
final class SmartCollectionDismissalStore {
    static let shared = SmartCollectionDismissalStore()
    private(set) var revision = 0
    private var dismissedAt: [String: Double]
    private let defaultsKey = "smartCollections.dismissedItems"

    private init() {
        dismissedAt = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
    }

    func hide(_ comic: Comic, from kind: SmartCollectionKind) {
        dismissedAt[key(for: comic, kind: kind)] = Date().timeIntervalSince1970
        persist()
        revision &+= 1
    }

    func isHidden(_ comic: Comic, from kind: SmartCollectionKind) -> Bool {
        // Reading the observable revision makes smart-list views refresh after context-menu use.
        _ = revision
        guard let hiddenTime = dismissedAt[key(for: comic, kind: kind)] else { return false }
        let lastRead = CentralStore.lastReadDate(forKey: comic.readingKey)?.timeIntervalSince1970 ?? 0
        return lastRead <= hiddenTime
    }

    func relocate(from source: URL, to destination: URL) {
        var moved: [String: Double] = [:]
        for (key, time) in dismissedAt {
            guard let divider = key.firstIndex(of: "|") else { moved[key] = time; continue }
            let path = String(key[key.index(after: divider)...])
            let updated = LibraryModel.relocatedPath(path, from: source.path, to: destination.path) ?? path
            moved[String(key[...divider]) + updated] = time
        }
        dismissedAt = moved
        persist()
        revision &+= 1
    }

    var snapshot: [String: Double] { dismissedAt }

    private func key(for comic: Comic, kind: SmartCollectionKind) -> String {
        "\(kind.rawValue)|\(comic.readingKey)"
    }

    private func persist() {
        UserDefaults.standard.set(dismissedAt, forKey: defaultsKey)
    }
}

/// Built-in, dynamic collections derived from the library and streamed reading history.
/// Smart collections are intentionally not persisted: their contents always reflect current library state.
enum SmartCollectionKind: String, CaseIterable, Identifiable, Sendable {
    case continueReading
    case recentlyRead
    case unread
    case completed
    case withChapters
    case recentlyAdded
    case offline
    case upNext
    case rediscover

    var id: String { rawValue }

    var title: String {
        switch self {
        case .continueReading: return "Continue Reading"
        case .recentlyRead: return "Recently Read"
        case .unread: return "Unread"
        case .completed: return "Completed"
        case .withChapters: return "With Chapters"
        case .recentlyAdded: return "Recently Added"
        case .offline: return "Offline"
        case .upNext: return "Up Next"
        case .rediscover: return "Rediscover"
        }
    }

    var icon: String {
        switch self {
        case .continueReading: return "play.circle.fill"
        case .recentlyRead: return "clock.arrow.circlepath"
        case .unread: return "circle"
        case .completed: return "checkmark.circle.fill"
        case .withChapters: return "bookmark.fill"
        case .recentlyAdded: return "sparkles"
        case .offline: return "checkmark.icloud"
        case .upNext: return "forward.end"
        case .rediscover: return "shuffle"
        }
    }

    var subtitle: String {
        switch self {
        case .continueReading: return "Pick up where you left off"
        case .recentlyRead: return "Your latest reading activity"
        case .unread: return "Never started"
        case .completed: return "Finished comics"
        case .withChapters: return "Comics with chapter markers"
        case .recentlyAdded: return "New series and comics in your library"
        case .offline: return "Downloaded issues ready to read without internet"
        case .upNext: return "The next unread issues in your local series"
        case .rediscover: return "Unread comics from your library"
        }
    }

    @MainActor
    static func homeShelves(in library: LibraryModel) -> [(kind: SmartCollectionKind, comics: [Comic])] {
        allCases.compactMap { kind in
            let comics = kind.comics(in: library)
            return comics.isEmpty ? nil : (kind, comics)
        }
    }

    @MainActor
    func comics(in library: LibraryModel) -> [Comic] {
        let local = library.comics.filter { !$0.isRemote }
        let dismissals = SmartCollectionDismissalStore.shared

        func visible(_ comics: [Comic]) -> [Comic] {
            comics.filter { !dismissals.isHidden($0, from: self) }
        }

        switch self {
        case .upNext, .rediscover:
            return library.homeSnapshot?.shelves.first { $0.kind == self }?.comics ?? []
        case .continueReading:
            return visible(library.continueReading)

        case .recentlyRead:
            return visible(library.recentlyRead)

        case .unread:
            return visible(local
                .filter { ReadingStatus.of($0.progress) == .unread }
                .sorted(by: titleSort))

        case .completed:
            return visible(local
                .filter { ReadingStatus.of($0.progress) == .completed }
                .sorted(by: titleSort))

        case .withChapters:
            return visible(local
                .filter { $0.chapterCount > 0 }
                .sorted(by: titleSort))

        case .recentlyAdded:
            return RecentlyAddedEntry.grouped(visible(local), roots: library.folders).map(\.comic)
        case .offline:
            return visible(library.offlineComics.sorted(by: titleSort))
        }
    }

    private func titleSort(_ lhs: Comic, _ rhs: Comic) -> Bool {
        lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    private func creationDate(for url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
}

/// One Smart Collection tile.
struct SmartCollectionFolderCard: View {
    let kind: SmartCollectionKind
    let comics: [Comic]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile {
                    mosaic
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: kind.icon)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))

                        Text(kind.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .cardCaptionAlignment()

                    if kind != .recentlyAdded {
                        Text("\(comics.count) item\(comics.count == 1 ? "" : "s")")
                            .font(.caption2).foregroundStyle(.white.opacity(0.5)).cardCaptionAlignment()
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                NSCursor.pointingHand.set()
            case .ended:
                hovering = false
                NSCursor.arrow.set()
            }
        }
    }

    @ViewBuilder
    private var mosaic: some View {
        if comics.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: kind.icon)
                    .font(.system(size: 34))
                    .foregroundStyle(.white.opacity(0.35))
                Text(kind.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let gap: CGFloat = 2

                VStack(spacing: gap) {
                    HStack(spacing: gap) {
                        comicCover(at: 0)
                        comicCover(at: 1)
                    }
                    HStack(spacing: gap) {
                        comicCover(at: 2)
                        comicCover(at: 3)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    @ViewBuilder
    private func comicCover(at index: Int) -> some View {
        if comics.indices.contains(index) {
            let comic = comics[index]
            Group {
                if let cover = comic.coverURL {
                    LocalComicCover(url: cover, archive: nil, comicKey: comic.readingKey)
                } else if comic.isArchive {
                    LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                } else {
                    Image(systemName: "book.closed")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.25))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        } else {
            Color.clear
        }
    }
}

/// Minimal local cover renderer used by Smart Collection mosaics.
struct LocalComicCover: View {
    let url: URL?
    let archive: URL?
    var comicKey: String? = nil
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }

    var body: some View {
        Group {
            if let image {
                CroppedCoverImage(image: image, comicKey: comicKey)
            } else {
                Image(systemName: "book.closed")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.25))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: (url?.absoluteString ?? "") + (archive?.path ?? "") + ":\(coverPixels)") {
            if let url {
                image = url.isFileURL
                    ? await ThumbnailCache.shared.thumbnail(for: url, maxPixel: coverPixels)
                    : await RemoteImageCache.shared.image(for: url, maxPixel: coverPixels)
            } else if let archive {
                let source = await ArchiveCover.make(for: archive)
                if let source {
                    image = await ThumbnailCache.shared.thumbnail(for: source, maxPixel: coverPixels)
                }
            }
        }
        .onDisappear { image = nil }
    }
}

/// The items inside a Smart Collection. The parent Collections screen owns the toolbar and
/// back navigation; this view only renders the dynamic grid.
struct SmartCollectionItemsView: View {
    let kind: SmartCollectionKind
    var query = ""
    var order: CollectionItemOrder = .added
    @State private var library = LibraryModel.shared

    private var comics: [Comic] {
        let filtered = kind.comics(in: library).filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.title.localizedStandardContains(query)
        }
        return CollectionSortSupport.ordered(filtered, by: order)
    }

    var body: some View {
        Group {
            if kind == .recentlyAdded {
                recentlyAddedGrid
            } else if comics.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    ScrollView {
                        LazyVGrid(
                            columns: GridStyle.columns(geo.size.width),
                            alignment: .leading,
                            spacing: GridStyle.rowSpacing
                        ) {
                            ForEach(comics) { comic in
                            Button {
                                AppRouter.shared.openComic(comic, origin: .collections)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverTile {
                                        if let cover = comic.coverURL {
                                            LocalComicCover(url: cover, archive: nil, comicKey: comic.readingKey)
                                        } else if comic.isArchive {
                                            LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                                        } else {
                                            Image(systemName: "book.closed")
                                                .font(.largeTitle)
                                                .foregroundStyle(.white.opacity(0.25))
                                        }
                                    }

                                    Text(TitleCleaner.clean(comic.title))
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(2, reservesSpace: true)
                                        .cardCaptionAlignment()
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Read") {
                                    AppRouter.shared.openComic(comic, origin: .collections)
                                }
                                ComicFormatMenu(comicKey: comic.readingKey)
                                Button("Hide from \(kind.title)") {
                                    SmartCollectionDismissalStore.shared.hide(comic, from: kind)
                                }
                                if let entry = OfflineComicStore.shared.displayEntry(for: comic.url) {
                                    Button("Remove offline copy", role: .destructive) { DownloadManager.shared.removeOffline(entry) }
                                }
                                if comic.url.isFileURL {
                                    Button("Open in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([comic.url])
                                    }
                                } else {
                                    Button("Open source website") { NSWorkspace.shared.open(comic.url) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, GridStyle.hPadding)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
                }
            }
        }
        }
        .onAppear {
            library.refreshForNavigation()
        }
        .task(id: library.homeSnapshotID) {
            if kind == .recentlyAdded || kind == .upNext || kind == .rediscover { await library.refreshHomeSnapshot() }
        }
    }

    private var recentlyAddedGrid: some View {
        let entries = (library.homeSnapshot?.recentlyAddedEntries ?? []).filter { entry in
            query.isEmpty || entry.title.localizedStandardContains(query) || entry.members.contains { $0.title.localizedStandardContains(query) }
        }
        let sorted = RecentlyAddedEntry.ordered(entries, by: order)
        return GeometryReader { geometry in
            ScrollView {
                LazyVGrid(columns: GridStyle.columns(geometry.size.width), spacing: GridStyle.rowSpacing) {
                    ForEach(sorted) { entry in
                        RecentlyAddedCard(entry: entry) { AppRouter.shared.openRecentlyAdded(entry) }
                    }
                }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 24)
            }
        }.overlay {
            if library.homeSnapshot == nil { ProgressView("Loading library…") }
            else if entries.isEmpty { emptyState }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: kind.icon)
                .font(.system(size: 42))
                .foregroundStyle(.white.opacity(0.35))

            Text(kind.title)
                .font(.title2.bold())

            Text(kind.subtitle)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HomeSnapshotVersion: Hashable, Sendable {
    let library: Int
    let history: Int
    let offline: Int
    let dismissals: Int
    let reading: Int
    var discoverySeed: Int = 0
}

struct HomeLibrarySnapshot: Sendable {
    let shelves: [(kind: SmartCollectionKind, comics: [Comic])]
    let buildMilliseconds: Double
    var recentlyAddedEntries: [RecentlyAddedEntry] = []
}

struct HomeSnapshotInput: Sendable {
    let comics: [Comic]
    let history: [RemoteReadingHistory.ReadIssue]
    let offline: [OfflineComicStore.Entry]
    let offlineDirectory: URL
    let dismissals: [String: Double]
    var roots: [URL] = []
    var discoverySeed: Int = 0
}

/// All filesystem reads, protected-resource preparation, and sorting happen off the UI executor.
enum HomeSnapshotBuilder {
    static func build(_ input: HomeSnapshotInput) throws -> HomeLibrarySnapshot {
        let started = ReaderPerformance.now()
        struct Record {
            let comic: Comic
            let key: String
            let title: String
            let readAt: Date?
        }
        // Scope the directory listing to this build so later saves are visible on refresh.
        let directory = CentralStore.stateDir
        let names: Set<String>?
        if input.comics.count + input.history.count >= 128,
           let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            names = Set(files.filter { $0.hasSuffix(".json") })
        } else {
            names = nil // Direct reads for small libraries or an unavailable listing.
        }
        var stateURLs: [String: URL] = [:]
        var states: [String: ComicState?] = [:]
        var dates: [String: Date?] = [:]
        func state(for key: String) -> ComicState? {
            if let hit = states[key] { return hit }
            if names?.isEmpty == true { return nil }
            let filename = CentralStore.sha256(key) + ".json"
            if let names, !names.contains(filename) { return nil }
            let url = directory.appendingPathComponent(filename)
            stateURLs[key] = url
            let state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ComicState.self, from: $0) }
            states[key] = .some(state)
            return state
        }
        func record(_ comic: Comic) -> Record {
            let key = comic.readingKey
            let state = state(for: key)
            let date: Date?
            if let hit = dates[key] { date = hit }
            else {
                if state?.readingQualified == false { date = nil }
                else if let saved = state?.lastReadAt { date = saved }
                else {
                    date = stateURLs[key].flatMap { url in
                        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                    }
                }
                dates[key] = .some(date)
            }
            let updated = comic.withReadingState(state)
            return Record(comic: updated, key: key, title: updated.title, readAt: date)
        }
        let offline = input.offline.filter {
            OfflineComicStore.valid($0, in: input.offlineDirectory.appendingPathComponent($0.id))
        }
        var offlineRecords: [Record] = []
        var offlineCovers: [String: URL] = [:]
        for entry in offline {
            try Task.checkCancellation()
            guard let url = entry.comic.pageURL else { continue }
            let cover = input.offlineDirectory.appendingPathComponent(entry.id).appendingPathComponent(entry.filenames[0])
            offlineCovers[entry.comic.readingKey] = cover
            let pages = entry.resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }
            offlineRecords.append(record(Comic(url: url, series: entry.comic.series ?? entry.comic.title,
                isArchive: false, coverURL: cover, pageCount: pages.count, progress: nil, chapterCount: 0,
                metaTitle: entry.comic.title, tooltip: "Available offline", remotePages: pages, onlineIdentity: entry.comic.onlineIdentity)))
        }
        var scanned: [Record] = []
        for comic in input.comics { try Task.checkCancellation(); scanned.append(record(comic)) }
        var all = scanned
        var seen = Set(all.map(\.key))
        for issue in input.history {
            try Task.checkCancellation()
            guard let url = URL(string: issue.key), seen.insert(issue.readingKey).inserted,
                  let saved = state(for: issue.readingKey), let count = saved.pageCount, count > 0,
                  let index = saved.lastIndex, index >= 0 else { continue }
            let pages = issue.pageResources?.map { PluginResourceRegistry.shared.boundURL(for: $0) }
                ?? issue.pages.compactMap(URL.init(string:))
            let cover = offlineCovers[issue.readingKey] ?? issue.coverResource.map { PluginResourceRegistry.shared.boundURL(for: $0) }
                ?? issue.cover.flatMap(URL.init(string:)) ?? pages.first
            all.append(record(Comic(url: url, series: issue.series, isArchive: false, coverURL: cover,
                pageCount: count, progress: nil, chapterCount: 0, metaTitle: issue.title, tooltip: nil, remotePages: pages, onlineIdentity: issue.onlineIdentity)))
        }
        func byTitle(_ a: Record, _ b: Record) -> Bool {
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.comic.url.path < b.comic.url.path : order == .orderedAscending
        }
        func visible(_ records: [Record], in kind: SmartCollectionKind) -> [Comic] {
            if input.dismissals.isEmpty { return records.map(\.comic) }
            return records.filter {
                guard let hidden = input.dismissals["\(kind.rawValue)|\($0.key)"] else { return true }
                return ($0.readAt?.timeIntervalSince1970 ?? 0) > hidden
            }.map(\.comic)
        }
        let local = scanned.filter { !$0.comic.isRemote }.sorted(by: byTitle)
        let reading = all.filter { $0.comic.progress != nil }.sorted {
            let left = $0.readAt ?? .distantPast, right = $1.readAt ?? .distantPast
            return left == right ? byTitle($0, $1) : left > right
        }
        let added = local
        let addedEntries = RecentlyAddedEntry.grouped(visible(added, in: .recentlyAdded), roots: input.roots,
                                                     alreadyTitleSorted: true)
        let localComics = local.map(\.comic)
        let readDates = Dictionary(local.compactMap { record in record.readAt.map { (record.key, $0) } },
                                   uniquingKeysWith: { first, _ in first })
        let next = HomeRecommendations.upNext(localComics, roots: input.roots, readDates: readDates)
        let recordsByID = Dictionary(local.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let shelves = SmartCollectionKind.allCases.compactMap { kind -> (kind: SmartCollectionKind, comics: [Comic])? in
            let records: [Record]
            switch kind {
            case .upNext: records = next.compactMap { recordsByID[$0.id] }
            case .rediscover:
                let candidates = visible(local, in: .rediscover)
                records = HomeRecommendations.rediscover(candidates, seed: input.discoverySeed)
                    .compactMap { recordsByID[$0.id] }
            case .continueReading:
                records = Array(reading.filter { guard let p = $0.comic.progress else { return false }; return p.count > 0 && p.page >= 3 && p.page < p.count }.prefix(15))
            case .recentlyRead: records = Array(reading.filter { $0.readAt != nil }.prefix(20))
            case .unread: records = local.filter { ReadingStatus.of($0.comic.progress) == .unread }
            case .completed: records = local.filter { ReadingStatus.of($0.comic.progress) == .completed }
            case .withChapters: records = local.filter { $0.comic.chapterCount > 0 }
            case .recentlyAdded: records = added
            case .offline: records = offlineRecords.sorted(by: byTitle)
            }
            let comics = kind == .recentlyAdded ? addedEntries.map(\.comic) : visible(records, in: kind)
            return comics.isEmpty ? nil : (kind, comics)
        }
        try Task.checkCancellation()
        return HomeLibrarySnapshot(shelves: shelves, buildMilliseconds: ReaderPerformance.milliseconds(since: started), recentlyAddedEntries: addedEntries)
    }
}

/// A folder's chapter/issue files occupy one Recently Added slot, including a series folder
/// configured as a library root. Opening a group uses the real folder browser, never the reader.
struct RecentlyAddedEntry: Identifiable, Sendable {
    let comic: Comic
    let folder: URL?
    let count: Int
    let members: [Comic]
    let addedAt: Date
    var id: String { folder?.path ?? comic.id }
    var title: String { folder.map { TitleCleaner.clean($0.lastPathComponent) } ?? comic.title }
    var group: LibraryGroup? {
        folder.map { LibraryGroup(url: $0, coverURL: comic.coverURL,
                                  coverArchive: comic.isArchive ? comic.url : nil, count: count) }
    }

    static func ordered(_ entries: [Self], by order: CollectionItemOrder) -> [Self] {
        if order == .added { return entries }
        let dated = entries.map { entry -> (Self, Double) in
            let value: Double
            switch order {
            case .recentlyRead:
                value = entry.members.compactMap { CentralStore.lastReadDate(forKey: $0.readingKey)?.timeIntervalSince1970 }.max() ?? 0
            case .mostProgress: value = entry.members.map { $0.progress?.fraction ?? 0 }.max() ?? 0
            default: value = 0
            }
            return (entry, value)
        }
        return dated.sorted { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            let comparison = left.0.title.localizedStandardCompare(right.0.title)
            if comparison == .orderedSame { return left.0.id < right.0.id }
            return order == .titleDescending ? comparison == .orderedDescending : comparison == .orderedAscending
        }.map(\.0)
    }

    static func grouped(_ comics: [Comic], roots: [URL], alreadyTitleSorted: Bool = false,
                        date: (Comic) -> Date = { (try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }) -> [Self] {
        var buckets: [String: [(Comic, Date)]] = [:]
        for comic in comics {
            let parent = comic.url.deletingLastPathComponent().standardizedFileURL.path
            let key = comic.url.isFileURL ? "folder|" + parent : "comic|" + comic.id
            buckets[key, default: []].append((comic, date(comic)))
        }
        return buckets.values.map { members in
            // Filtering a title-sorted shelf preserves each folder's member order.
            let issues = members.map(\.0)
            let ordered = alreadyTitleSorted ? issues : ComicTitleSort.ordered(issues)
            let first = ordered[0]
            return Self(comic: first, folder: members.count > 1 ? first.url.deletingLastPathComponent() : nil,
                        count: members.count, members: ordered, addedAt: members.map(\.1).max() ?? .distantPast)
        }.sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

struct RecentlyAddedCard: View {
    let entry: RecentlyAddedEntry
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile {
                    LocalComicCover(url: entry.comic.coverURL, archive: entry.comic.isArchive ? entry.comic.url : nil, comicKey: entry.comic.readingKey)
                }
                .overlay(alignment: .bottomTrailing) {
                    if entry.folder != nil {
                        Image(systemName: "folder.fill")
                            .font(.caption.weight(.semibold)).padding(6)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    }
                }
                Text(entry.title).font(.callout.weight(.semibold))
                    .foregroundStyle(.white).lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.folder == nil ? entry.title : "\(entry.title), \(entry.count) items")
        .accessibilityHint(entry.folder == nil ? "Read comic" : "Browse folder")
        .contextMenu {
            if entry.folder == nil { ComicFormatMenu(comicKey: entry.comic.readingKey) }
        }
    }
}


// Home recommendations use prepared reading state and never perform file I/O.
enum HomeRecommendations {
    static func completed(_ comic: Comic) -> Bool {
        ReadingStatus.of(comic.progress) == .completed
    }

    static func unread(_ comic: Comic) -> Bool {
        ReadingStatus.of(comic.progress) == .unread
    }

    static func upNext(_ comics: [Comic], roots: [URL], readDates: [String: Date]) -> [Comic] {
        guard comics.contains(where: completed) else { return [] }
        let eligible = comics.filter {
            !$0.isRemote && $0.url.isFileURL
                && LibraryIssueNavigation.isSeriesFolder($0.url.deletingLastPathComponent(), roots: roots)
        }
        let groups = Dictionary(grouping: eligible, by: { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let candidates: [(comic: Comic, date: Date)] = groups.values.compactMap { series in
            // Continue Reading already represents a series with an unfinished issue.
            guard series.contains(where: completed),
                  !series.contains(where: { !unread($0) && !completed($0) }) else { return nil }
            let ordered = series.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            guard let last = ordered.lastIndex(where: completed),
                  ordered.indices.contains(last + 1), unread(ordered[last + 1]) else { return nil }
            return (ordered[last + 1], readDates[ordered[last].id] ?? .distantPast)
        }
        return candidates.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.comic.id < $1.comic.id
        }.map(\.comic)
    }

    static func rediscover(_ comics: [Comic], seed: Int, limit: Int = 18) -> [Comic] {
        guard limit > 0 else { return [] }
        // Stable seeded ordering avoids jumping covers on hover, navigation or relaunch.
        func rank(_ key: String) -> UInt64 {
            var value: UInt64 = 14695981039346656037
            for byte in ("\(seed)|" + key).utf8 {
                value = (value ^ UInt64(byte)) &* 1099511628211
            }
            return value
        }
        let eligible = comics.filter { !$0.isRemote && unread($0) }
        let ranked: [(comic: Comic, rank: UInt64)] = eligible.map { ($0, rank($0.id)) }
        let ordered = ranked.sorted { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            return left.comic.id < right.comic.id
        }
        return ordered.prefix(limit).map { $0.comic }
    }
}
