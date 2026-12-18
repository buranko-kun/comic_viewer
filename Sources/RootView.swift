import SwiftUI
import AppKit

/// Stores vertical offsets for screens that are temporarily removed during navigation. SwiftUI
/// recreates the library and collection views when the reader opens, so their local scroll state
/// alone cannot restore the user's place when Escape returns to them.
@MainActor
enum VerticalScrollPositionMemory {
    static var offsets: [String: CGFloat] = (UserDefaults.standard.dictionary(forKey: "navigation.scrollOffsets") as? [String: Double] ?? [:]).mapValues { CGFloat($0) }
    private static var persistedOffsets = offsets
    static func hasPosition(for key: String) -> Bool { offsets[key] != nil }
    static func relocate(from source: String, to destination: String) {
        offsets = Dictionary(offsets.map { (LibraryModel.relocatedViewKey($0.key, from: source, to: destination), $0.value) }, uniquingKeysWith: { first, _ in first })
        persist()
    }
    static func persist() {
        guard offsets != persistedOffsets else { return }
        UserDefaults.standard.set(offsets.mapValues { Double($0) }, forKey: "navigation.scrollOffsets")
        persistedOffsets = offsets
    }
}

private struct VerticalScrollPositionProbe: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.configure(key: key)
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.configure(key: key)
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detachAndSave()
    }

    final class ProbeView: NSView {
        private var key = ""
        private weak var scrollView: NSScrollView?
        private weak var clipView: NSClipView?
        private var didRestore = false
        private var restoring = false
        private var pendingOffset: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        override func layout() {
            super.layout()
            attachIfNeeded()
        }

        func configure(key newKey: String) {
            guard key != newKey else { attachIfNeeded(); return }
            detachAndSave()
            key = newKey
            didRestore = false
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        func detachAndSave() {
            saveOffset()
            VerticalScrollPositionMemory.persist()
            if let clipView {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.boundsDidChangeNotification,
                    object: clipView
                )
            }
            clipView = nil
            scrollView = nil
        }

        private func attachIfNeeded() {
            guard !key.isEmpty else { return }
            if let window, let scrollView, scrollView.window === window, clipView === scrollView.contentView { return }
            var ancestor = superview
            while let view = ancestor, !(view is NSScrollView) { ancestor = view.superview }
            let found = (ancestor as? NSScrollView) ?? matchingScrollViewInWindow()
            guard let found else { return }
            let clip = found.contentView
            guard scrollView !== found || clipView !== clip else { return }

            detachAndSave()
            scrollView = found
            clipView = clip
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipBoundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )

            guard !didRestore else { return }
            didRestore = true
            pendingOffset = VerticalScrollPositionMemory.offsets[key]
            restoring = true
            let restoreKey = key
            for delay in [0.05, 0.25, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard self?.key == restoreKey else { return }
                    self?.restoreOffsetIfNeeded()
                    if delay == 0.5 { self?.restoring = false }
                }
            }
        }

        /// SwiftUI may host a representable overlay beside (rather than inside) the native
        /// NSScrollView. In that case, find the scroll view occupying the same window region.
        private func matchingScrollViewInWindow() -> NSScrollView? {
            guard let window, bounds.width > 0, bounds.height > 0 else { return nil }
            let probeRect = convert(bounds, to: nil)
            var candidates: [NSScrollView] = []
            func collect(_ view: NSView) {
                if let scroll = view as? NSScrollView { candidates.append(scroll) }
                for child in view.subviews { collect(child) }
            }
            if let content = window.contentView { collect(content) }

            let probeArea = max(1, probeRect.width * probeRect.height)
            return candidates
                .map { scroll -> (NSScrollView, CGFloat) in
                    let rect = scroll.convert(scroll.bounds, to: nil)
                    let intersection = rect.intersection(probeRect)
                    let area = intersection.isNull ? 0 : intersection.width * intersection.height
                    let coverage = area / probeArea
                    let viewportArea = rect.width * rect.height
                    return (scroll, coverage + min(viewportArea / probeArea, 1) * 0.001)
                }
                .filter { $0.1 > 0.5 }
                .max { $0.1 < $1.1 }?.0
        }

        @objc private func clipBoundsChanged() { saveOffset() }

        private func saveOffset() {
            guard !restoring, !key.isEmpty, let clipView else { return }
            VerticalScrollPositionMemory.offsets[key] = clipView.bounds.origin.y
        }

        private func restoreOffsetIfNeeded() {
            guard let scrollView, let clipView,
                  let saved = pendingOffset, saved > 0 else { return }
            let documentHeight = scrollView.documentView?.bounds.height ?? 0
            let viewportHeight = clipView.bounds.height
            guard documentHeight > viewportHeight else { return }
            let maximum = max(0, documentHeight - viewportHeight)
            clipView.scroll(to: CGPoint(x: clipView.bounds.origin.x, y: min(saved, maximum)))
            scrollView.reflectScrolledClipView(clipView)
        }
    }
}

extension View {
    /// Preserve this vertical scroll view's offset while its screen is offstage.
    func preservingVerticalScrollPosition(_ key: String) -> some View {
        overlay {
            VerticalScrollPositionProbe(key: key)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }
}

/// App-level navigation between the Library home and the Reader.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter(
        collectionStore: .shared,
        model: .shared,
        defaults: .standard,
        library: .shared
    )
    private let readingCollections: CollectionStore
    private let readerModel: AppModel
    private let navigationLibrary: LibraryModel
    private let navigationDefaults: UserDefaults?
    private var restoringNavigation = false
    private var backHistory: [NavigationSnapshot] = []
    private var forwardHistory: [NavigationSnapshot] = []
    private var localContext: NavigationSnapshot?

    init(collectionStore: CollectionStore? = nil, model: AppModel? = nil, defaults: UserDefaults? = nil, library: LibraryModel? = nil) {
        readingCollections = collectionStore ?? .shared
        readerModel = model ?? .shared
        navigationLibrary = library ?? .shared
        navigationDefaults = defaults
        restoringNavigation = true
        collectionQueries = defaults?.dictionary(forKey: "navigation.collectionQueries") as? [String: String] ?? [:]
        if let data = defaults?.data(forKey: "navigation.lastView") {
            if let archive = try? JSONDecoder().decode(NavigationArchive.self, from: data) {
                localContext = archive.local
                backHistory = archive.back
                forwardHistory = archive.forward
                restore(archive.current)
            } else if let saved = try? JSONDecoder().decode(NavigationSnapshot.self, from: data) {
                restore(saved)
            }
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


    private struct NavigationSnapshot: Codable, Equatable {
        var route: Route
        var path: [URL]
        var comic: Comic?
        var comicOrigin: ReaderOrigin
        var collection: String?
        var smartCollection: String?
        var localQuery: String
        var collectionQuery: String
    }

    private struct NavigationArchive: Codable {
        var current: NavigationSnapshot
        var local: NavigationSnapshot?
        var back: [NavigationSnapshot]
        var forward: [NavigationSnapshot]
    }

    private var snapshot: NavigationSnapshot {
        NavigationSnapshot(route: route, path: path, comic: selectedComic, comicOrigin: selectedComicOrigin,
                           collection: selectedCollection, smartCollection: selectedSmartCollection,
                           localQuery: localQuery, collectionQuery: collectionQuery)
    }

    private func persistNavigation() {
        guard !restoringNavigation, route != .reader, let navigationDefaults,
              let data = try? JSONEncoder().encode(NavigationArchive(current: snapshot, local: localContext, back: backHistory, forward: forwardHistory)) else { return }
        navigationDefaults.set(data, forKey: "navigation.lastView")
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
        if backHistory.last != snapshot { backHistory.append(snapshot) }
        if backHistory.count > 50 { backHistory.removeFirst() }
        forwardHistory = []
    }

    var canGoBack: Bool { !backHistory.isEmpty || route == .reader || !path.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty && route != .reader }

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
        guard let previous = backHistory.popLast() else { return escapeBack() }
        forwardHistory.append(snapshot)
        restore(previous)
        return true
    }

    func goForward() {
        guard route != .reader, let next = forwardHistory.popLast() else { return }
        backHistory.append(snapshot)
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
        DownloadManager.shared.downloadedURL(for: item, libraryComics: navigationLibrary.comics)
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
        backHistory = backHistory.map(remap)
        forwardHistory = forwardHistory.map(remap)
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

    /// Open the online source browser.
    func showBrowse() { leaveReadingList(); route = .browse }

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
                    if backHistory.last == returning { backHistory.removeLast() }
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

/// Keeps the native title bar in sync with the reader without adding another toolbar.
private struct ComicWindowTitle: NSViewRepresentable {
    let title: String?

    final class TitleView: NSView {
        var comicTitle: String? { didSet { updateTitle() } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTitle()
        }
        func updateTitle() {
            guard let window else { return }
            window.title = comicTitle ?? "Comic Viewer"
            window.titleVisibility = comicTitle == nil ? .hidden : .visible
        }
    }

    func makeNSView(context: Context) -> TitleView {
        let view = TitleView()
        view.comicTitle = title
        return view
    }
    func updateNSView(_ view: TitleView, context: Context) { view.comicTitle = title }
}

/// Switches between the Library grid and the Reader.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(LibraryModel.self) private var library
    @State private var collectionStore = CollectionStore.shared
    @State private var appKeyMonitor = KeyMonitor()
    @State private var cursorHider = CursorAutohider()
    /// Covers the first-frame layout (small window + placeholder cover icons) until the window
    /// is maximized and the initial scan settles, so launch doesn't look broken.
    @State private var showSplash = true

    private var routedContent: some View {
        Group {
            switch router.route {
            case .library:
                LibraryView()
                    .onAppear {
                        library.refreshForNavigation()
                    }
            case .local:
                LibraryView(localOnly: true)
                    .onAppear {
                        library.refreshForNavigation()
                    }
            case .onlineSearch:
                OnlineSearchView()
            case .reader:
                ContentView()
            case .browse:
                BrowseView()
            case .collections:
                CollectionsView()
            }
        }
        // A back navigation slides the current section off to the right and the previous in from
        // the left (driven by `withAnimation` in `escapeBack`); forward switches are instant.
        .id(router.route)
        .transition(.asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing)))
        .clipped()
    }

    var body: some View {
        Group {
            if router.route == .reader {
                routedContent
            } else {
                AppNavigationShell { routedContent }
            }
        }
        .focusedSceneValue(\.sectionRefresh, SectionRefreshAction {
            NotificationCenter.default.post(name: .refreshCurrentSection, object: nil)
        })
        .alert("Collection storage issue", isPresented: Binding(
            get: { collectionStore.persistenceError != nil },
            set: { if !$0 { collectionStore.clearPersistenceError() } }
        )) {
            Button("OK", role: .cancel) { collectionStore.clearPersistenceError() }
        } message: {
            Text(collectionStore.persistenceError ?? "")
        }
        .sheet(item: Bindable(router).downloadBundle) { bundle in
            DownloadBundleView(bundle: bundle)
                .environment(router)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await OfflineComicStore.shared.refreshAvailability()
                await DownloadManager.shared.refreshCompletedDownloads()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshCurrentSection)) { _ in
            switch router.route {
            case .library, .local: library.rescan()
            case .collections: CollectionStore.shared.reloadFromDisk(); library.rescan()
            case .reader: router.refreshReader()
            default: break // Online screens refresh their current level themselves.
            }
        }
        .background(ComicWindowTitle(title: router.route == .reader ? model.comicTitle : nil))
        .onAppear {
            appKeyMonitor.start(key: handleAppKey)
            cursorHider.start()
            if router.route == .library { maximizeWindow() }
        }
        .onDisappear {
            appKeyMonitor.stop()
            cursorHider.stop()
        }
        // The reader draws its own (rotation-aware) copy; here we cover library/online.
        .overlay { if router.showShortcuts && router.route != .reader {
            ShortcutsOverlay { router.showShortcuts = false }
        } }
        .overlay(alignment: .bottom) {
            AppNoticeBar()
        }
        .overlay { if showSplash { SplashView().transition(.opacity) } }
        .task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.45)) { showSplash = false }
        }
    }

    /// F toggles the app window's fullscreen state from every section, not only the reader.
    /// Escape remains owned by the active screen so it can pop that screen's navigation stack.
    private func handleAppKey(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "f",
              NSApp.modalWindow == nil else { return false }

        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        (event.window ?? NSApp.keyWindow)?.toggleFullScreen(nil)
        return true
    }

    /// Grow the window to fill the available screen (menu bar / Dock aside) — the library is
    /// meant to be seen big. Deferred so the window exists on first launch.
    private func maximizeWindow() {
        DispatchQueue.main.async {
            guard let win = NSApp.windows.first(where: { $0.isVisible }) ?? NSApp.mainWindow,
                  let screen = win.screen ?? NSScreen.main else { return }
            if win.frame != screen.visibleFrame { win.setFrame(screen.visibleFrame, display: true, animate: false) }
        }
    }
}

/// The app's keyboard-shortcuts cheat sheet, shown by ⌘/ (menu) or ? (reader). Tapping the
/// dimmed backdrop, or pressing Esc/?, dismisses it. Shared by `RootView` and the reader.
struct ShortcutsOverlay: View {
    var onClose: () -> Void = {}

    private let rows: [(String, String)] = [
        ("← ↑", "Previous page"),
        ("→ ↓ Space", "Next page"),
        ("Home / End", "First / Last page"),
        ("Shift + arrows", "Previous / Next chapter"),
        ("0–9 (row or keypad)", "Jump immediately; combine digits within 1 second"),
        ("Numbers, no chapters", "Issue number in the same folder"),
        ("Enter / Backspace / Esc", "Confirm / edit / cancel number"),
        ("⌘R", "Refresh current section"),
        ("O / P", "First / Last page of comic"),
        ("Q / W", "First / Last page of chapter"),
        ("⌘C", "Copy current page image"),
        ("C", "Toggle chapter"),
        ("T", "Chapter thumbnails"),
        ("+  −", "Zoom in / out (fit)"),
        ("Double-click", "Zoom to point"),
        ("Drag / arrows (zoomed)", "Pan"),
        ("Z", "Fit to screen / cycle fit mode"),
        ("H", "Toggle page number"),
        ("R", "Horizontal / Vertical view"),
        ("Shift + R", "Change default Horizontal / Vertical view"),
        ("F", "Toggle fullscreen"),
        ("⌘O", "Open file, folder, or archive"),
        ("⌘/", "Toggle this help"),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: onClose)
            VStack(alignment: .leading, spacing: 9) {
                Text("Keyboard Shortcuts").font(.title2.bold()).padding(.bottom, 4)
                ForEach(rows, id: \.0) { key, desc in
                    HStack(spacing: 16) {
                        Text(key).font(.system(.body, design: .monospaced))
                            .frame(width: 170, alignment: .leading)
                        Text(desc).foregroundStyle(.secondary)
                    }
                }
                Text("Press ⌘/ or Esc to close").font(.footnote)
                    .foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .transition(.opacity)
    }
}

/// Full-screen launch splash: app icon + name on black, shown while the window sizes and the
/// first library scan runs. Fades out from `RootView`.
struct SplashView: View {
    private var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Comic Viewer"
    }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 20) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 132, height: 132)
                Text(appName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                ProgressView()
                    .controlSize(.small).tint(.white.opacity(0.7))
            }
        }
        .ignoresSafeArea()
    }
}


/// A persistent sidebar on desktop; narrow windows open the full sidebar over the content.
struct AppNavigationShell<Content: View>: View {
    @AppStorage("navigation.sidebarExpanded") private var sidebarExpanded = true
    @State private var narrowDrawer = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900
            let expanded = wide && sidebarExpanded
            HStack(spacing: 0) {
                AppSidebar(expanded: expanded) {
                    if wide { sidebarExpanded.toggle() } else { narrowDrawer.toggle() }
                }
                .frame(width: expanded ? 220 : 56)
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .leading) {
                if !wide && narrowDrawer {
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.45)
                            .onTapGesture { narrowDrawer = false }
                            .accessibilityLabel("Close sidebar")
                        AppSidebar(expanded: true) { narrowDrawer = false }
                            .frame(width: 220)
                            .shadow(color: .black.opacity(0.4), radius: 18, x: 8)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: expanded)
            .animation(.easeInOut(duration: 0.18), value: narrowDrawer)
            .onChange(of: wide) { _, _ in narrowDrawer = false }
            .onReceive(NotificationCenter.default.publisher(for: .toggleNavigationSidebar)) { _ in
                if wide { sidebarExpanded.toggle() } else { narrowDrawer.toggle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sidebarDidNavigate)) { _ in narrowDrawer = false }
        }
    }
}

struct AppSidebar: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredRoute: AppRouter.Route?
    let expanded: Bool
    var toggle: () -> Void

    private var active: AppRouter.Route {
        if router.route == .onlineSearch { return .browse }
        if router.route == .library && (!router.path.isEmpty || router.selectedComic != nil) { return .local }
        return router.route
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if expanded {
                    Text("Comic Viewer").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                Button(action: toggle) { Image(systemName: "sidebar.left").frame(width: 32, height: 32) }
                    .sidebarTooltip(expanded ? "Collapse sidebar" : "Expand sidebar")
                    .accessibilityLabel(expanded ? "Collapse sidebar" : "Expand sidebar")
            }
            .padding(.horizontal, expanded ? 16 : 12)
            .frame(height: 54)

            VStack(spacing: 4) {
                destination("Home", icon: "house", route: .library) { router.showHome() }
                destination("Library", icon: "books.vertical", route: .local) { router.showLocal() }
                destination("Online", icon: "globe", route: .browse) { router.showOnlineRoot() }
                destination("Collections", icon: "rectangle.stack", route: .collections) { router.showCollections() }
            }
            .padding(.horizontal, 8)
            if expanded {
                let pinned = CollectionStore.shared.collections.filter { $0.pinned == true }
                if !pinned.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PINNED").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary).padding(.horizontal, 20)
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(pinned) { collection in
                                    Button {
                                        router.openCollection(collection.id)
                                        NotificationCenter.default.post(name: .sidebarDidNavigate, object: nil)
                                    } label: {
                                        Label(collection.name, systemImage: collection.readingOrder == nil ? "rectangle.stack" : "list.number")
                                            .font(.system(size: 13)).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                            .background(router.route == .collections && router.selectedCollection == collection.id
                                                ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    }
                                    .help(collection.name)
                                    .contextMenu { PinCollectionButton(collection: collection) }
                                }
                            }.padding(.horizontal, 8)
                        }.frame(maxHeight: 200)
                    }.padding(.top, 22)
                }
            }
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 4) {
                TransfersQueueButton(showLabel: expanded)
                    .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                    .padding(.horizontal, expanded ? 12 : 0).frame(height: 38)
                    .sidebarTooltip("Transfers", isEnabled: !expanded)
                Divider().overlay(.white.opacity(0.07)).padding(.vertical, 6)
                SettingsLink {
                    HStack(spacing: 12) {
                        Image(systemName: "gearshape").frame(width: 18)
                        if expanded { Text("Settings"); Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                    .padding(.horizontal, expanded ? 12 : 0).frame(height: 38)
                    .contentShape(Rectangle())
                }.sidebarTooltip("Settings", isEnabled: !expanded)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .buttonStyle(.plain).tint(.white)
        .foregroundStyle(.white.opacity(0.8))
        .frame(maxHeight: .infinity)
        .background(AppSurface(style: .sidebar))
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.06)).frame(width: 1) }
    }

    private func destination(_ title: String, icon: String, route: AppRouter.Route, action: @escaping () -> Void) -> some View {
        Button {
            action()
            NotificationCenter.default.post(name: .sidebarDidNavigate, object: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 18)
                if expanded { Text(title).lineLimit(1); Spacer(minLength: 0) }
            }
            .font(.system(size: 13, weight: active == route ? .medium : .regular))
            .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
            .padding(.horizontal, expanded ? 12 : 0).frame(height: 40)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [.white.opacity(active == route ? 0.13 : 0.07),
                                                  .white.opacity(active == route ? 0.055 : 0.025)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(active == route || hoveredRoute == route ? 1 : 0)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(AppSurface.edge, lineWidth: 1)
                    .opacity(active == route ? 0.7 : hoveredRoute == route ? 0.4 : 0)
                    .allowsHitTesting(false)
            }
            .foregroundStyle(active == route ? .white : .white.opacity(0.65))
            .contentShape(Rectangle())
        }
        .onHover { hoveredRoute = $0 ? route : nil }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hoveredRoute)
        .sidebarTooltip(title, shortcut: shortcut(for: route), isEnabled: !expanded)
        .dropDestination(for: String.self) { values, _ in
            guard route == .collections else { return false }
            let items = values.compactMap(CollectionItem.fromDrag)
            guard !items.isEmpty, let name = OrganizationPrompt.name(title: "New Collection") else { return false }
            let id = CollectionStore.shared.create(name: name, items: items)
            guard !id.isEmpty else { return false }
            router.showCollections()
            router.selectedCollection = id
            return true
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active == route ? .isSelected : [])
        .pointingHandCursor()
    }

    private func shortcut(for route: AppRouter.Route) -> String? {
        switch route {
        case .library: "⌘1"
        case .local: "⌘L"
        case .browse: "⌘B"
        case .collections: "⌘K"
        default: nil
        }
    }
}

private struct SidebarTooltipModifier: ViewModifier {
    let title: String
    var shortcut: String? = nil
    var isEnabled = true

    @State private var isHovering = false
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovering = $0 }
            .task(id: isHovering && isEnabled) {
                isVisible = false
                guard isEnabled, isHovering else { return }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { isVisible = true }
            }
            .overlay(alignment: .leading) {
                if isEnabled && isVisible {
                    HStack(spacing: 0) {
                        SidebarTooltipArrow()
                            .fill(Color(white: 0.16))
                            .frame(width: 7, height: 12)
                        HStack(spacing: 14) {
                            Text(title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.96))
                            if let shortcut {
                                Text(shortcut)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(AppSurface().clipShape(RoundedRectangle(cornerRadius: 8)))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(AppSurface.edge, lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.4), radius: 10, x: 0, y: 4)
                    }
                    .fixedSize()
                    .offset(x: 54)
                    .zIndex(1000)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(x: -3)))
                }
            }
    }
}

private struct SidebarTooltipArrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private extension View {
    func sidebarTooltip(
        _ title: String,
        shortcut: String? = nil,
        isEnabled: Bool = true
    ) -> some View {
        modifier(SidebarTooltipModifier(title: title, shortcut: shortcut, isEnabled: isEnabled))
    }
}

/// Reader clock, positioned in reading coordinates by ContentView. Hidden by default.
struct InterfaceClock: View {
    @AppStorage("interface.showClock") private var showClock = false
    @AppStorage("interface.clockPosition") private var position = "right"
    var body: some View {
        if showClock {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date, style: .time)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: position == "left" ? .leading : position == "center" ? .center : .trailing)
                    .padding(.horizontal, 16).padding(.top, 3)
            }.allowsHitTesting(false).accessibilityLabel("Clock")
        }
    }
}


// Browser history is distinct from moving up one folder.
struct NavigationHistoryButtons: View {
    @Environment(AppRouter.self) private var router
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Button { router.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!router.canGoBack).help("Back (⌘[)")
                Button { router.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!router.canGoForward).help("Forward (⌘])")
            }
            Menu {
                Button("Back") { router.goBack() }.disabled(!router.canGoBack)
                Button("Forward") { router.goForward() }.disabled(!router.canGoForward)
            } label: { Image(systemName: "arrow.left.arrow.right") }
                .help("Navigation history")
                .accessibilityLabel("Navigation history")
        }
    }
}
