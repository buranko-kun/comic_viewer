import SwiftUI

/// The library: the configured root folders and the comics discovered inside them.
/// A **comic** is any folder that directly contains ≥1 image (its direct images are the
/// pages), or any archive file (.cbz/.cbr/…). Comics are grouped into **series** by the
/// first path component under their library root.
@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    private(set) var folders: [URL] = [] { didSet { contentRevision &+= 1; browser.invalidate() } }
    private(set) var contentRevision = 0
    private(set) var homeSnapshot: HomeLibrarySnapshot?
    private(set) var homeSnapshotBuildCount = 0
    private(set) var hasScanned = false

    private let browser = LibraryDirectoryBrowser()
    private var directoryIndex: LibraryDirectoryIndex? {
        get { browser.index }
        set { browser.index = newValue }
    }

    private(set) var directoryIndexBuilds = 0
    private(set) var directoryIndexMilliseconds: Double = 0
    @ObservationIgnored private var homeSnapshotVersion: HomeSnapshotVersion?

    private(set) var comics: [Comic] = [] { didSet { contentRevision &+= 1; browser.invalidate() } }
    private var directoryChildren: [String: [URL]] = [:] { didSet { contentRevision &+= 1; browser.invalidate() } }

    private(set) var discoverySeed = UserDefaults.standard.integer(forKey: "home.discoverySeed")

    func reshuffleDiscovery() {
        discoverySeed &+= 1
        if persistsConfiguration { UserDefaults.standard.set(discoverySeed, forKey: "home.discoverySeed") }
    }

    var homeSnapshotID: HomeSnapshotVersion {
        HomeSnapshotVersion(library: contentRevision, history: remoteHistory.revision,
            offline: offlineStore.revision, dismissals: SmartCollectionDismissalStore.shared.revision,
            reading: ReadingStateRevision.shared.value, discoverySeed: discoverySeed)
    }

    func refreshHomeSnapshot() async {
        let version = homeSnapshotID
        guard version != homeSnapshotVersion else { return }
        let input = HomeSnapshotInput(comics: comics, history: remoteHistory.issues, offline: offlineStore.entries,
            offlineDirectory: offlineStore.directory, dismissals: SmartCollectionDismissalStore.shared.snapshot, roots: folders, discoverySeed: discoverySeed)
        let worker = Task.detached(priority: .userInitiated) { try HomeSnapshotBuilder.build(input) }
        do {
            let snapshot = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, version == homeSnapshotID else { return }
            homeSnapshotVersion = version
            homeSnapshot = snapshot
            homeSnapshotBuildCount += 1
            ReaderPerformance.metric("home_snapshot items=\(comics.count)", milliseconds: snapshot.buildMilliseconds)
        } catch { /* A newer revision or leaving Home cancels obsolete work. */ }
    }

    /// Navigation refreshes one saved comic; discovery is handled by root watchers and Cmd+R.
    func refreshForNavigation(comicKey: String? = nil, chapterCount: Int? = nil) {
        if let comicKey { applyReadingState(comicKey: comicKey, chapterCount: chapterCount) }
        if !isScanning && !folders.isEmpty && (!hasScanned || !rootWatchers.allSatisfy { $0.isWatching || $0.isStarting }) { scan() }
    }

    private func position(forReadingKey key: String) -> Int? {
        if let directoryIndex { return directoryIndex.positions[key] }
        return comics.firstIndex { $0.readingKey == key }
    }

    func comic(forReadingKey key: String) -> Comic? {
        let source = comics // Observe changes even for an indexed miss.
        return position(forReadingKey: key).map { source[$0] }
    }

    func adjacentIssue(to current: Comic, offset: Int) -> Comic? {
        let parent = current.url.deletingLastPathComponent().standardizedFileURL
        guard LibraryIssueNavigation.isSeriesFolder(parent, roots: folders) else { return nil }
        let siblings: [Comic]
        if current.url.isFileURL, let directoryIndex {
            _ = contentRevision
            siblings = directoryIndex.entries(at: parent).comics
        } else {
            siblings = ComicTitleSort.ordered(comics.filter {
                $0.url.deletingLastPathComponent().standardizedFileURL == parent
            })
        }
        let key = current.readingKey
        guard let index = siblings.firstIndex(where: { $0.readingKey == key }) else { return nil }
        let target = index + offset
        return siblings.indices.contains(target) ? siblings[target] : nil
    }

    func applyReadingState(comicKey: String, chapterCount: Int? = nil) {
        if let index = position(forReadingKey: comicKey) {
            let updated = comics[index].withReadingState(readingState.load(forKey: comicKey), chapterCount: chapterCount)
            if comics[index] != updated {
                let prepared = directoryIndex?.updating(updated)
                comics[index] = updated
                directoryIndex = prepared
            }
        }
    }

    func recordCreatedFolder(_ folder: URL) {
        let parent = folder.deletingLastPathComponent().standardizedFileURL.path
        directoryChildren[parent, default: []].append(folder.standardizedFileURL)
    }
    private(set) var isScanning = false
    private var scanAgain = false
    private(set) var coverRevision = 0

    func setCustomCover(_ filename: String?, for folder: URL) throws {
        let key = CentralStore.key(for: folder)
        let destination = readingState.url(for: key)
        try ComicStateFiles.transaction(at: destination) {
            let previousDate = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.modificationDate] as? Date
            var state = try ComicStateFiles.existing(at: destination) ?? ComicState()
            if state.readingQualified == nil, state.lastPage == nil { state.readingQualified = false }
            state.path = key
            state.customCover = filename
            try readingState.save(state, forKey: key)
            if let previousDate { try? FileManager.default.setAttributes([.modificationDate: previousDate], ofItemAtPath: destination.path) }
        }
        coverRevision &+= 1
    }
    private var hidden: Set<String> = []   // standardized paths removed from the library (kept on disk)
    private let persistsConfiguration: Bool
    var persistsLibraryConfiguration: Bool { persistsConfiguration }
    let locationIndexURL: URL?
    let relocationCollections: CollectionStore?
    let readingState: LibraryReadingState
    let flushReader: @MainActor (String?) -> Void
    private let remoteHistory: RemoteReadingHistory
    private let offlineStore: OfflineComicStore
    var offlineComics: [Comic] { offlineStore.comics }

    init(remoteHistory: RemoteReadingHistory = .shared, offlineStore: OfflineComicStore? = nil, rootFolders: [URL]? = nil, initialComics: [Comic] = [], locationIndexURL: URL? = nil, collectionStore: CollectionStore? = nil,
         readingState: LibraryReadingState = LibraryReadingState(),
         flushReader: @escaping @MainActor (String?) -> Void = { key in
             let reader = AppModel.shared
             if key == nil || reader.currentComicKey == key { reader.flushCurrentState() }
         }) {
        self.flushReader = flushReader
        self.readingState = readingState
        self.remoteHistory = remoteHistory
        self.offlineStore = offlineStore ?? .shared
        persistsConfiguration = rootFolders == nil
        self.locationIndexURL = locationIndexURL ?? (rootFolders == nil ? CentralStore.baseDir.appendingPathComponent("library-locations.json") : nil)
        relocationCollections = collectionStore ?? (rootFolders == nil ? .shared : nil)
        folders = rootFolders ?? CentralStore.loadLibraryFolders()
        hidden = CentralStore.loadHiddenPaths()
        comics = initialComics
        conversion.didFinish = { [weak self] in self?.rescan() }
        updateRootWatchers()
    }

    func updateRootAfterMove(from source: URL, to destination: URL) {
        folders = folders.map { root in
            Self.relocatedPath(root.path, from: source.path, to: destination.path).map { URL(fileURLWithPath: $0) } ?? root
        }
        hidden = Set(hidden.map { Self.relocatedPath($0, from: source.path, to: destination.path) ?? $0 })
        if persistsConfiguration {
            CentralStore.saveLibraryFolders(folders)
            CentralStore.saveHiddenPaths(hidden)
        }
        updateRootWatchers()
    }

    func entries(at dir: URL?, matching candidates: [Comic]? = nil, hideEmptyFolders: Bool = false) -> (groups: [LibraryGroup], comics: [Comic]) {
        browser.entries(at: dir, folders: folders, comics: comics, children: directoryChildren,
                        matching: candidates, hideEmptyFolders: hideEmptyFolders)
    }

    /// Navigation may skip a folder listing only when its complete contents offer one book.
    /// Use the unfiltered presentation listing so wrapper chains collapse consistently and a
    /// search matching one issue never turns a multi-issue folder into a direct reader link.
    func soleComic(in folder: URL) -> Comic? {
        let contents = entries(at: folder)
        guard contents.groups.isEmpty, contents.comics.count == 1 else { return nil }
        return contents.comics.first
    }

    func prepareDirectoryIndex() async {
        let version = contentRevision
        let data = comics, roots = folders, children = directoryChildren
        let prepared = await Task.detached(priority: .userInitiated) { LibraryDirectoryIndex.build(comics: data, roots: roots, children: children) }.value
        guard version == contentRevision else { return }
        directoryIndex = prepared
        directoryIndexBuilds += 1
        directoryIndexMilliseconds = prepared.buildMilliseconds
    }

    /// Where a downloaded comic titled `title` is saved: the first library root, auto-filed into a
    /// series/character subfolder when the title maps to one (Batman/, X-Men/, Spawn/, …), else the
    /// root itself. With no library configured yet, a `Comics` root is created under Application
    /// Support and registered. Created on demand.
    func downloadFolder(forTitle title: String) -> URL {
        let fm = FileManager.default
        let root: URL
        if let first = folders.first {
            root = first
        } else {
            root = CentralStore.baseDir.appendingPathComponent("Comics", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            addFolder(root)   // register + scan so downloads become a browsable library
        }
        if let series = SeriesMapper.folder(for: title) {
            let folder = root.appendingPathComponent(series, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        return root
    }

    // MARK: Folder management

    func addFolder(_ url: URL) {
        let u = url.standardizedFileURL
        guard !folders.contains(u) else { return }
        folders.append(u)
        CentralStore.saveLibraryFolders(folders)
        updateRootWatchers()
        scan()
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0 == url.standardizedFileURL }
        CentralStore.saveLibraryFolders(folders)
        updateRootWatchers()
        scan()
    }

    func rescan() { scan() }

    /// Clear reading progress while keeping user chapter markers, unless explicitly requested.
    /// The comic file itself is never changed.
    func resetState(_ comic: Comic, removingChapters: Bool = false) {
        clearReadingState(comic, removingChapters: removingChapters)
        if comic.url.isFileURL {
            scan()
            refreshCovers([comic])
        }
    }

    /// Reset every issue under this folder, including nested series.
    func resetFolder(_ folder: URL, removingChapters: Bool = false) {
        let prefix = folder.standardizedFileURL.path + "/"
        let selected = comics.filter {
            $0.url.isFileURL && ($0.url.standardizedFileURL == folder.standardizedFileURL
                || $0.url.standardizedFileURL.path.hasPrefix(prefix))
        }
        for comic in selected { clearReadingState(comic, removingChapters: removingChapters) }
        scan()
        refreshCovers(selected)
    }

    private func refreshCovers(_ selected: [Comic]) {
        Task {
            // Bound archive extraction so resetting a large folder remains responsive.
            await withTaskGroup(of: Void.self) { group in
                var iterator = selected.makeIterator()
                func enqueue(_ comic: Comic) {
                    group.addTask {
                        var urls = comic.isArchive ? ArchiveCover.cachedURLs(for: comic.url) : []
                        if let cover = comic.coverURL { urls.append(cover) }
                        for url in urls { await ThumbnailCache.shared.invalidate(url) }
                        let fresh = comic.isArchive ? await ArchiveCover.refresh(for: comic.url) : comic.coverURL
                        if let fresh { urls.append(fresh) }
                        for url in Set(urls) { await ThumbnailCache.shared.invalidate(url) }
                    }
                }
                for _ in 0..<4 { if let comic = iterator.next() { enqueue(comic) } }
                while await group.next() != nil {
                    if let comic = iterator.next() { enqueue(comic) }
                }
            }
            coverRevision += 1
        }
    }

    private func clearReadingState(_ comic: Comic, removingChapters: Bool) {
        let key = comic.readingKey
        flushReader(key)
        try? readingState.reset(key, removingChapters: removingChapters)
        if comic.isRemote { remoteHistory.remove(comic) }
        ReadingStateRevision.shared.changed()
    }

    /// Remove a comic from the library. `fromDisk == false` hides it (kept on disk, filtered from
    /// future scans); `fromDisk == true` moves the file to the Trash. Either way its saved state is
    /// dropped. Returns false only if a requested Trash move failed (library left unchanged).
    @discardableResult
    func delete(_ comic: Comic, fromDisk: Bool) -> Bool {
        if fromDisk {
            do { try FileManager.default.trashItem(at: comic.url, resultingItemURL: nil) }
            catch { return false }
        } else {
            hidden.insert(comic.url.standardizedFileURL.path)
            CentralStore.saveHiddenPaths(hidden)
        }
        try? FileManager.default.removeItem(at: readingState.url(for: comic.readingKey))
        scan()
        return true
    }

    /// Move a selected series folder as one item, including unscanned files and subfolders.
    func deleteFolder(_ url: URL, moveToTrash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NSError(domain: "ComicViewer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The selected item is not a local folder."])
        }
        let removed = comics.filter { LibraryDirectoryBrowser.relativeComponents($0.url, under: url.standardizedFileURL) != nil }
        try moveToTrash(url)
        let removedIDs = Set(removed.map(\.id))
        comics.removeAll { removedIDs.contains($0.id) }
        for comic in removed {
            try? FileManager.default.removeItem(at: readingState.url(for: comic.readingKey))
        }
        if !removed.isEmpty { scan() }
    }

    private let conversion = LibraryArchiveConversion()
    var autoConvertToZip: Bool {
        get { conversion.autoConvertToZip }
        set { conversion.autoConvertToZip = newValue }
    }
    var normalizeProgress: (done: Int, total: Int, converted: Int)? { conversion.normalizeProgress }
    func normalizeLibraryToZip() { conversion.normalizeLibraryToZip(comics) }

    @ObservationIgnored private var rootWatchers: [DirectoryWatcher] = []
    @ObservationIgnored private var pendingRescan: Task<Void, Never>?

    private func updateRootWatchers() {
        rootWatchers.removeAll()
        rootWatchers = folders.map { folder in
            let watcher = DirectoryWatcher(path: folder.path, createIfMissing: false) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingRescan?.cancel()
                    self.pendingRescan = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        self?.rescan()
                    }
                }
            }
            watcher.start()
            return watcher
        }
    }

    private var shelves: LibraryReadingShelves {
        LibraryReadingShelves(comics: comics, remoteHistory: remoteHistory, offlineStore: offlineStore, readingState: readingState)
    }
    var continueReading: [Comic] { shelves.continueReading }
    var recentlyRead: [Comic] { shelves.recentlyRead }

    // MARK: Scanning

    func scan() {
        guard !isScanning else { scanAgain = true; return }
        isScanning = true
        if persistsConfiguration { flushReader(nil) }
        let roots = folders
        let indexURL = locationIndexURL
        let scanner = LibraryScanner(readingState: readingState)
        Task {
            let tracked = await Task.detached { scanner.scanTrackedLibrary(roots, indexURL: indexURL) }.value
            var snapshot = tracked.snapshot
            var relocationSucceeded = tracked.errors.isEmpty
            for move in tracked.moves {
                do {
                    try relocationCollections?.relocateReferences(from: move.source, to: move.destination)
                    finishRelocation(from: move.source, to: move.destination)
                } catch {
                    relocationSucceeded = false
                    AppNoticeCenter.shared.show("Library data was kept, but some moved references could not be updated: \(error.localizedDescription)")
                }
            }
            if relocationSucceeded {
                if let indexURL {
                    do { try tracked.index.save(indexURL); tracked.state.commit() }
                    catch { relocationSucceeded = false; AppNoticeCenter.shared.show("Could not save library locations: \(error.localizedDescription)") }
                }
            } else if let error = tracked.errors.first { AppNoticeCenter.shared.show("Library data was kept: \(error)") }
            if relocationSucceeded && !tracked.moves.isEmpty {
                // The old state backups are now removed. A new file occupying an old path must
                // not display the renamed original's progress while this scan is published.
                let currentRoots = self.folders
                snapshot = await Task.detached { scanner.scanLibrary(currentRoots) }.value
            }
            let all = snapshot.comics
            let found = self.hidden.isEmpty ? all
                : all.filter { !self.hidden.contains($0.url.standardizedFileURL.path) }
            if self.persistsConfiguration { self.conversion.normalizeNewArchives(found) }
            let currentRoots = self.folders
            let children = snapshot.children
            let preparedIndex = await Task.detached(priority: .userInitiated) {
                LibraryDirectoryIndex.build(comics: found, roots: currentRoots, children: children)
            }.value
            self.directoryChildren = children
            self.comics = found
            self.directoryIndex = preparedIndex
            self.directoryIndexBuilds += 1
            self.directoryIndexMilliseconds = preparedIndex.buildMilliseconds
            self.hasScanned = true
            self.isScanning = false
            if self.scanAgain {
                self.scanAgain = false
                self.scan()
            }
            if self.persistsConfiguration { self.relocationCollections?.reconcile(libraryComics: found) }   // replace downloaded online items
            // Visible cards request their own covers. A scan must not extract every archive.
        }
    }

    /// Walk each root, emitting a Comic for every folder that directly holds images and for
    /// every archive file. `nonisolated` so it can run off the main actor.
    nonisolated static func scanRoots(_ roots: [URL]) -> [Comic] {
        LibraryScanner(readingState: LibraryReadingState()).scanLibrary(roots).comics
    }

    nonisolated static func isWebComic(_ url: URL) -> Bool { LibraryScanner.isWebComic(url) }
    nonisolated static func isWebSeries(_ url: URL) -> Bool { LibraryScanner.isWebSeries(url) }
    nonisolated static func displayName(for url: URL) -> String { LibraryScanner.displayName(for: url) }
}
