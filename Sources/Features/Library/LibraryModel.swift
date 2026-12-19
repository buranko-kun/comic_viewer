import SwiftUI

/// The library: the configured root folders and the comics discovered inside them.
/// A **comic** is any folder that directly contains ≥1 image (its direct images are the
/// pages), or any archive file (.cbz/.cbr/…). Comics are grouped into **series** by the
/// first path component under their library root.
@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    private(set) var folders: [URL] = [] { didSet { contentRevision &+= 1; listingCache = [:]; directoryIndex = nil } }
    private(set) var contentRevision = 0
    private(set) var homeSnapshot: HomeLibrarySnapshot?
    private(set) var homeSnapshotBuildCount = 0
    private(set) var hasScanned = false
    @ObservationIgnored private var directoryIndex: LibraryDirectoryIndex?
    private(set) var directoryIndexBuilds = 0
    private(set) var directoryIndexMilliseconds: Double = 0
    @ObservationIgnored private var homeSnapshotVersion: HomeSnapshotVersion?
    @ObservationIgnored private var listingCache: [String: (groups: [LibraryGroup], comics: [Comic])] = [:]
    private(set) var comics: [Comic] = [] { didSet { contentRevision &+= 1; listingCache = [:]; directoryIndex = nil } }
    private var directoryChildren: [String: [URL]] = [:] { didSet { contentRevision &+= 1; listingCache = [:]; directoryIndex = nil } }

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
        if !isScanning && !folders.isEmpty && (!hasScanned || !conversionWatchers.allSatisfy { $0.isWatching || $0.isStarting }) { scan() }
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
    private let readingState: LibraryReadingState
    private let flushReader: @MainActor (String?) -> Void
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
        updateConversionWatchers()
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
        updateConversionWatchers()
    }

    /// What to show at a library location, mirroring the folder tree: `nil` is home (the
    /// configured roots' contents), otherwise the contents of `dir`. A comic sitting directly
    /// in the location is an issue card; a comic living deeper contributes to a sub-folder
    /// **group** card you drill into. This makes nesting (e.g. `Deadpool/<series>/<issues>`)
    /// navigate level-by-level instead of collapsing into one flat list.
    /// Skip a non-root container that has no books and only one populated child.
    /// Resolve against the complete library, so filtering never hides a meaningful branch.
    func entries(at dir: URL?, matching candidates: [Comic]? = nil, hideEmptyFolders: Bool = false) -> (groups: [LibraryGroup], comics: [Comic]) {
        var directory = dir?.standardizedFileURL
        var result = rawEntries(at: directory)
        var visited = Set<URL>()
        while result.comics.isEmpty, result.groups.count == 1,
              let current = directory, !folders.contains(where: { $0.standardizedFileURL == current }),
              visited.insert(current).inserted,
              let child = result.groups.first, child.count > 0, child.title == nil,
              child.url.standardizedFileURL.path.hasPrefix(current.path + "/"),
              !folders.contains(where: { $0.standardizedFileURL == child.url.standardizedFileURL }) {
            directory = child.url.standardizedFileURL
            result = rawEntries(at: directory)
        }
        if let candidates { result = rawEntries(at: directory, matching: candidates) }
        if hideEmptyFolders { result.groups.removeAll { $0.count == 0 } }
        return result
    }

    /// Navigation may skip a folder listing only when its complete contents offer one book.
    /// Use the unfiltered presentation listing so wrapper chains collapse consistently and a
    /// search matching one issue never turns a multi-issue folder into a direct reader link.
    func soleComic(in folder: URL) -> Comic? {
        let contents = entries(at: folder)
        guard contents.groups.isEmpty, contents.comics.count == 1 else { return nil }
        return contents.comics.first
    }

    /// Physical listings stay cached independently of presentation and search filters.
    private func rawEntries(at dir: URL?, matching candidates: [Comic]? = nil) -> (groups: [LibraryGroup], comics: [Comic]) {
        if candidates == nil, let directoryIndex {
            let listing = directoryIndex.entries(at: dir)
            return (listing.groups, listing.comics)
        }
        let bases = dir.map { [$0.standardizedFileURL] } ?? folders.map(\.standardizedFileURL)
        let key = dir?.standardizedFileURL.path ?? "__roots"
        if candidates == nil, let cached = listingCache[key] { return cached }
        let result = listing(bases: bases, comics: candidates ?? comics)
        if candidates == nil { listingCache[key] = result }
        return result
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

    /// List the immediate groups + comics directly under `bases` (no chain-skipping).
    private func listing(bases: [URL], comics: [Comic]) -> (groups: [LibraryGroup], comics: [Comic]) {
        var groupComics: [URL: [Comic]] = [:]
        var direct: [Comic] = []
        for c in comics {
            for base in bases {
                guard let rel = Self.relativeComponents(c.url, under: base) else { continue }
                if rel.count == 1 {
                    direct.append(c)
                } else {
                    groupComics[base.appendingPathComponent(rel[0]), default: []].append(c)
                }
                break
            }
        }
        var groups: [LibraryGroup] = []
        for (url, cs) in groupComics {
            let sorted = ComicTitleSort.ordered(cs)
            let folderCover = sorted.first { $0.coverURL != nil }?.coverURL
            let archiveCover = folderCover == nil ? sorted.first(where: \.isArchive)?.url : nil
            // A web series groups under its descriptor file; show its real title, not the filename.
            let title = cs.allSatisfy(\.isRemote) ? cs.first?.series : nil
            groups.append(LibraryGroup(url: url, coverURL: folderCover, coverArchive: archiveCover,
                                       count: cs.count, title: title))
        }
        let represented = Set(groups.map { $0.url.standardizedFileURL } + direct.map { $0.url.standardizedFileURL })
        var seen = represented
        for base in bases {
            let children = directoryChildren[base.standardizedFileURL.path] ?? []
            for child in children {
                guard seen.insert(child.standardizedFileURL).inserted else { continue }
                groups.append(LibraryGroup(url: child, coverURL: nil, coverArchive: nil, count: 0, title: nil))
            }
        }
        groups.sort {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.url.path < $1.url.path : comparison == .orderedAscending
        }
        return (groups, ComicTitleSort.ordered(direct))
    }

    /// `url`'s path components relative to `base`, or nil if it isn't under `base`.
    private static func relativeComponents(_ url: URL, under base: URL) -> [String]? {
        let u = url.standardizedFileURL.pathComponents
        let b = base.pathComponents
        guard u.count > b.count, Array(u.prefix(b.count)) == b else { return nil }
        return Array(u.dropFirst(b.count))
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
        updateConversionWatchers()
        scan()
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0 == url.standardizedFileURL }
        CentralStore.saveLibraryFolders(folders)
        updateConversionWatchers()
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
        let removed = comics.filter { Self.relativeComponents($0.url, under: url.standardizedFileURL) != nil }
        try moveToTrash(url)
        let removedIDs = Set(removed.map(\.id))
        comics.removeAll { removedIDs.contains($0.id) }
        for comic in removed {
            try? FileManager.default.removeItem(at: readingState.url(for: comic.readingKey))
        }
        if !removed.isEmpty { scan() }
    }

    // MARK: - Streamable-ZIP conversion

    var autoConvertToZip = UserDefaults.standard.bool(forKey: "library.autoConvertToZip") {
        didSet {
            UserDefaults.standard.set(autoConvertToZip, forKey: "library.autoConvertToZip")
            updateConversionWatchers()
            if !autoConvertToZip {
                for item in normalizationQueue where item.automatic {
                    normalizationPaths.remove(item.url.standardizedFileURL.path)
                }
                normalizationQueue.removeAll { $0.automatic }
                UserDefaults.standard.removeObject(forKey: "library.autoZipPendingPaths")
            }
        }
    }
    @ObservationIgnored private var conversionWatchers: [DirectoryWatcher] = []
    @ObservationIgnored private var conversionRescan: Task<Void, Never>?
    private var normalizationQueue: [(url: URL, automatic: Bool)] = []
    private var normalizationWorkerRunning = false
    private var normalizationPaths = Set<String>()

    private func updateConversionWatchers() {
        conversionWatchers.removeAll()
        conversionWatchers = folders.map { folder in
            let watcher = DirectoryWatcher(path: folder.path, createIfMissing: false) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.conversionRescan?.cancel()
                    self.conversionRescan = Task { [weak self] in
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

    private func normalizeNewArchives(_ found: [Comic]) {
        let archives = found.filter { $0.isArchive && $0.url.isFileURL }.map(\.url)
        let additions = AutoZipDiscovery.newArchives(archives, defaults: .standard)
        if autoConvertToZip {
            let pending = Set(UserDefaults.standard.stringArray(forKey: "library.autoZipPendingPaths") ?? [])
            let added = Set(additions.map { $0.standardizedFileURL.path })
            let requested = archives.filter { pending.contains($0.standardizedFileURL.path) || added.contains($0.standardizedFileURL.path) }
            UserDefaults.standard.set(requested.map { $0.standardizedFileURL.path }, forKey: "library.autoZipPendingPaths")
            enqueueNormalization(requested, automatic: true)
        }
    }

    private func enqueueNormalization(_ urls: [URL], automatic: Bool) {
        for url in urls where normalizationPaths.insert(url.standardizedFileURL.path).inserted {
            normalizationQueue.append((url, automatic))
        }
        guard !normalizationWorkerRunning, !normalizationQueue.isEmpty else { return }
        normalizationWorkerRunning = true
        normalizeProgress = (0, normalizationQueue.count, 0)
        Task {
            var done = 0, converted = 0
            while !normalizationQueue.isEmpty {
                let item = normalizationQueue.removeFirst()
                if !item.automatic || autoConvertToZip {
                    let changed = await Task.detached(priority: .utility) {
                        // Let newly copied files settle before inspecting or rewriting them.
                        if item.automatic {
                            var previous = ArchiveFingerprint(archive: item.url)
                            while true {
                                try? await Task.sleep(for: .seconds(2))
                                guard FileManager.default.fileExists(atPath: item.url.path) else { return false }
                                guard let current = ArchiveFingerprint(archive: item.url) else { return false }
                                if previous == current { break }
                                previous = current
                            }
                        }
                        let wasZip = ArchiveExtractor.list(item.url)?.type.caseInsensitiveCompare("zip") == .orderedSame
                        return ArchiveExtractor.normalizeToZip(item.url) && !wasZip
                    }.value
                    if changed { converted += 1 }
                }
                normalizationPaths.remove(item.url.standardizedFileURL.path)
                if item.automatic {
                    let remaining = (UserDefaults.standard.stringArray(forKey: "library.autoZipPendingPaths") ?? [])
                        .filter { $0 != item.url.standardizedFileURL.path }
                    UserDefaults.standard.set(remaining, forKey: "library.autoZipPendingPaths")
                }
                done += 1
                normalizeProgress = (done, done + normalizationQueue.count, converted)
            }
            normalizationWorkerRunning = false
            normalizeProgress = nil
            rescan()
        }
    }

    /// Progress of manual and automatic conversion: archives checked / total, plus how many were
    /// actually converted. `nil` when idle. Drives the Settings → Library progress UI.
    private(set) var normalizeProgress: (done: Int, total: Int, converted: Int)?

    /// Rewrite every RAR-backed comic in the library as a stored ZIP so it streams page-by-page.
    /// Lossless and in place (see `ArchiveExtractor.normalizeToZip`); already-ZIP comics are skipped
    /// cheaply. Runs sequentially off-main to avoid hammering the disk with parallel extractions.
    func normalizeLibraryToZip() {
        enqueueNormalization(comics.filter(\.isArchive).map(\.url), automatic: false)
    }

    /// Comics actually being read (past the first couple of pages, not finished), most-recently
    /// first — the home "Continue Reading" shelf. Just-opened comics (page 0/1) are excluded, as
    /// are archives with no saved position. Recency comes from the state file's modification time.
    var continueReading: [Comic] {
        let started = comics.filter { c in
            guard let p = c.progress, p.count > 0 else { return false }   // need a real position
            return p.page >= 3 && p.page < p.count                        // read some, not finished
        }
        // Streamed remote issues aren't scanned into `comics`; fold in the generic remote reading history.
        let remote = remoteHistory.continueComics(offlineStore: offlineStore)
        return uniqueComics(started + remote)
            .map { ($0, readingState.lastReadDate(forKey: $0.readingKey) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(15)
            .map(\.0)
    }

    /// Comics with saved reading activity, newest first. Unlike Continue Reading, finished
    /// comics remain here so the shelf acts as a lightweight reading history.
    var recentlyRead: [Comic] {
        uniqueComics(comics + remoteHistory.recentlyReadComics(offlineStore: offlineStore))
            .compactMap { comic -> (Comic, Date)? in
                guard comic.progress != nil,
                      let date = readingState.lastReadDate(forKey: comic.readingKey)
                else { return nil }
                return (comic, date)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(20)
            .map(\.0)
    }

    private func uniqueComics(_ items: [Comic]) -> [Comic] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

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
            if self.persistsConfiguration { self.normalizeNewArchives(found) }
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
    nonisolated static func chapterKey(_ url: URL, folder: URL) -> String {
        LibraryChapterKeys.chapterKey(url, folder: folder)
    }

    func readingListPages(of comic: Comic) async -> [URL] {
        let folder: URL
        if comic.isArchive {
            guard let dir = await extractedDir(for: comic.url) else { return [] }
            folder = dir
        } else { folder = comic.url }
        return await Task.detached(priority: .userInitiated) {
            comic.isArchive ? FileScanner.scanRecursive(folder) : FileScanner.scan(folder)
        }.value
    }

    /// Resolve a comic's chapters (manual saved + ComicInfo bookmarks) to page images, in order.
    /// Folders are read directly; archives are extracted once (off the main actor, cached), so the
    /// chapter thumbnail grid works for CBZ/CBR too.
    func resolveChapters(of comic: Comic) async -> [ChapterRef] {
        if !comic.isArchive {
            return buildChapters(images: FileScanner.scan(comic.url), folder: comic.url,
                                      comicKey: comic.readingKey)
        }
        guard let dir = await extractedDir(for: comic.url) else { return [] }
        return buildChapters(images: FileScanner.scanRecursive(dir), folder: dir,
                                  comicKey: comic.readingKey)
    }

    /// The chapter refs for a folder comic (synchronous; archives return [] — use `resolveChapters`).
    func chapters(of comic: Comic) -> [ChapterRef] {
        guard !comic.isArchive else { return [] }
        return buildChapters(images: FileScanner.scan(comic.url), folder: comic.url,
                                  comicKey: comic.readingKey)
    }

    /// Build ChapterRefs from a page list: pages that are manual chapters or ComicInfo bookmarks.
    /// Manual chapters carry their stored `key` (for rename/delete) and a user name (from
    /// `chapterNames`), falling back to the bookmark name / "Chapter N".
    private func buildChapters(images: [URL], folder: URL, comicKey: String) -> [ChapterRef] {
        guard !images.isEmpty else { return [] }
        let state = readingState.load(forKey: comicKey)
        let manual = Set(state?.chapters ?? [])
        let names = state?.chapterNames ?? [:]
        let bookmarks = LibraryChapterKeys.bookmarkFilenames(ComicInfo.load(fromFolder: folder), images: images)
        guard !manual.isEmpty || !bookmarks.isEmpty else { return [] }

        var ordinal = 0
        return images.enumerated().compactMap { idx, url in
            let file = url.lastPathComponent
            // Match manual chapters by the relative key (new scheme) or the bare filename (legacy
            // states) — pages nested in a subfolder key as `<sub>/<file>`, not `<file>`.
            let key = Self.chapterKey(url, folder: folder)
            let isManual = manual.contains(key) || manual.contains(file)
            guard isManual || bookmarks[file] != nil else { return nil }
            ordinal += 1
            // Prefer a user name (keyed by relative key or legacy filename), then the bookmark name.
            let name = names[key] ?? names[file] ?? bookmarks[file]
            // The key we persist under: the relative key if that's what's stored, else the filename.
            let storedKey = manual.contains(key) ? key : (manual.contains(file) ? file : key)
            return ChapterRef(ordinal: ordinal, page: idx + 1, index: idx, url: url,
                              name: name, key: storedKey, isManual: isManual)
        }
    }

    /// Rename a manual chapter in a comic's saved state (empty clears the custom name). No effect on
    /// ComicInfo bookmarks (they have no state entry). Returns true if the state changed.
    @discardableResult
    nonisolated static func renameChapter(comicKey: String, key: String, to name: String) -> Bool {
        ComicStateFiles.transaction(at: CentralStore.stateURL(for: comicKey)) {
            guard var st = CentralStore.loadState(forKey: comicKey), st.chapters.contains(key) else { return false }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { st.chapterNames[key] = nil } else { st.chapterNames[key] = trimmed }
            writeState(st, comicKey: comicKey)
            return true
        }
    }

    /// Remove a manual chapter marker (and its name) from a comic's saved state.
    @discardableResult
    nonisolated static func deleteChapter(comicKey: String, key: String) -> Bool {
        ComicStateFiles.transaction(at: CentralStore.stateURL(for: comicKey)) {
            guard var st = CentralStore.loadState(forKey: comicKey) else { return false }
            st.chapters.removeAll { $0 == key }
            st.chapterNames[key] = nil
            writeState(st, comicKey: comicKey)
            return true
        }
    }

    private nonisolated static func writeState(_ state: ComicState, comicKey: String) {
        try? LibraryReadingState().save(state, forKey: comicKey)
    }

    // MARK: - Archive sessions

    /// Resolve an archive through the shared session manager. If the reader already opened the
    /// archive in streamed mode, the manager waits for its background fill and reuses that directory
    /// instead of extracting a second copy.
    private func extractedDir(for archive: URL) async -> URL? {
        await ArchiveSessionManager.shared.extractFully(for: archive)?.dir
    }
}

/// Remember discoveries even while disabled, so enabling never rewrites an existing library.
/// The first scan establishes a baseline; subsequent launches still detect newly added files.
enum AutoZipDiscovery {
    static func newArchives(_ urls: [URL], defaults: UserDefaults) -> [URL] {
        let key = "library.autoZipKnownPaths"
        let previous = defaults.stringArray(forKey: key).map(Set.init)
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        defaults.set(Array(paths).sorted(), forKey: key)
        guard let previous else { return [] }
        return urls.filter { !previous.contains($0.standardizedFileURL.path) }
    }
}
