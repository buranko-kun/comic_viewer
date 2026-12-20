import Foundation

/// Owns the active comic and dispatches reader operations. The router owns screen transitions.
@MainActor
final class ReaderCoordinator {
    private let readerModel: AppModel
    private let navigationLibrary: LibraryModel
    private let downloads: DownloadManager
    private var readerComic: Comic?

    init(model: AppModel, library: LibraryModel, downloads: DownloadManager) {
        readerModel = model
        navigationLibrary = library
        self.downloads = downloads
    }

    func offlineComic(for comic: RemoteComic) -> Comic? {
        let store = readerModel.offlineStore
        guard let entry = store.entry(for: comic) else { return nil }
        return store.readingComic(for: entry)
    }

    func recordRemoteIssue(_ comic: Comic) {
        readerModel.remoteHistory.record(comic, offlineStore: readerModel.offlineStore)
    }

    func downloadedURL(for item: CollectionItem) -> URL? {
        downloads.downloadedURL(for: item, libraryComics: navigationLibrary.comics)
    }

    func openLocal(_ comic: Comic, startIndex: Int?) {
        readerComic = comic
        readerModel.open(urls: [comic.url], startIndex: startIndex)
    }

    func open(_ comic: Comic, startIndex: Int?) {
        readerComic = comic
        if comic.isRemote { readerModel.openRemote(comic, startIndex: startIndex) }   // web comic / series issue
        else { readerModel.open(urls: [comic.url], startIndex: startIndex) }
    }

    func openExternal(_ urls: [URL]) {
        readerComic = urls.first.flatMap { url in
            navigationLibrary.comics.first { $0.url.standardizedFileURL == url.standardizedFileURL }
        }
        readerModel.open(urls: urls)
    }

    func relocate(from source: URL, to destination: URL, reopen: Bool) {
        readerComic = readerComic?.relocated(from: source, to: destination)
        if let oldKey = readerModel.currentComicKey,
           let newKey = LibraryModel.relocatedPath(oldKey, from: source.path, to: destination.path) {
            let index = readerModel.index
            readerModel.relocatePersistence(to: newKey)
            if reopen { readerModel.open(urls: [URL(fileURLWithPath: newKey)], startIndex: index) }
        }
    }

    func releaseComic() { readerComic = nil }

    func refreshReader() {
        if let comic = readerComic { open(comic, startIndex: readerModel.index) }
        else { readerModel.refreshPage() }
    }

    func resetReaderReading(removingChapters: Bool) {
        readerModel.resetReading(removingChapters: removingChapters)
        if let comic = readerComic {
            navigationLibrary.resetState(comic, removingChapters: removingChapters)
        } else {
            navigationLibrary.rescan()
        }
    }

    func flushProgress() {
        readerModel.flushCurrentState()
        navigationLibrary.refreshForNavigation(comicKey: readerModel.currentComicKey, chapterCount: readerModel.chapterEntries.count)
    }
}
