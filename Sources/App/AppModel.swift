import Foundation
import Observation
import AppKit

/// Application-level facade.
///
/// Reader state and behavior live in ReaderSession. Source opening is handled by SourceOpener.
/// AppModel preserves the public API used by the UI, commands and headless tests.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private let reader: ReaderSession
    private let sourceOpener: SourceOpener

    let offlineStore: OfflineComicStore
    let remoteHistory: RemoteReadingHistory

    init(offlineStore: OfflineComicStore? = nil, remoteHistory: RemoteReadingHistory = .shared,
         readingLayout: @escaping @MainActor () -> ReaderSettings.ReadingLayout = { ReaderSettings.shared.readingLayout }) {
        let offline = offlineStore ?? OfflineComicStore.shared
        self.offlineStore = offline
        self.remoteHistory = remoteHistory
        let reader = ReaderSession(readingLayout: readingLayout)
        self.reader = reader
        self.sourceOpener = SourceOpener(reader: reader, offlineStore: offline, history: remoteHistory)
    }

    func setMemoryConstrained(_ constrained: Bool) async {
        await reader.setMemoryConstrained(constrained)
    }

    var items: [URL] { reader.items }
    var isLocalSource: Bool { reader.isLocalSource }
    var index: Int { reader.index }
    var decodeStats: (count: Int, firstMS: Double?) { get async { await reader.decodeStats } }
    var remoteCacheBytes: Int { get async { await reader.remoteCacheBytes } }
    var decodedCacheBytes: Int { get async { await reader.decodedCacheBytes } }
    var current: DisplayImage? { reader.current }
    var renderTick: Int { reader.renderTick }
    var failedName: String? { reader.failedName }
    var failedURL: URL? { reader.failedURL }
    var transientMessage: String? { reader.transientMessage }
    var isOpening: Bool { reader.isOpening }
    var isLoadingPage: Bool { reader.isLoadingPage }
    var canRetryPage: Bool { reader.canRetryPage }
    func retryPage() { reader.retryPage() }
    func refreshPage() { reader.refreshPage() }
    var openingName: String? { reader.openingName }
    var comicTitle: String? { reader.comicTitle }
    var chapters: Set<String> { reader.chapters }
    var chapterNames: [String: String] { reader.chapterNames }
    var counter: String { reader.counter }
    var currentName: String? { reader.currentName }
    var readingPortrait: Bool { reader.readingPortrait }
    var openGeneration: Int { reader.openGeneration }
    var currentComicKey: String? { reader.currentComicKey }
    var chapterIndices: [Int] { reader.chapterIndices }
    var orderedChapters: [(page: Int, name: String)] { reader.orderedChapters }
    var chapterEntries: [(ordinal: Int, page: Int, index: Int, url: URL, name: String)] { reader.chapterEntries }
    var isCurrentChapter: Bool { reader.isCurrentChapter }
    var readingProgress: Double { reader.readingProgress }

    @discardableResult
    func toggleReadingRotation() -> String { reader.toggleReadingRotation() }
    func applyComicFormatPreference() { reader.applyComicFormatPreference() }
    func toggleDefaultReadingRotation() -> String { reader.toggleDefaultReadingRotation() }
    func next() { reader.next() }
    func prev() { reader.prev() }
    func first() { reader.first() }
    func last() { reader.last() }

    func goTo(index: Int) { reader.goTo(index: index) }
    func residentContinuousPage(at index: Int) -> DisplayImage? {
        reader.residentContinuousPage(at: index)
    }
    func continuousPage(at index: Int, maxPixel: Int) async -> DisplayImage? {
        await reader.continuousPage(at: index, maxPixel: maxPixel)
    }
    func firstOfChapter() { reader.firstOfChapter() }
    func lastOfChapter() { reader.lastOfChapter() }

    @discardableResult
    func copyCurrentPage() -> Bool {
        guard !reader.isLoadingPage, let image = reader.current else { return false }
        return PageClipboard.copy(image.cgImage)
    }

    @discardableResult
    func toggleChapter() -> String { reader.toggleChapter() }
    @discardableResult
    func nextChapter() -> String { reader.nextChapter() }
    @discardableResult
    func prevChapter() -> String { reader.prevChapter() }
    func jumpToChapter(orderedIndex: Int) { reader.jumpToChapter(orderedIndex: orderedIndex) }
    func renameChapter(atIndex i: Int, to name: String) { reader.renameChapter(atIndex: i, to: name) }
    func deleteChapter(atIndex i: Int) { reader.deleteChapter(atIndex: i) }
    func recordReadingActivity(seconds: TimeInterval) { reader.recordReadingActivity(seconds: seconds) }
    func flushCurrentState() { reader.flushState() }
    func resetReading(removingChapters: Bool = false) { reader.resetReading(removingChapters: removingChapters) }
    func relocatePersistence(to key: String) { reader.relocatePersistence(to: key) }

    // MARK: Opening

    func open(urls: [URL], startIndex: Int? = nil) {
        sourceOpener.open(urls: urls, startIndex: startIndex)
    }

    func openRemote(_ comic: Comic, startIndex: Int? = nil) {
        sourceOpener.openRemote(comic, startIndex: startIndex)
    }

    func closeReader() {
        sourceOpener.cancel()
        reader.cancel()
    }

    /// Cancel all in-flight work and remove archive-session directories owned by the app.
    func cleanupTempDirs() {
        closeReader()
        Task { await ArchiveSessionManager.shared.cleanup() }
    }
}

@MainActor
enum PageClipboard {
    static func copy(_ image: CGImage, to pasteboard: NSPasteboard = .general) -> Bool {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        let copied = pasteboard.setData(png, forType: .png)
        if let tiff = bitmap.tiffRepresentation { _ = pasteboard.setData(tiff, forType: .tiff) }
        return copied
    }
}
