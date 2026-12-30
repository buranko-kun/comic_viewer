import SwiftUI
import AppKit
import Observation

/// The stateful reading session for one currently-open comic.
///
/// ReaderSession owns the active reading session, image loading, orientation and reader caches.
/// Navigation and chapter semantics live in ReaderNavigation; persistence lives in ReaderStateStore. AppModel remains responsible for
/// deciding *how to open* a URL/source and delegates the resulting page set to this session.
@MainActor
@Observable
final class ReaderSession {
    private var navigation = ReaderNavigation()
    private(set) var current: DisplayImage?
    private(set) var renderTick = 0
    private(set) var failedName: String?
    private(set) var failedURL: URL?
    private(set) var transientMessage: String?
    private(set) var isOpening = false
    private(set) var isLoadingPage = false
    var canRetryPage: Bool { failedURL != nil && items.indices.contains(index) && items[index] == failedURL }
    private(set) var openingName: String?
    private(set) var comicTitle: String?

    var items: [URL] { navigation.items }
    var isLocalSource: Bool { !source.isRemote && items.first?.isFileURL == true }
    var index: Int { navigation.index }
    var chapters: Set<String> { navigation.chapters }
    var chapterNames: [String: String] { navigation.chapterNames }
    private var comicKey: String?
    private var manualRotate: Bool?
    private var loadTask: Task<Void, Never>?
    private var source: ReaderPageSource = .local(streamer: nil)
    private var openSeq = 0

    static let cacheBudget = 64 * 1024 * 1024
    @ObservationIgnored private var cache = ReaderSession.makeCache()
    private static func makeCache() -> ImageCache {
        ImageCache(maxBytes: cacheBudget, maxPages: 3)
    }

    // Native continuous hosts already load a page beyond each viewport edge.
    private let readingLayout: @MainActor () -> ReaderSettings.ReadingLayout

    init(readingLayout: @escaping @MainActor () -> ReaderSettings.ReadingLayout = { .pages }) {
        self.readingLayout = readingLayout
    }

    var decodeStats: (count: Int, firstMS: Double?) {
        get async {
            let active = cache
            return await (active.decodeCount, active.firstDecodeMS)
        }
    }
    private func replacePageCache() {
        let previous = cache.remotePages
        cache = Self.makeCache()
        if source.isRemote { Task { await previous.close() } }
    }

    var remoteCacheBytes: Int { get async { await cache.remotePages.estimatedMemoryBytes } }
    var decodedCacheBytes: Int { get async { await cache.estimatedMemoryBytes } }
    private let stateStore = ReaderStateStore()
    private var loadToken = 0
    @ObservationIgnored private var readAhead = PageReadAhead()
    @ObservationIgnored private var comparison = PreviewComparison()
    private var openStartedAt: UInt64?

    var counter: String {
        items.isEmpty ? "" : "\(index + 1) / \(items.count)"
    }

    var currentName: String? {
        items.indices.contains(index) ? items[index].lastPathComponent : nil
    }

    /// Whether the current comic is rendered in rotated landscape mode.
    var readingPortrait: Bool {
        manualRotate ?? (ComicFormatStore.shared.isHorizontal(comicKey) ? false : ReaderSettings.shared.defaultView.rotated)
    }

    /// Stable library/state key for the currently opened comic.
    var currentComicKey: String? { comicKey }

    /// Bumped every time a comic begins opening.
    var openGeneration: Int { openSeq }

    /// Reset session state for a new source while keeping the reader object alive.
    ///
    /// Returns the generation used to reject stale asynchronous work from a previous source.
    @discardableResult
    func prepareForOpen(name: String, remote: Bool) -> Int {
        loadTask?.cancel()
        loadTask = nil
        replacePageCache()
        readAhead = PageReadAhead()
        stateStore.cancel()

        current = nil
        isLoadingPage = false
        failedName = nil
        failedURL = nil
        isOpening = true
        openingName = name
        let pathName = name as NSString
        comicTitle = !remote && ArchiveExtractor.extensions.contains(pathName.pathExtension.lowercased())
            ? pathName.deletingPathExtension : name
        source = remote ? .remote : .local(streamer: nil)
        manualRotate = nil
        openSeq += 1
        openStartedAt = ReaderPerformance.now()
        ReaderPerformance.event("reader_open source=\(remote ? "remote" : "local")")
        return openSeq
    }

    func setStreamer(_ streamer: ArchiveStreamer?) {
        guard !source.isRemote else { return }
        source = .local(streamer: streamer)
    }

    func setOfflinePages(_ pages: [URL: URL]) {
        source = .offline(pages: pages)
    }

    func applyComicFormatPreference() {
        manualRotate = nil
    }

    @discardableResult
    func toggleReadingRotation() -> String {
        manualRotate = !readingPortrait
        return readingPortrait ? "Vertical (pages rotated)" : "Horizontal (as-is)"
    }

    @discardableResult
    func toggleDefaultReadingRotation() -> String {
        let settings = ReaderSettings.shared
        settings.defaultView = settings.defaultView == .horizontal ? .vertical : .horizontal
        manualRotate = nil
        return "Default rotation: \(settings.defaultView.label)"
    }

    /// Shared setup used by folder, archive and multi-file opens.
    func beginComic(
        items newItems: [URL],
        folder newFolder: URL?,
        comicKey newKey: String?,
        legacyStateURLs newLegacy: [URL] = [],
        initialImage: URL? = nil,
        start explicitStart: Int? = nil
    ) {
        comicKey = newKey
        stateStore.configure(
            comicKey: newKey,
            legacyStateURLs: newLegacy
        )

        navigation.configure(
            items: newItems,
            folder: newFolder
        )

        loadState()

        // A negative explicit index counts from the end (-1 is the last page). This lets
        // issue-to-issue navigation target the previous archive's final page without needing
        // to pre-scan or extract that archive just to learn its page count.
        var start = explicitStart.map { $0 < 0 ? items.count + $0 : $0 } ?? 0
        if let initialImage, let i = items.firstIndex(of: initialImage) {
            start = i
            if i == 0, let r = navigation.resumeIndex(), r != 0 {
                start = r
                transientMessage = "Resumed — \(r + 1) / \(items.count)"
            }
        } else if explicitStart == nil, let r = navigation.resumeIndex() {
            start = r
            if r != 0 {
                transientMessage = "Resumed — \(r + 1) / \(items.count)"
            }
        }

        guard navigation.goTo(index: ReadingPosition.clamped(start, count: items.count)) else { return }
        scheduleSaveState()
        reload()
    }

    func finishOpening() {
        isOpening = false
        openingName = nil
    }

    // MARK: Navigation

    func next() {
        guard navigation.next() else { return }
        scheduleSaveState()
        reload()
    }

    func prev() {
        guard navigation.prev() else { return }
        scheduleSaveState()
        reload()
    }

    func first() {
        guard navigation.first() else { return }
        scheduleSaveState()
        reload()
    }

    func last() {
        guard navigation.last() else { return }
        scheduleSaveState()
        reload()
    }

    func goTo(index: Int) {
        guard navigation.goTo(index: index) else { return }
        scheduleSaveState()
        reload()
    }

    // MARK: Loading

    /// Load a nearby scrolling page through the active archive/offline/source transport without
    /// changing the selected page or recording progress for a page the user hasn't reached.
    func continuousPage(at page: Int, maxPixel: Int, preview: PagePreviewHandler? = nil) async -> DisplayImage? {
        guard items.indices.contains(page) else { return nil }
        let generation = openSeq, url = items[page], source = source
        let image = await source.loadVisiblePage(primary: url, maxPixel: maxPixel, cache: cache, preview: preview)
        guard !Task.isCancelled, generation == openSeq else { return nil }
        return image
    }

    func residentContinuousPage(at page: Int) -> DisplayImage? {
        guard items.indices.contains(page), !source.isRemote,
              let url = source.localURL(for: items[page]),
              let image = cache.residentPage(for: url) else { return nil }
        Task { [cache] in await cache.markDisplayed(url) }
        return image
    }

    func retryPage() {
        guard canRetryPage else { return }
        reload()
    }

    func refreshPage() { reload() }

    private func reload() {
        let requestedAt = ReaderPerformance.now()
        guard items.indices.contains(index) else {
            current = nil
            return
        }

        loadTask?.cancel()
        loadToken += 1
        let token = loadToken
        let cache = cache
        let url = items[index]
        let maxPixel = Self.displayMaxPixel()
        let source = source
        failedName = nil
        failedURL = nil
        isLoadingPage = true

        loadTask = Task { [weak self] in
            guard let self else { return }

            let signpost = ReaderPerformance.begin("Reader Page Load")
            defer { ReaderPerformance.end("Reader Page Load", signpost) }

            // Decode while resolving inherited settings. Publish only when both are ready.
            guard !Task.isCancelled, token == loadToken else { return }
            let remotePaged = source.isRemote && readingLayout() == .pages
            if remotePaged {
                readAhead.turn(at: requestedAt)
                let near = navigation.remoteNeighbors(ahead: readAhead.depth)
                let targets = navigation.remoteNeighbors(ahead: readAhead.depth, includeTail: true)
                await cache.remotePages.focus(on: [url] + targets, maxPixel: maxPixel,
                    concurrency: readAhead.concurrency, nearCount: near.count)
                guard !Task.isCancelled, token == loadToken else { return }
            }
            // Exclude opening a book from the page-turn comparison.
            let arm: Int?
            if remotePaged, PreviewComparison.enabled, openStartedAt == nil {
                let assigned = comparison.allowPreview(rapid: readAhead.rapid) ? 0 : 1
                arm = assigned
                OnlinePageMetrics.totals.withLock { $0.arms[assigned].started += 1 }
            } else { arm = nil }
            let gate = PreviewGate(start: requestedAt, rapid: readAhead.rapid)
            defer { gate.finish() }
            let preview: PagePreviewHandler = { [weak self] image in
                gate.offer { [weak self] in
                    guard let self, self.loadToken == token, self.cache === cache,
                          self.isLoadingPage, self.readingLayout() == .pages else { return false }
                    self.current = image
                    self.renderTick &+= 1
                    self.isLoadingPage = false
                    self.finishOpening()
                    let elapsed = ReaderPerformance.milliseconds(since: requestedAt)
                    OnlinePageMetrics.totals.withLock {
                        $0.previews += 1
                        $0.recordVisible(elapsed)
                        if let arm { $0.arms[arm].first(elapsed, preview: true) }
                    }
                    ReaderPerformance.metric("reader_page_preview", milliseconds: ReaderPerformance.milliseconds(since: requestedAt))
                    if let start = self.openStartedAt {
                        ReaderPerformance.metric("reader_first_visible_page", milliseconds: ReaderPerformance.milliseconds(since: start))
                        self.openStartedAt = nil
                    }
                    return true
                }
            }
            async let decoded = source.loadVisiblePage(
                primary: url, maxPixel: maxPixel, cache: cache,
                preview: remotePaged && arm != 1 ? preview : nil
            )
            if let comicKey { await ComicFormatStore.shared.load(comicKey) }
            let img = await decoded
            gate.finish()

            guard !Task.isCancelled, token == loadToken else { return }
            ReaderPerformance.metric("reader_page_ready", milliseconds: ReaderPerformance.milliseconds(since: requestedAt))
            let hadPreview = gate.shown
            if remotePaged, img != nil {
                let elapsed = ReaderPerformance.milliseconds(since: requestedAt)
                OnlinePageMetrics.totals.withLock {
                    $0.recordFull(elapsed, arm: arm, hadPreview: hadPreview)
                }
            }
            isLoadingPage = false
            if img != nil || !hadPreview { current = img }
            // Keep the reader's zoom and pan when replacing the same page.
            if !hadPreview { renderTick &+= 1 }

            if let openStartedAt {
                ReaderPerformance.metric(
                    "reader_first_visible_page",
                    milliseconds: ReaderPerformance.milliseconds(since: openStartedAt)
                )
                self.openStartedAt = nil
            }
            failedName = (img == nil) ? url.lastPathComponent : nil
            failedURL = (img == nil) ? url : nil

            finishOpening()

            guard !Task.isCancelled, token == loadToken else { return }

            guard readingLayout() == .pages, !source.isRemote else { return }
            let ns = navigation.neighbors()
            await source.prefetch(ns, maxPixel: maxPixel, cache: cache)
        }
    }

    // MARK: Chapters

    var isCurrentChapter: Bool {
        navigation.isCurrentChapter
    }

    var orderedChapters: [(page: Int, name: String)] {
        navigation.orderedChapters
    }

    var chapterEntries: [
        (ordinal: Int, page: Int, index: Int, url: URL, name: String)
    ] {
        navigation.chapterEntries
    }

    func firstOfChapter() {
        guard navigation.firstOfChapter() else { return }
        scheduleSaveState()
        reload()
    }

    func lastOfChapter() {
        guard navigation.lastOfChapter() else { return }
        scheduleSaveState()
        reload()
    }

    var readingProgress: Double {
        navigation.readingProgress
    }

    @discardableResult
    func toggleChapter() -> String {
        let message = navigation.toggleChapter()
        saveState()
        return message
    }

    @discardableResult
    func nextChapter() -> String {
        let message = navigation.nextChapter()
        guard message != "No chapters" else { return message }
        scheduleSaveState()
        reload()
        return message
    }

    @discardableResult
    func prevChapter() -> String {
        let message = navigation.prevChapter()
        guard message != "No chapters" else { return message }
        scheduleSaveState()
        reload()
        return message
    }

    func jumpToChapter(orderedIndex: Int) {
        guard navigation.jumpToChapter(orderedIndex: orderedIndex) else { return }
        scheduleSaveState()
        reload()
    }

    func renameChapter(atIndex i: Int, to name: String) {
        guard navigation.renameChapter(atIndex: i, to: name) else { return }
        saveState()
    }

    func deleteChapter(atIndex i: Int) {
        guard navigation.deleteChapter(atIndex: i) else { return }
        saveState()
    }

    func recordReadingActivity(seconds: TimeInterval) {
        stateStore.recordActivity(seconds: seconds, page: index)
        scheduleSaveState()
    }
    func relocatePersistence(to key: String) {
        stateStore.relocateDestination(to: key)
        comicKey = key
        saveState()
    }

    func flushState() { stateStore.flush() }

    func resetReading(removingChapters: Bool = false) {
        guard !items.isEmpty, !isOpening else { return }
        var state = navigation.makeState(comicKey: comicKey)
        state.lastPage = nil
        state.lastIndex = nil
        if removingChapters { state.chapters = []; state.chapterNames = [:] }
        navigation.loadState(state)
        navigation.first()
        stateStore.resetReading(state)
        reload()
    }

    // MARK: Per-comic state persistence

    private func loadState() {
        let result = stateStore.load()
        navigation.loadState(result.state)
        if let comicKey {
            ComicFormatStore.shared.remember(result.state?.horizontalFormat, for: comicKey)
        }

        if result.migratedFromLegacy {
            let migrated = saveState()
            if migrated.succeeded { stateStore.removeLegacyStateFiles() }
        }
    }

    private func scheduleSaveState() {
        stateStore.scheduleSave(
            navigation.makeState(comicKey: comicKey)
        )
    }

    @discardableResult
    private func saveState() -> ReaderStateStore.SaveResult {
        stateStore.save(
            navigation.makeState(comicKey: comicKey)
        )
    }

    // MARK: Helpers

    static func displayMaxPixel() -> Int {
        let longest = NSScreen.screens
            .map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
            .max() ?? 2880
        return min(8192, Int(longest.rounded(.up)))
    }

    func setFailure(name: String, url: URL) {
        if let openStartedAt {
            ReaderPerformance.metric(
                "reader_open_failed",
                milliseconds: ReaderPerformance.milliseconds(since: openStartedAt)
            )
            self.openStartedAt = nil
        }
        failedName = name
        failedURL = url
        current = nil
        finishOpening()
    }

    /// Cancel work belonging to the current session.
    func cancel() {
        openSeq += 1
        finishOpening()
        current = nil
        loadTask?.cancel()
        loadTask = nil
        replacePageCache()
        stateStore.close()
        navigation = ReaderNavigation()
        source = .local(streamer: nil)
        comicKey = nil
        comicTitle = nil
        failedName = nil
        failedURL = nil
        transientMessage = nil
        manualRotate = nil
        isLoadingPage = false
        openStartedAt = nil
    }
}
