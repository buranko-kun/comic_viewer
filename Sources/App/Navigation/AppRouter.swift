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
    private let readingCollections: CollectionStore
    private let readerModel: AppModel
    private let navigationLibrary: LibraryModel
    private let downloads: DownloadManager
    private let navigationDefaults: UserDefaults?
    private var restoringNavigation = false
    private var history = NavigationHistory()
    private var localContext: NavigationSnapshot?

    init(collectionStore: CollectionStore? = nil, model: AppModel? = nil, defaults: UserDefaults? = nil, library: LibraryModel? = nil,
         downloads: DownloadManager? = nil) {
        readingCollections = collectionStore ?? .shared
        readerModel = model ?? .shared
        navigationLibrary = library ?? .shared
        self.downloads = downloads ?? .shared
        navigationDefaults = defaults
        restoringNavigation = true
        collectionQueries = defaults?.dictionary(forKey: "navigation.collectionQueries") as? [String: String] ?? [:]
        if let archive = NavigationArchive.load(from: defaults) {
            localContext = archive.local
            history = NavigationHistory(back: archive.back, forward: archive.forward)
            restore(archive.current)
        }
        restoringNavigation = false
    }

    enum Route: String, Codable { case library, local, onlineSearch, reader, browse, collections }
    var route: Route = .library {
        willSet { if route == .local && newValue != .local { localContext = snapshot } }
        didSet { persistNavigation() }
    }
    var localQuery = "" { didSet { persistNavigation() } }
    private var collectionQueries: [String: String] = [:] {
        didSet {
            navigationDefaults?.set(collectionQueries, forKey: "navigation.collectionQueries")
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

    private func persistNavigation() {
        guard !restoringNavigation, route != .reader, let navigationDefaults else { return }
        NavigationArchive(current: snapshot, local: localContext, back: history.back,
                          forward: history.forward).save(to: navigationDefaults)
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
        leaveReadingList()
        route = .local
        path = []
        selectedComic = nil
    }

    func navigateToAncestor(_ index: Int) {
        guard path.indices.contains(index) else { return }
        rememberNavigation()
        path = Array(path.prefix(index + 1))
        selectedComic = nil
    }

    func openCollection(_ id: String) {
        rememberNavigation()
        leaveReadingList()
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
        leaveReadingList()
        selectedCollection = nil
        selectedSmartCollection = kind.rawValue
        route = .collections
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
    private var readerComic: Comic?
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

    func downloadedURL(for item: CollectionItem) -> URL? {
        downloads.downloadedURL(for: item, libraryComics: navigationLibrary.comics)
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
    struct ReadingListSession {
        let collectionID: String
        let entryID: String
        let comicPath: String
        let bounds: Range<Int>
    }
    private(set) var readingListSession: ReadingListSession?
    private var readingListOpenToken = 0

    var nextReadingListEntry: ReadingListEntry? {
        guard let session = readingListSession,
              let entries = readingCollections.collection(session.collectionID)?.readingOrder,
              let index = entries.firstIndex(where: { $0.id == session.entryID }),
              entries.indices.contains(index + 1) else { return nil }
        return entries[index + 1]
    }

    func saveReadingListProgress() {
        guard let session = readingListSession,
              readerModel.currentComicKey == CentralStore.key(for: URL(fileURLWithPath: session.comicPath)),
              !readerModel.isOpening,
              var entries = readingCollections.collection(session.collectionID)?.readingOrder,
              let index = entries.firstIndex(where: { $0.id == session.entryID }) else { return }
        let model = readerModel
        guard session.bounds.contains(model.index), model.items.indices.contains(model.index) else { return }
        entries[index].lastIndex = model.index
        entries[index].resumePageKey = model.items[model.index].lastPathComponent
        entries[index].completed = entries[index].completed || model.index == session.bounds.upperBound - 1
        readingCollections.setReadingOrder(entries, in: session.collectionID)
    }

    func openReadingListEntry(collectionID: String, entryID: String, fromEnd: Bool = false) async throws {
        readingListOpenToken += 1
        let token = readingListOpenToken
        guard let entry = readingCollections.collection(collectionID)?.readingOrder?.first(where: { $0.id == entryID }),
              let path = entry.comicPath else { throw ReadingListSupport.Failure.unlinked }
        guard FileManager.default.fileExists(atPath: path) else { throw ReadingListSupport.Failure.missingFile }
        let comic = ReadingListSupport.comic(at: path, library: navigationLibrary)
        let pages = await navigationLibrary.readingListPages(of: comic)
        let chapters = await navigationLibrary.resolveChapters(of: comic)
        try Task.checkCancellation()
        guard token == readingListOpenToken else { return }
        let bounds = try ReadingListSupport.bounds(for: entry, pages: pages, chapterIndices: chapters.map(\.index))
        let start = fromEnd ? bounds.upperBound - 1 : ReadingListSupport.resumeIndex(for: entry, pages: pages, bounds: bounds)
        saveReadingListProgress()
        readerComic = comic
        readerOrigin = .collections
        selectedCollection = collectionID
        selectedComic = nil
        readingListSession = ReadingListSession(collectionID: collectionID, entryID: entryID, comicPath: path, bounds: bounds)
        readerModel.open(urls: [comic.url], startIndex: start)
        route = .reader
    }

    func openAdjacentReadingListEntry(offset: Int) async throws {
        guard let session = readingListSession,
              let entries = readingCollections.collection(session.collectionID)?.readingOrder,
              let index = entries.firstIndex(where: { $0.id == session.entryID }),
              entries.indices.contains(index + offset) else { return }
        try await openReadingListEntry(collectionID: session.collectionID, entryID: entries[index + offset].id, fromEnd: offset < 0)
    }

    private func leaveReadingList() {
        saveReadingListProgress()
        readingListSession = nil
        readingListOpenToken += 1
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
        selectedComic = nil
        path.append(group.url)
    }

    /// Open an issue: if it has chapters, drill into the chapter level; otherwise read it.
    func openIssue(_ comic: Comic, origin: ReaderOrigin = .home) {
        rememberNavigation()
        if comic.chapterCount > 0 {
            selectedComic = comic
            selectedComicOrigin = origin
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
        leaveReadingList()
        readerComic = comic
        selectedComic = nil
        readerModel.open(urls: [comic.url], startIndex: startIndex)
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
        leaveReadingList()
        selectedComic = nil
        readerComic = comic
        readerOrigin = origin
        if comic.isRemote { readerModel.openRemote(comic, startIndex: startIndex) }   // web comic / series issue
        else { readerModel.open(urls: [comic.url], startIndex: startIndex) }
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
        readerComic = readerComic?.relocated(from: source, to: destination)
        localContext = localContext.map(remap)
        readerReturnContext = readerReturnContext.map(remap)
        history.remap(remap)
        if let session = readingListSession {
            readingListSession = ReadingListSession(collectionID: session.collectionID, entryID: session.entryID,
                comicPath: LibraryModel.relocatedPath(session.comicPath, from: source.path, to: destination.path) ?? session.comicPath, bounds: session.bounds)
        }
        if let oldKey = readerModel.currentComicKey,
           let newKey = LibraryModel.relocatedPath(oldKey, from: source.path, to: destination.path) {
            let index = readerModel.index
            readerModel.relocatePersistence(to: newKey)
            if route == .reader { readerModel.open(urls: [URL(fileURLWithPath: newKey)], startIndex: index) }
        }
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
        selectedComic = nil
        path = [group.url]
        route = .library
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
        leaveReadingList()
        readerComic = comic
        readerOrigin = selectedComicOrigin
        readerModel.open(urls: [comic.url], startIndex: index)
        route = .reader
    }

    /// Open an ad-hoc file/folder (⌘O, drag, Open-With) straight into the reader.
    func openExternal(_ urls: [URL]) {
        if route != .reader { readerReturnContext = snapshot }
        readerBundle = nil
        rememberNavigation()
        leaveReadingList()
        readerComic = urls.first.flatMap { url in
            navigationLibrary.comics.first { $0.url.standardizedFileURL == url.standardizedFileURL }
        }
        readerOrigin = .home
        readerModel.open(urls: urls)
        route = .reader
    }

    func refreshReader() {
        if let comic = readerComic {
            let position = readerModel.index
            if comic.isRemote { readerModel.openRemote(comic, startIndex: position) }
            else { readerModel.open(urls: [comic.url], startIndex: position) }
        } else { readerModel.refreshPage() }
    }

    func resetReaderReading(removingChapters: Bool) {
        readerModel.resetReading(removingChapters: removingChapters)
        if let comic = readerComic {
            navigationLibrary.resetState(comic, removingChapters: removingChapters)
        } else {
            navigationLibrary.rescan()
        }
    }

    /// Return to the library, refreshing progress badges from the just-read comic.
    func showLibrary() {
        readerModel.flushCurrentState()
        navigationLibrary.refreshForNavigation(comicKey: readerModel.currentComicKey, chapterCount: readerModel.chapterEntries.count)
        route = .library
    }

    /// Explicit Home navigation always returns to the dashboard.
    func showHome() {
        rememberNavigation()
        leaveReadingList()
        route = .library
        path = []
        selectedComic = nil
        selectedComicOrigin = .home
        showLibrary()
    }

    /// Restore the local library's previous folder, selection and query.
    func showLocal() {
        guard route != .local else { return }
        rememberNavigation()
        leaveReadingList()
        route = .local
        if let localContext { restore(localContext) }
        else { path = []; selectedComic = nil }
    }

    /// Open the unified online search surface.
    func showOnlineSearch(query: String = "") {
        rememberNavigation()
        leaveReadingList()
        OnlineSearchState.shared.query = query
        route = .onlineSearch
    }

    func showOnlineRoot() {
        rememberNavigation()
        leaveReadingList()
        route = .browse
    }

    /// Open the online section.
    func showOnline() { leaveReadingList(); route = .browse }

    /// Return to the previously browsed collection.
    func showCollections() {
        rememberNavigation()
        leaveReadingList()
        selectedSmartCollection = nil
        route = .collections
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
                readerModel.flushCurrentState()
                navigationLibrary.refreshForNavigation(comicKey: readerModel.currentComicKey, chapterCount: readerModel.chapterEntries.count)
                if let session = readingListSession {
                    leaveReadingList()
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
                readerModel.flushCurrentState()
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
