import SwiftUI
import AppKit

/// App-level navigation between the Library home and the Reader.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter(
        collectionStore: .shared,
        model: .shared,
        defaults: .standard,
        library: .shared,
        downloads: .shared
    )
    private let readingList: ReadingListCoordinator
    private let reader: ReaderCoordinator
    private let navigationLibrary: LibraryModel
    private let navigationStore: NavigationStore?
    private var restoringNavigation = false
    private var history = NavigationHistory()
    private var localContext: NavigationSnapshot?

    init(collectionStore: CollectionStore? = nil, model: AppModel? = nil, defaults: UserDefaults? = nil, library: LibraryModel? = nil,
         downloads: DownloadManager? = nil) {
        let readerModel = model ?? AppModel.shared
        let library = library ?? LibraryModel.shared
        navigationLibrary = library
        reader = ReaderCoordinator(model: readerModel, library: library, downloads: downloads ?? .shared)
        readingList = ReadingListCoordinator(collections: collectionStore ?? .shared, model: readerModel, library: library)
        navigationStore = defaults.map { NavigationStore(defaults: $0) }
        restoringNavigation = true
        collectionQueries = navigationStore?.queries ?? [:]
        if let archive = navigationStore?.load() {
            localContext = archive.local
            history = NavigationHistory(back: archive.back, forward: archive.forward)
            restore(archive.current)
        }
        restoringNavigation = false
    }

    enum Route: String, Codable { case library, local, onlineSearch, reader, browse, collections }
    var route: Route = .library {
        willSet { if route == .local && newValue != .local { localContext = snapshot } }
        didSet {
            if oldValue == .reader && route != .reader { reader.releaseComic() }
            persistNavigation()
        }
    }
    var localQuery = "" { didSet { persistNavigation() } }
    private var collectionQueries: [String: String] = [:] {
        didSet {
            navigationStore?.queries = collectionQueries
            persistNavigation()
        }
    }
    var collectionQuery: String {
        get { collectionQueries[selectedSmartCollection.map { "smart:" + $0 } ?? selectedCollection ?? "__root"] ?? "" }
        set { collectionQueries[selectedSmartCollection.map { "smart:" + $0 } ?? selectedCollection ?? "__root"] = newValue }
    }
    /// Global "Keyboard Shortcuts" overlay toggle (menu ⌘/, or ? in the reader).
    var showShortcuts = false
    /// The collection currently opened in the Collections view (nil = the list of collections).
    var selectedCollection: String? {
        willSet { if selectedCollection != newValue && route == .collections { rememberNavigation() } }
        didSet { persistNavigation() }
    }
    var selectedSmartCollection: String? { didSet { persistNavigation() } }
    /// Orientation of the Library screen. The **library is enjoyed in landscape** (the reader
    /// is what goes portrait); a toolbar button can flip it.
    var libraryPortrait = false

    /// The sub-folder path drilled into within the library (empty = home / the roots' contents).
    /// Each element is a folder URL; the last one is the level currently shown.
    var path: [URL] = [] { didSet { persistNavigation() } }
    /// When set, the library shows the chapters of this comic (chapter level).
    var selectedComic: Comic? { didSet { persistNavigation() } }
    /// Where the currently selected comic was opened from before entering its chapter grid.
    private(set) var selectedComicOrigin: ReaderOrigin = .home { didSet { persistNavigation() } }

    private var snapshot: NavigationSnapshot {
        NavigationSnapshot(route: route, path: path, comic: selectedComic, comicOrigin: selectedComicOrigin,
                           collection: selectedCollection, smartCollection: selectedSmartCollection,
                           localQuery: localQuery, collectionQuery: collectionQuery)
    }

    // A navigation command can update several observable fields. Save only its
    // final snapshot, synchronously, so quitting immediately still restores it.
    @ObservationIgnored private var batchingNavigation = false
    private func withNavigationUpdate(_ update: () -> Void) {
        let nested = batchingNavigation
        batchingNavigation = true
        update()
        batchingNavigation = nested
        persistNavigation()
    }

    private func persistNavigation() {
        guard !batchingNavigation, !restoringNavigation, route != .reader, let navigationStore else { return }
        navigationStore.save(NavigationArchive(current: snapshot, local: localContext,
                                               back: history.back, forward: history.forward))
    }

    private func restore(_ saved: NavigationSnapshot) {
        restoringNavigation = true
        route = saved.route == .reader ? .library : saved.route
        path = saved.path
        selectedComic = saved.comic
        selectedComicOrigin = saved.comicOrigin
        selectedCollection = saved.collection
        selectedSmartCollection = saved.smartCollection
        localQuery = saved.localQuery
        collectionQuery = saved.collectionQuery
        restoringNavigation = false
        persistNavigation()
    }

    private func rememberNavigation() {
        guard !restoringNavigation, route != .reader else { return }
        history.record(snapshot)
    }

    var canGoBack: Bool { !history.back.isEmpty || route == .reader || !path.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty && route != .reader }

    func showLocalRoot() {
        rememberNavigation()
        withNavigationUpdate {
            readingList.leave()
            route = .local
            path = []
            selectedComic = nil
        }
    }

    func navigateToAncestor(_ index: Int) {
        guard path.indices.contains(index) else { return }
        rememberNavigation()
        withNavigationUpdate {
            path = Array(path.prefix(index + 1))
            selectedComic = nil
        }
    }

    func openCollection(_ id: String) {
        rememberNavigation()
        readingList.leave()
        let wasRestoring = restoringNavigation
        restoringNavigation = true
        selectedSmartCollection = nil
        selectedCollection = id
        route = .collections
        restoringNavigation = wasRestoring
        persistNavigation()
    }

    func showShelf(_ kind: SmartCollectionKind) {
        rememberNavigation()
        withNavigationUpdate {
            readingList.leave()
            selectedCollection = nil
            selectedSmartCollection = kind.rawValue
            route = .collections
        }
    }

    @discardableResult
    func goBack() -> Bool {
        if downloadBundle != nil { downloadBundle = nil; return true }
        if route == .reader { return escapeBack() }
        guard let previous = history.goBack(from: snapshot) else { return escapeBack() }
        restore(previous)
        return true
    }

    func goForward() {
        guard route != .reader, let next = history.goForward(from: snapshot) else { return }
        restore(next)
    }

    /// Where the reader was opened from, so the reader's Back button returns to the right context
    /// instead of always dropping to Home — matters when opening from the "Continue Reading" shelf.
    enum ReaderOrigin: Codable, Equatable {
        case home                       // default: back to the Home library
        case library(path: [URL])       // restore this drilled library folder (a local comic's series)
        case local                       // restore the flat local library
        case collections                 // restore the Collections screen
        case onlineSearch               // restore online search results
        case browse                     // restore the unified Online browser
    }
    var readerOrigin: ReaderOrigin = .home
    private var readerReturnContext: NavigationSnapshot?
    var downloadBundle: DownloadBundleRequest?
    private var readerBundle: DownloadBundleRequest?

    private func captureReaderContext(origin: ReaderOrigin) {
        guard route != .reader else { return }
        switch (origin, route) {
        case (.home, .library), (.library, .library), (.local, .local),
             (.collections, .collections), (.onlineSearch, .onlineSearch), (.browse, .browse):
            readerReturnContext = snapshot
        default: readerReturnContext = nil
        }
    }

    func openDownloadedURL(_ url: URL, title: String, origin: ReaderOrigin, startIndex: Int? = nil) {
        if url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame {
            NSWorkspace.shared.open(url)
            return
        }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            downloadBundle = DownloadBundleRequest(url: url, title: title, origin: origin, startIndex: startIndex)
        } else {
            openComic(ReadingListSupport.comic(at: url.path, library: navigationLibrary), origin: origin, startIndex: startIndex)
        }
    }

    func offlineComic(for comic: RemoteComic) -> Comic? { reader.offlineComic(for: comic) }

    func openStreamedIssue(_ comic: Comic, origin: ReaderOrigin, startIndex: Int?) {
        reader.recordRemoteIssue(comic)
        openComic(comic, origin: origin, startIndex: startIndex)
    }

    func downloadedURL(for item: CollectionItem) -> URL? {
        reader.downloadedURL(for: item)
    }

    func openDownloadedChoice(_ comic: Comic, in bundle: DownloadBundleRequest, reopenChooser: Bool = true) {
        downloadBundle = nil
        openComic(comic, origin: bundle.origin, startIndex: bundle.startIndex)
        if reopenChooser {
            var returningBundle = bundle
            returningBundle.selectedID = comic.id
            readerBundle = returningBundle
        }
    }

    var readingListSession: ReadingListCoordinator.ReadingListSession? { readingList.readingListSession }
    var nextReadingListEntry: ReadingListEntry? { readingList.adjacent(offset: 1) }

    func saveReadingListProgress() { readingList.saveReadingListProgress() }

    func openReadingListEntry(collectionID: String, entryID: String, fromEnd: Bool = false) async throws {
        guard let prepared = try await readingList.prepare(collectionID: collectionID, entryID: entryID, fromEnd: fromEnd),
              readingList.activate(prepared) else { return }
        readerOrigin = .collections
        selectedCollection = collectionID
        selectedComic = nil
        reader.openLocal(prepared.comic, startIndex: prepared.start)
        route = .reader
    }

    func openAdjacentReadingListEntry(offset: Int) async throws {
        guard let session = readingListSession, let entry = readingList.adjacent(offset: offset) else { return }
        try await openReadingListEntry(collectionID: session.collectionID, entryID: entry.id, fromEnd: offset < 0)
    }

    /// The folder whose contents the library is currently showing (nil = home).
    var currentDir: URL? { path.last }

    /// Drill into a sub-folder group (a series / sub-series).
    func openGroup(_ group: LibraryGroup) {
        if let comic = navigationLibrary.soleComic(in: group.url) {
            openIssue(comic, origin: route == .local ? .local : path.isEmpty ? .home : .library(path: path))
            return
        }
        rememberNavigation()
        withNavigationUpdate {
            selectedComic = nil
            path.append(group.url)
        }
    }

    /// Open an issue: if it has chapters, drill into the chapter level; otherwise read it.
    func openIssue(_ comic: Comic, origin: ReaderOrigin = .home) {
        rememberNavigation()
        if comic.chapterCount > 0 {
            withNavigationUpdate {
                selectedComic = comic
                selectedComicOrigin = origin
            }
        } else {
            openComic(comic, origin: origin)
        }
    }

    /// Continue into the following issue in a series from the reader's end-of-issue card.
    func openNextIssue(_ comic: Comic) {
        openComic(comic, origin: readerOrigin)
    }

    /// Move between adjacent local issues without returning to the chapter grid. A negative
    /// page index starts from the end of the issue (`-1` means its last page).
    func openAdjacentIssue(_ comic: Comic, startIndex: Int) {
        readingList.leave()
        selectedComic = nil
        reader.openLocal(comic, startIndex: startIndex)
        route = .reader
    }

    /// Back out of the chapter level to the folder listing.
    func closeComic() {
        let origin = selectedComicOrigin
        selectedComic = nil
        selectedComicOrigin = .home
        switch origin {
        case .collections: route = .collections
        case .onlineSearch: route = .onlineSearch
        case .browse: route = .browse
        default: break
        }
    }

    /// Open directly in the reader, retaining the caller's browsing origin.
    func openComic(_ comic: Comic, origin: ReaderOrigin = .home, startIndex: Int? = nil) {
        captureReaderContext(origin: origin)
        readerBundle = nil
        rememberNavigation()
        readingList.leave()
        selectedComic = nil
        readerOrigin = origin
        reader.open(comic, startIndex: startIndex)
        route = .reader
    }

    func relocateLibraryPaths(from source: URL, to destination: URL) {
        func moved(_ url: URL) -> URL {
            guard url.isFileURL, let path = LibraryModel.relocatedPath(url.path, from: source.path, to: destination.path) else { return url }
            return URL(fileURLWithPath: path)
        }
        func origin(_ value: ReaderOrigin) -> ReaderOrigin {
            if case .library(let path) = value { return .library(path: path.map(moved)) }
            return value
        }
        func remap(_ value: NavigationSnapshot) -> NavigationSnapshot {
            var updated = value
            updated.path = value.path.map(moved)
            updated.comic = value.comic?.relocated(from: source, to: destination)
            updated.comicOrigin = origin(value.comicOrigin)
            return updated
        }
        path = path.map(moved)
        selectedComic = selectedComic?.relocated(from: source, to: destination)
        selectedComicOrigin = origin(selectedComicOrigin)
        readerOrigin = origin(readerOrigin)
        localContext = localContext.map(remap)
        readerReturnContext = readerReturnContext.map(remap)
        history.remap(remap)
        readingList.relocate(from: source, to: destination)
        reader.relocate(from: source, to: destination, reopen: route == .reader)
        VerticalScrollPositionMemory.relocate(from: source.path, to: destination.path)
        persistNavigation()
    }

    func openRecentlyAdded(_ entry: RecentlyAddedEntry) {
        guard let group = entry.group else {
            openComic(entry.comic, origin: route == .collections ? .collections : .home)
            return
        }
        if let comic = navigationLibrary.soleComic(in: group.url) {
            openIssue(comic, origin: route == .collections ? .collections : .home)
            return
        }
        rememberNavigation()
        withNavigationUpdate {
            selectedComic = nil
            path = [group.url]
            route = .library
        }
    }

    /// Home shelves return to the same dashboard and scroll position on exit.
    func openFromShelf(_ comic: Comic) {
        openComic(comic, origin: .home)
    }

    /// Open a comic at a specific page index (the chapter start, or the resume page when the
    /// last-read page falls inside the chapter). Passing the index into `open` makes it survive an
    /// archive's asynchronous extraction (a follow-up `goTo` would run before the pages exist).
    func openChapter(in comic: Comic, at index: Int) {
        captureReaderContext(origin: selectedComicOrigin)
        readerBundle = nil
        readingList.leave()
        readerOrigin = selectedComicOrigin
        reader.openLocal(comic, startIndex: index)
        route = .reader
    }

    /// Open an ad-hoc file/folder (⌘O, drag, Open-With) straight into the reader.
    func openExternal(_ urls: [URL]) {
        if route != .reader { readerReturnContext = snapshot }
        readerBundle = nil
        rememberNavigation()
        readingList.leave()
        readerOrigin = .home
        reader.openExternal(urls)
        route = .reader
    }

    func refreshReader() { reader.refreshReader() }

    func resetReaderReading(removingChapters: Bool) {
        reader.resetReaderReading(removingChapters: removingChapters)
    }

    /// Return to the library, refreshing progress badges from the just-read comic.
    func showLibrary() {
        reader.flushProgress()
        route = .library
    }

    /// Explicit Home navigation always returns to the dashboard.
    func showHome() {
        rememberNavigation()
        withNavigationUpdate {
            readingList.leave()
            route = .library
            path = []
            selectedComic = nil
            selectedComicOrigin = .home
            reader.flushProgress()
        }
    }

    /// Restore the local library's previous folder, selection and query.
    func showLocal() {
        guard route != .local else { return }
        rememberNavigation()
        withNavigationUpdate {
            readingList.leave()
            route = .local
            if let localContext { restore(localContext) }
            else { path = []; selectedComic = nil }
        }
    }

    /// Open the unified online search surface.
    func showOnlineSearch(query: String = "") {
        rememberNavigation()
        readingList.leave()
        OnlineSearchState.shared.query = query
        route = .onlineSearch
    }

    func showOnlineRoot() {
        rememberNavigation()
        readingList.leave()
        route = .browse
    }

    /// Open the online section.
    func showOnline() { readingList.leave(); route = .browse }

    /// Return to the previously browsed collection.
    func showCollections() {
        rememberNavigation()
        withNavigationUpdate {
            readingList.leave()
            selectedSmartCollection = nil
            route = .collections
        }
    }

    /// Go up one level: reader/browse → library, chapter level → folder listing, then
    /// pop the folder path one step. At home there's nothing above, so it's a no-op. Returns
    /// true when it actually navigated. (The Browse view handles its own in-feed back stack.)
    @discardableResult
    func escapeBack() -> Bool {
        if downloadBundle != nil { downloadBundle = nil; return true }
        return withAnimation(Self.backSlide) {
            switch route {
            case .reader:
                defer {
                    if let bundle = readerBundle {
                        downloadBundle = bundle
                        readerBundle = nil
                    }
                }
                reader.flushProgress()
                if let session = readingListSession {
                    readingList.leave()
                    selectedComic = nil
                    selectedCollection = session.collectionID
                    route = .collections
                    return true
                }
                if let returning = readerReturnContext {
                    readerReturnContext = nil
                    history.discardReturn(to: returning)
                    restore(returning)
                    readerOrigin = .home
                    return true
                }
                // Only restore a chapter grid when the reader was entered from that grid.
                if let comic = selectedComic {
                    if case .collections = readerOrigin { route = .collections }
                    else if case .local = readerOrigin { route = .local }
                    else { route = .library }
                    selectedComic = comic
                    if case .library(let savedPath) = readerOrigin { path = savedPath }
                    return true
                }
                // Back returns to the context the reader was opened from (its series menu).
                switch readerOrigin {
                case .library(let p):
                    readerOrigin = .home
                    selectedComic = nil
                    path = p
                    route = .library
                    return true
                case .local:
                    readerOrigin = .home
                    selectedComic = nil
                    route = .local
                    return true
                case .collections:
                    readerOrigin = .home
                    route = .collections
                    return true
                case .onlineSearch:
                    readerOrigin = .home
                    route = .onlineSearch
                    return true
                case .browse:
                    readerOrigin = .home
                    route = .browse
                    return true
                case .home:
                    showLibrary()
                    return true
                }
            case .onlineSearch:
                route = .browse
                return true
            case .browse:
                let browse = BrowseState.shared
                if !browse.stack.isEmpty {
                    if let destination = browse.pop() { route = destination }
                } else { showHome() }
                return true
            case .local:
                if selectedComic != nil { closeComic(); return true }
                if !path.isEmpty { path.removeLast(); return true }
                showHome()
                return true
            case .collections:
                if selectedCollection != nil || selectedSmartCollection != nil {
                    selectedCollection = nil
                    selectedSmartCollection = nil
                    return true
                }
                showHome()
                return true
            case .library:
                if selectedComic != nil { closeComic(); return true }
                if !path.isEmpty { path.removeLast(); return true }
                return false
            }
        }
    }

    // (Online server selection lives in `OnlineServerStore`, below.)

    /// The slide timing used by every "back" navigation.
    static let backSlide: Animation = .easeInOut(duration: 0.3)
}
