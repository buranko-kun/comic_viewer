import XCTest
@testable import ComicViewer

@MainActor
final class HomePerformanceTests: XCTestCase {
    func testChaptersAndCustomCoverRespectInjectedLibraryState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = root.appendingPathComponent("Book", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        let image = book.appendingPathComponent("01.jpg")
        try Data([1]).write(to: image)
        let state = LibraryReadingState(directory: root.appendingPathComponent("state"))
        let key = CentralStore.key(for: book)
        try state.save(ComicState(chapters: ["01.jpg"], chapterNames: ["01.jpg": "Opening"]), forKey: key)
        let library = LibraryModel(rootFolders: [], readingState: state)
        let comic = Comic(url: book, series: "Fixture", isArchive: false, coverURL: image,
                          pageCount: 1, progress: nil, chapterCount: 1, metaTitle: nil, tooltip: nil)
        try library.setCustomCover("01.jpg", for: book)
        XCTAssertEqual(library.coverRevision, 1)
        XCTAssertEqual(state.load(forKey: key)?.customCover, "01.jpg")
        let chapters = await library.resolveChapters(of: comic)
        XCTAssertEqual(chapters.first?.key, "01.jpg")
        XCTAssertEqual(chapters.first?.name, "Opening")
        XCTAssertEqual(chapters, library.chapters(of: comic))
    }

    func testDirectoryListingsAreIsolatedAndInvalidateAfterFolderCreation() async {
        let root = URL(fileURLWithPath: "/fixture/library", isDirectory: true)
        let folder = root.appendingPathComponent("New", isDirectory: true)
        let first = LibraryModel(rootFolders: [root])
        let second = LibraryModel(rootFolders: [root])
        await first.prepareDirectoryIndex()
        XCTAssertTrue(first.entries(at: root).groups.isEmpty)
        XCTAssertTrue(second.entries(at: root).groups.isEmpty)
        first.recordCreatedFolder(folder)
        XCTAssertEqual(first.entries(at: root).groups.map { $0.url.path }, [folder.path])
        XCTAssertTrue(first.entries(at: root, hideEmptyFolders: true).groups.isEmpty)
        XCTAssertTrue(second.entries(at: root).groups.isEmpty)
    }

    func testWarmHistoryReflectsNewProgressAndChangedPageResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let history = RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json"))
        let url = URL(string: "https://performance.fixture.invalid/\(root.lastPathComponent)")!
        let stateURL = CentralStore.stateURL(for: CentralStore.key(for: url))
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: stateURL)
        }
        let first = URL(string: "https://performance.fixture.invalid/first.jpg")!
        let second = URL(string: "https://performance.fixture.invalid/second.jpg")!
        var comic = Comic(url: url, series: "Fixture", isArchive: false, coverURL: first,
                          pageCount: 10, progress: nil, chapterCount: 0, metaTitle: "Issue",
                          tooltip: nil, remotePages: [first])
        history.record(comic)
        var state = ComicState(lastPage: "3.jpg", lastIndex: 2, pageCount: 10,
                               path: CentralStore.key(for: url), lastReadAt: Date(), readingQualified: true)
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        XCTAssertEqual(history.recentlyReadComics().first?.progress?.page, 3)
        let initialPages = try XCTUnwrap(history.recentlyReadComics().first?.remotePages)
        XCTAssertEqual(PluginResourceRegistry.shared.request(for: initialPages[0]).url, first)
        state.lastIndex = 5
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        XCTAssertEqual(history.recentlyReadComics().first?.progress?.page, 6)
        comic.remotePages = [second]
        history.record(comic)
        let changedPages = try XCTUnwrap(history.recentlyReadComics().first?.remotePages)
        XCTAssertEqual(PluginResourceRegistry.shared.request(for: changedPages[0]).url, second)
        history.load()
        XCTAssertEqual(history.recentlyReadComics().first?.progress?.page, 6)
        history.remove(url)
        XCTAssertTrue(history.recentlyReadComics().isEmpty)
    }

    func testRepeatedHomeDerivationWithLargeRemoteHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let history = RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json"))
        let offline = OfflineComicStore(directory: root.appendingPathComponent("offline"))
        let library = LibraryModel(remoteHistory: history, offlineStore: offline, rootFolders: [])
        var states: [URL] = []
        defer {
            try? FileManager.default.removeItem(at: root)
            for url in states { try? FileManager.default.removeItem(at: url) }
        }
        for issue in 0..<30 {
            let url = URL(string: "https://performance.fixture.invalid/\(root.lastPathComponent)/issue-\(issue)")!
            let pages = (0..<65).map { URL(string: "https://performance.fixture.invalid/issue-\(issue)/page-\($0).jpg")! }
            let comic = Comic(url: url, series: "Fixture", isArchive: false, coverURL: pages.first,
                              pageCount: pages.count, progress: nil, chapterCount: 0,
                              metaTitle: "Issue \(issue)", tooltip: nil, remotePages: pages)
            history.record(comic)
            let stateURL = CentralStore.stateURL(for: CentralStore.key(for: url))
            states.append(stateURL)
            try JSONEncoder().encode(ComicState(lastPage: pages[3].absoluteString, lastIndex: 3,
                pageCount: pages.count, path: CentralStore.key(for: url), lastReadAt: Date(), readingQualified: true))
                .write(to: stateURL, options: .atomic)
        }
        var times: [Double] = []
        for _ in 0..<10 {
            let start = ReaderPerformance.now()
            let shelves = SmartCollectionKind.homeShelves(in: library)
            times.append(ReaderPerformance.milliseconds(since: start))
            XCTAssertEqual(shelves.first(where: { $0.kind == .continueReading })?.comics.count, 15)
            XCTAssertEqual(shelves.first(where: { $0.kind == .recentlyRead })?.comics.count, 20)
        }
        print("HOME_DERIVATION_BENCHMARK issues=30 pages=1950 samples_ms=\(times.map { String(format: "%.2f", $0) }.joined(separator: ","))")
    }
}

@MainActor
final class PreparedHomeSnapshotTests: XCTestCase {
    func testRecommendationsRefreshAfterProgressChangesAndShuffle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let series = root.appendingPathComponent("Series")
        let first = series.appendingPathComponent("01.cbz")
        let stateURL = CentralStore.stateURL(for: first.path)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: stateURL) }
        let comics = (1...30).map { i in
            Comic(url: series.appendingPathComponent(String(format: "%02d.cbz", i)), series: "Series",
                  isArchive: true, coverURL: nil, pageCount: 10, progress: nil,
                  chapterCount: 0, metaTitle: nil, tooltip: nil)
        }
        let library = LibraryModel(remoteHistory: RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json")),
            offlineStore: OfflineComicStore(directory: root.appendingPathComponent("offline")),
            rootFolders: [root], initialComics: comics)
        await library.refreshHomeSnapshot()
        XCTAssertNil(library.homeSnapshot?.shelves.first { $0.kind == .upNext })
        let initial = library.homeSnapshot?.shelves.first { $0.kind == .rediscover }?.comics
        library.reshuffleDiscovery()
        await library.refreshHomeSnapshot()
        XCTAssertEqual(library.homeSnapshotBuildCount, 2)
        XCTAssertNotEqual(initial, library.homeSnapshot?.shelves.first { $0.kind == .rediscover }?.comics)
        let store = ReaderStateStore()
        store.configure(comicKey: first.path, legacyStateURLs: [])
        store.save(ComicState(lastPage: "9.jpg", lastIndex: 9, pageCount: 10, path: first.path))
        await library.refreshHomeSnapshot()
        XCTAssertEqual(library.homeSnapshot?.shelves.first { $0.kind == .upNext }?.comics.map(\.id), [comics[1].id])
        XCTAssertFalse(library.homeSnapshot?.shelves.first { $0.kind == .rediscover }?.comics.contains { $0.id == comics[0].id } ?? true)
    }


    func testWarmHomeReusesSnapshotAndReadingSavesInvalidateIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let url = root.appendingPathComponent("Issue.cbz")
        let stateURL = CentralStore.stateURL(for: url.path)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: stateURL) }
        let comic = Comic(url: url, series: "Series", isArchive: true, coverURL: nil, pageCount: 10,
                          progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        let library = LibraryModel(remoteHistory: RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json")),
            offlineStore: OfflineComicStore(directory: root.appendingPathComponent("offline")), rootFolders: [], initialComics: [comic])
        await library.refreshHomeSnapshot()
        XCTAssertEqual(library.homeSnapshotBuildCount, 1)
        XCTAssertEqual(library.homeSnapshot?.shelves.first(where: { $0.kind == .unread })?.comics.map(\.id), [comic.id])
        let started = ReaderPerformance.now()
        for _ in 0..<100 { await library.refreshHomeSnapshot() }
        print("HOME_WARM_CACHE_100_CALLS_MS=\(ReaderPerformance.milliseconds(since: started))")
        XCTAssertEqual(library.homeSnapshotBuildCount, 1)
        let store = ReaderStateStore()
        store.configure(comicKey: url.path, legacyStateURLs: [])
        for _ in 0..<30 { store.recordActivity(seconds: 1, page: 3) }
        store.save(ComicState(lastPage: "3.jpg", lastIndex: 3, pageCount: 10, path: url.path))
        await library.refreshHomeSnapshot()
        XCTAssertEqual(library.homeSnapshotBuildCount, 2)
        XCTAssertEqual(library.homeSnapshot?.shelves.first(where: { $0.kind == .continueReading })?.comics.first?.progress?.page, 4)
        store.save(ComicState(lastPage: "9.jpg", lastIndex: 9, pageCount: 10, path: url.path))
        library.refreshForNavigation(comicKey: url.path, chapterCount: 0)
        XCTAssertFalse(library.isScanning)
        XCTAssertEqual(library.comics.first?.progress?.page, 10)
        await library.refreshHomeSnapshot()
        XCTAssertNotNil(library.homeSnapshot?.shelves.first(where: { $0.kind == .completed }))
    }

    func testStateFilenameCompatibility() {
        XCTAssertEqual(CentralStore.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testSnapshotKeepsLegacyProgressAndExcludesPreviewFromRecentlyRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let old = root.appendingPathComponent("Old.cbz")
        let preview = root.appendingPathComponent("Preview.cbz")
        let stateURLs = [old, preview].map { CentralStore.stateURL(for: $0.path) }
        defer { for url in stateURLs { try? FileManager.default.removeItem(at: url) } }
        try JSONEncoder().encode(ComicState(lastPage: "3.jpg", path: old.path)).write(to: stateURLs[0])
        try JSONEncoder().encode(ComicState(lastPage: "3.jpg", lastIndex: 3, pageCount: 10, path: preview.path, readingQualified: false)).write(to: stateURLs[1])
        let comics = [old, preview].map { Comic(url: $0, series: "Series", isArchive: true, coverURL: nil,
            pageCount: 10, progress: ComicProgress(page: 4, count: 10), chapterCount: 0, metaTitle: nil, tooltip: nil) }
        let input = HomeSnapshotInput(comics: comics, history: [], offline: [], offlineDirectory: root, dismissals: [:])
        let result = try HomeSnapshotBuilder.build(input)
        XCTAssertEqual(result.shelves.first(where: { $0.kind == .recentlyRead })?.comics.map(\.id), [old.path])
        XCTAssertEqual(result.shelves.first(where: { $0.kind == .continueReading })?.comics.count, 2)

        let unread = (0..<150).map { i in
            Comic(url: root.appendingPathComponent("Unread \(i).cbz"), series: "Series", isArchive: true,
                  coverURL: nil, pageCount: 10, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        }
        let large = HomeSnapshotInput(comics: comics + unread, history: [], offline: [], offlineDirectory: root, dismissals: [:])
        let indexed = try HomeSnapshotBuilder.build(large)
        for kind in [SmartCollectionKind.recentlyRead, .continueReading] {
            XCTAssertEqual(indexed.shelves.first { $0.kind == kind }?.comics.map(\.id),
                           result.shelves.first { $0.kind == kind }?.comics.map(\.id))
        }
        try FileManager.default.removeItem(at: stateURLs[0])
        let refreshed = try HomeSnapshotBuilder.build(large)
        XCTAssertTrue(refreshed.shelves.first { $0.kind == .recentlyRead }?.comics.isEmpty ?? true)
    }

    func testBackgroundSnapshotScalesToLargeLibraryAndCancelsStaleWork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let comics = (0..<3000).map { i in Comic(url: root.appendingPathComponent("Issue \(i) (2020) [Digital].cbz"),
            series: "Series", isArchive: true, coverURL: nil, pageCount: 0, progress: nil,
            chapterCount: 0, metaTitle: nil, tooltip: nil) }
        let library = LibraryModel(remoteHistory: RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json")),
            offlineStore: OfflineComicStore(directory: root.appendingPathComponent("offline")), rootFolders: [], initialComics: comics)
        await library.refreshHomeSnapshot()
        let result = try XCTUnwrap(library.homeSnapshot)
        XCTAssertEqual(result.shelves.first(where: { $0.kind == .unread })?.comics.count, 3000)
        let started = ReaderPerformance.now()
        for _ in 0..<100 { await library.refreshHomeSnapshot() }
        print("HOME_3000_BUILD_MS=\(result.buildMilliseconds) WARM_100_CALLS_MS=\(ReaderPerformance.milliseconds(since: started))")
        XCTAssertEqual(library.homeSnapshotBuildCount, 1)
        let other = LibraryModel(remoteHistory: RemoteReadingHistory(fileURL: root.appendingPathComponent("other-history.json")),
            offlineStore: OfflineComicStore(directory: root.appendingPathComponent("other-offline")), rootFolders: [], initialComics: comics)
        let cancelled = Task { await other.refreshHomeSnapshot() }
        cancelled.cancel()
        await cancelled.value
        XCTAssertNil(other.homeSnapshot)
    }

    func testWatchersDiscoverExternalFilesWithoutAutoConversionOrNavigationScans() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(rootFolders: [root])
        library.scan()
        for _ in 0..<100 { if library.hasScanned { break }; try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(library.hasScanned)
        let version = library.contentRevision
        library.refreshForNavigation()
        XCTAssertFalse(library.isScanning)
        XCTAssertEqual(library.contentRevision, version)
        let issue = root.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: issue, withIntermediateDirectories: true)
        try Data([0]).write(to: issue.appendingPathComponent("page.png"))
        for _ in 0..<240 {
            if library.comics.contains(where: { $0.url.standardizedFileURL == issue.standardizedFileURL }) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("External files were not discovered by the library watcher")
    }
}

@MainActor
final class PreparedDirectoryIndexTests: XCTestCase {
    private func comic(_ path: String, cover: Bool = false, remote: Bool = false) -> Comic {
        Comic(url: URL(fileURLWithPath: path), series: "Series", isArchive: !cover && !remote,
              coverURL: cover ? URL(fileURLWithPath: path + "/page.jpg") : nil, pageCount: 10,
              progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil,
              remotePages: remote ? [URL(string: "https://fixture.invalid/page.jpg")!] : nil)
    }
    func testPreparedDirectoryListingsMatchExistingHierarchyAndCoverPreference() async {
        let roots = [URL(fileURLWithPath: "/index-fixture"), URL(fileURLWithPath: "/index-fixture/Series")]
        let comics = [comic("/index-fixture/Standalone.cbz"), comic("/index-fixture/Series/Issue 10.cbz"),
                      comic("/index-fixture/Series/Issue 2", cover: true), comic("/index-fixture/Series/Volume/Issue 1.cbz"),
                      comic("/index-fixture/descriptor.webseries.json/1", remote: true)]
        let model = LibraryModel(rootFolders: roots, initialComics: comics)
        let directories: [URL?] = [nil, roots[0], roots[1], URL(fileURLWithPath: "/index-fixture/Series/Volume"), URL(fileURLWithPath: "/index-fixture/descriptor.webseries.json")]
        let expected = directories.map { model.entries(at: $0) }
        await model.prepareDirectoryIndex()
        for (directory, old) in zip(directories, expected) {
            let actual = model.entries(at: directory)
            XCTAssertEqual(actual.groups, old.groups)
            XCTAssertEqual(actual.comics, old.comics)
        }
        let group = model.entries(at: nil).groups.first { $0.url.path == "/index-fixture/Series" }
        XCTAssertEqual(group?.coverURL, URL(fileURLWithPath: "/index-fixture/Series/Issue 2/page.jpg"))
    }
    func testEmptyDirectoriesAndProgressUpdatesPreserveThePreparedIndex() {
        let root = URL(fileURLWithPath: "/index-fixture")
        let issue = comic("/index-fixture/Series/Issue.cbz")
        let index = LibraryDirectoryIndex.build(comics: [issue], roots: [root], children: [root.path: [root.appendingPathComponent("Empty")]])
        XCTAssertEqual(index.root.groups.map(\.name), ["Empty", "Series"])
        let updated = issue.withReadingState(ComicState(lastPage: "4.jpg", lastIndex: 3, pageCount: 10))
        XCTAssertEqual(index.updating(updated).entries(at: root.appendingPathComponent("Series")).comics.first?.progress?.page, 4)
        XCTAssertNil(index.entries(at: root.appendingPathComponent("Series")).comics.first?.progress)
    }
    func testReaderNavigationPreservesOrderAndProgressAcrossIndexing() async {
        let root = URL(fileURLWithPath: "/reader-fixture")
        let first = comic("/reader-fixture/Series/Issue 2.cbz")
        let last = comic("/reader-fixture/Series/Issue 10.cbz")
        let single = comic("/reader-fixture/Standalone.cbz")
        let model = LibraryModel(rootFolders: [root], initialComics: [last, single, first])
        for prepared in [false, true] {
            if prepared { await model.prepareDirectoryIndex() }
            XCTAssertEqual(model.adjacentIssue(to: first, offset: 1), last)
            XCTAssertEqual(model.adjacentIssue(to: last, offset: -1), first)
            XCTAssertNil(model.adjacentIssue(to: first, offset: -1))
            XCTAssertNil(model.adjacentIssue(to: last, offset: 1))
            XCTAssertNil(model.adjacentIssue(to: single, offset: 1))
            XCTAssertNil(model.comic(forReadingKey: "missing"))
        }
        model.applyReadingState(comicKey: last.readingKey, chapterCount: 7)
        XCTAssertEqual(model.comic(forReadingKey: last.readingKey)?.chapterCount, 7)
        XCTAssertEqual(model.adjacentIssue(to: first, offset: 1)?.chapterCount, 7)
        XCTAssertEqual(model.directoryIndexBuilds, 1)
    }

    func testLargeLibraryDirectoryQueriesUsePreparedData() async {
        let root = URL(fileURLWithPath: "/index-benchmark")
        let comics = (0..<120).flatMap { series in (0..<80).map { comic("/index-benchmark/Series \(series)/Issue \($0).cbz") } }
        let model = LibraryModel(rootFolders: [root], initialComics: comics)
        let paths = (0..<120).map { root.appendingPathComponent("Series \($0)") }
        // Sample across the whole library. Include current-issue resolution in both paths.
        let keys = stride(from: 0, to: 120, by: 5).map { comics[$0 * 80 + 39].readingKey }
        let navigationStart = ReaderPerformance.now()
        let expected = keys.map { key -> String? in
            guard let current = comics.first(where: { $0.readingKey == key }) else { return nil }
            let parent = current.url.deletingLastPathComponent().standardizedFileURL
            guard LibraryIssueNavigation.isSeriesFolder(parent, roots: [root]) else { return nil }
            let issues = comics.filter { $0.url.deletingLastPathComponent().standardizedFileURL == parent }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            guard let i = issues.firstIndex(where: { $0.readingKey == key }),
                  issues.indices.contains(i + 1) else { return nil }
            return issues[i + 1].readingKey
        }
        let legacyNavigation = ReaderPerformance.milliseconds(since: navigationStart)
        let baselineStart = ReaderPerformance.now()
        for path in paths { XCTAssertEqual(model.entries(at: path).comics.count, 80) }
        let baseline = ReaderPerformance.milliseconds(since: baselineStart)
        let buildStart = ReaderPerformance.now()
        await model.prepareDirectoryIndex()
        let build = ReaderPerformance.milliseconds(since: buildStart)
        let nextStart = ReaderPerformance.now()
        let actual = keys.map { key in
            model.comic(forReadingKey: key).flatMap { model.adjacentIssue(to: $0, offset: 1)?.readingKey }
        }
        let navigation = ReaderPerformance.milliseconds(since: nextStart)
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual.compactMap { $0 }.count, keys.count)
        print("READER_NEXT comics=9600 requests=\(keys.count) legacy_ms=\(legacyNavigation) indexed_ms=\(navigation)")
        let indexedStart = ReaderPerformance.now()
        for _ in 0..<10 { for path in paths { XCTAssertEqual(model.entries(at: path).comics.count, 80) } }
        let indexed = ReaderPerformance.milliseconds(since: indexedStart)
        XCTAssertEqual(model.directoryIndexBuilds, 1)
        print("DIRECTORY_INDEX_BENCHMARK comics=9600 legacy_120_ms=\(baseline) build_ms=\(build) indexed_1200_ms=\(indexed)")
    }
}

@MainActor
final class UIHotPathPerformanceTests: XCTestCase {
    func testCachedCoverLookupInLargeCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<3000 { try Data([1]).write(to: root.appendingPathComponent("unrelated-\(index).jpg")) }
        let archive = root.appendingPathComponent("fixture.cbz")
        let cover = root.appendingPathComponent(CentralStore.sha256(CentralStore.key(for: archive)) + ".jpg")
        try Data([1]).write(to: cover)
        let began = ReaderPerformance.now()
        for _ in 0..<100 { XCTAssertEqual(ArchiveCover.makeSync(for: archive, cacheDirectory: root), cover) }
        print("UI_COVER_CACHE_3000_FILES_100_LOOKUPS_MS=\(ReaderPerformance.milliseconds(since: began))")
        let alternate = cover.deletingPathExtension().appendingPathExtension("png")
        try Data([1]).write(to: alternate)
        try Data().write(to: cover)
        XCTAssertEqual(ArchiveCover.makeSync(for: archive, cacheDirectory: root), alternate)
        let preserved = root.appendingPathComponent(CentralStore.sha256(CentralStore.key(for: archive)) + "-preserved.jpg")
        try Data([1]).write(to: preserved)
        XCTAssertEqual(ArchiveCover.makeSync(for: archive, cacheDirectory: root), preserved)
        XCTAssertEqual(Set(ArchiveCover.cachedURLs(for: archive, cacheDirectory: root)), Set([cover, alternate, preserved]))
    }

    func testOfflineAvailabilityLookupBenchmark() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var comics: [RemoteComic] = []
        for issue in 0..<10 {
            let comic = RemoteComic(id: "issue-\(issue)", title: "Issue \(issue)", description: nil, coverString: nil,
                series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture", sourceID: "fixture",
                pageString: "https://fixture.invalid/issue/\(issue)", canRead: true)
            comics.append(comic)
            let resources = (0..<65).map { PluginResourceRequest(url: URL(string: "https://fixture.invalid/\(issue)/\($0).png")!) }
            let names = (1...65).map { String(format: "%06d.png", $0) }
            let entry = OfflineComicStore.Entry(comic: comic, resources: resources, filenames: names, savedAt: Date())
            let folder = root.appendingPathComponent(entry.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names { try Data([1]).write(to: folder.appendingPathComponent(name)) }
            try JSONEncoder().encode(entry).write(to: folder.appendingPathComponent("manifest.json"))
        }
        let store = OfflineComicStore(directory: root)
        let began = ReaderPerformance.now()
        for index in 0..<200 { XCTAssertNotNil(store.entry(for: comics[index % comics.count])) }
        print("UI_OFFLINE_VALIDATED_200_LOOKUPS_65_PAGES_MS=\(ReaderPerformance.milliseconds(since: began))")
        let displayStart = ReaderPerformance.now()
        for index in 0..<200 { XCTAssertNotNil(store.displayEntry(for: comics[index % comics.count])) }
        print("UI_OFFLINE_DISPLAY_200_LOOKUPS_65_PAGES_MS=\(ReaderPerformance.milliseconds(since: displayStart))")
        let legacyStart = ReaderPerformance.now()
        var legacyHits = 0
        for index in 0..<200 {
            let comic = comics[index % comics.count]
            if store.entries.first(where: {
                $0.id == OfflineComicStore.Entry.identity(comic)
                    && OfflineComicStore.valid($0, in: root.appendingPathComponent($0.id))
            }) != nil { legacyHits += 1 }
        }
        let legacyMS = ReaderPerformance.milliseconds(since: legacyStart)
        let lookupStart = ReaderPerformance.now()
        var hits = 0
        for index in 0..<200 { if store.displayEntry(for: comics[index % comics.count]) != nil { hits += 1 } }
        let lookupMS = ReaderPerformance.milliseconds(since: lookupStart)
        XCTAssertEqual(hits, 200); XCTAssertEqual(hits, legacyHits)
        print("UI_OFFLINE_200_RAW_LOOKUPS legacy_ms=\(legacyMS) prepared_ms=\(lookupMS)")
        let entry = try XCTUnwrap(store.displayEntry(for: comics[0]))
        let legacyCoverStart = ReaderPerformance.now()
        var legacyCover: URL?
        for _ in 0..<20 {
            legacyCover = entry.filenames.map {
                root.appendingPathComponent(entry.id, isDirectory: true).appendingPathComponent($0)
            }.first
        }
        let legacyCoverMS = ReaderPerformance.milliseconds(since: legacyCoverStart)
        let coverStart = ReaderPerformance.now()
        var cover: URL?
        for _ in 0..<20 { cover = store.coverURL(for: entry) }
        let coverMS = ReaderPerformance.milliseconds(since: coverStart)
        XCTAssertEqual(cover, legacyCover)
        print("UI_OFFLINE_20_COVER_URLS legacy_ms=\(legacyCoverMS) prepared_ms=\(coverMS)")
    }

    func testRepeatedCatalogNormalizationBenchmark() {
        let titles = (0..<20_000).map { "The Amazing Avengers: Armageddon — Issue \($0) (2026)" }
        let queries = ["avengers armageddon", "issue 171", "amazing", "2026", "absent"]
        let began = ReaderPerformance.now()
        var matches = 0
        for query in queries {
            let normalized = SearchRank.normalize(query)
            matches += titles.filter { SearchRank.matches($0, normalizedQuery: normalized) }.count
        }
        XCTAssertGreaterThan(matches, 0)
        print("UI_SEARCH_LEGACY_20000_TITLES_5_QUERIES_MS=\(ReaderPerformance.milliseconds(since: began))")
    }
}
