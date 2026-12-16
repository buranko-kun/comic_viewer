import XCTest
import Observation

@testable import ComicViewer

final class SmartCollectionsTests: XCTestCase {
    @MainActor
    func testResetStreamedReadingUpdatesHomeAndKeepsChapters() async throws {
        try await checkStreamedReset(removingChapters: false)
    }

    @MainActor
    func testResetStreamedReadingUpdatesHomeAndRemovesChapters() async throws {
        try await checkStreamedReset(removingChapters: true)
    }

    @MainActor
    private func checkStreamedReset(removingChapters: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let historyURL = directory.appendingPathComponent("history.json")
        let history = RemoteReadingHistory(fileURL: historyURL)
        let pages = (1...10).map { URL(string: "https://fixture.invalid/pages/\($0).jpg")! }
        let comic = Comic(url: URL(string: "https://fixture.invalid/\(UUID().uuidString)")!,
                          series: "Streamed fixture", isArchive: false, coverURL: pages.first,
                          pageCount: 10, progress: ComicProgress(page: 4, count: 10),
                          chapterCount: 1, metaTitle: "Streamed issue", tooltip: nil, remotePages: pages)
        let key = CentralStore.key(for: comic.url)
        let stateURL = CentralStore.stateURL(for: key)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: stateURL)
        }
        history.record(comic)
        var state = ComicState()
        state.chapters = [pages[0].absoluteString]
        state.chapterNames = [pages[0].absoluteString: "First chapter"]
        state.lastPage = pages[3].absoluteString
        state.lastIndex = 3; state.pageCount = 10; state.lastReadAt = Date()
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        let library = LibraryModel(remoteHistory: history, offlineStore: OfflineComicStore(directory: directory.appendingPathComponent("offline")))
        let refreshed = expectation(description: "Home observes reset streamed history")
        withObservationTracking {
            XCTAssertEqual(SmartCollectionKind.homeShelves(in: library).count, 2)
        } onChange: {
            refreshed.fulfill()
        }
        library.resetState(comic, removingChapters: removingChapters)
        await fulfillment(of: [refreshed], timeout: 1)
        XCTAssertTrue(SmartCollectionKind.homeShelves(in: library).isEmpty)
        XCTAssertTrue(RemoteReadingHistory(fileURL: historyURL).issues.isEmpty)
        let saved = CentralStore.loadState(forKey: key)
        XCTAssertNil(saved?.lastIndex)
        XCTAssertNil(saved?.lastReadAt)
        if removingChapters {
            XCTAssertNil(saved)
        } else {
            XCTAssertEqual(saved?.chapters, state.chapters)
            XCTAssertEqual(saved?.chapterNames, state.chapterNames)
        }
        // Reading again creates a fresh entry, rather than permanently hiding the issue.
        history.record(comic)
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        XCTAssertEqual(library.continueReading.map(\.id), [comic.id])
    }

    @MainActor
    func testStreamedReadingHistoryAppearsInSmartCollectionsAndSurvivesReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let historyURL = directory.appendingPathComponent("history.json")
        let history = RemoteReadingHistory(fileURL: historyURL)
        var stateURLs: [URL] = []
        defer {
            try? FileManager.default.removeItem(at: directory)
            for url in stateURLs { try? FileManager.default.removeItem(at: url) }
        }
        func record(title: String, index: Int?, readAt: Date) throws -> Comic {
            let url = URL(string: "https://fixture.invalid/comic/\(UUID().uuidString)")!
            let pages = (1...10).map { URL(string: "https://fixture.invalid/pages/\($0).jpg")! }
            let comic = Comic(url: url, series: "Series", isArchive: false, coverURL: pages.first,
                              pageCount: pages.count, progress: nil, chapterCount: 0,
                              metaTitle: title, tooltip: nil, remotePages: pages)
            history.record(comic)
            var state = ComicState()
            state.lastIndex = index; state.pageCount = pages.count; state.lastReadAt = readAt
            state.lastPage = index.map { pages[$0].absoluteString }
            state.chapters = index == nil ? [pages[0].absoluteString] : []
            let destination = CentralStore.stateURL(for: CentralStore.key(for: url))
            stateURLs.append(destination)
            try JSONEncoder().encode(state).write(to: destination, options: .atomic)
            return comic
        }
        let started = try record(title: "In progress", index: 3, readAt: Date(timeIntervalSince1970: 100))
        let finished = try record(title: "Finished", index: 9, readAt: Date(timeIntervalSince1970: 200))
        let opened = try record(title: "Just opened", index: 0, readAt: Date(timeIntervalSince1970: 50))
        _ = try record(title: "Reset, chapters kept", index: nil, readAt: Date())

        let reloaded = RemoteReadingHistory(fileURL: historyURL)
        let library = LibraryModel(remoteHistory: reloaded, offlineStore: OfflineComicStore(directory: directory.appendingPathComponent("offline")))
        let continuing = SmartCollectionKind.continueReading.comics(in: library)
        XCTAssertEqual(continuing.map(\.id), [started.id])
        XCTAssertEqual(continuing.first?.progress?.page, 4)
        XCTAssertEqual(continuing.first?.remotePages?.map { PluginResourceRegistry.shared.request(for: $0).url }, started.remotePages)
        XCTAssertEqual(continuing.first?.coverURL.map { PluginResourceRegistry.shared.request(for: $0).url }, started.coverURL)
        XCTAssertEqual(SmartCollectionKind.recentlyRead.comics(in: library).map(\.id),
                       [finished.id, started.id, opened.id])
        XCTAssertTrue(SmartCollectionKind.unread.comics(in: library).isEmpty)
        let shelves = SmartCollectionKind.homeShelves(in: library)
        XCTAssertEqual(shelves.first { $0.kind == .continueReading }?.comics.map(\.id), [started.id])
        XCTAssertEqual(shelves.first { $0.kind == .recentlyRead }?.comics.map(\.id),
                       [finished.id, started.id, opened.id])
    }

    func testSmartCollectionKindsExposeStablePresentation() {
        XCTAssertEqual(
            SmartCollectionKind.allCases.map(\.rawValue),
            [
                "continueReading",
                "recentlyRead",
                "unread",
                "completed",
                "withChapters",
                "recentlyAdded",
                "offline",
                "upNext",
                "rediscover"
            ]
        )

        XCTAssertEqual(SmartCollectionKind.continueReading.title, "Continue Reading")
        XCTAssertEqual(SmartCollectionKind.recentlyRead.title, "Recently Read")
        XCTAssertEqual(SmartCollectionKind.unread.title, "Unread")
        XCTAssertEqual(SmartCollectionKind.completed.title, "Completed")
        XCTAssertEqual(SmartCollectionKind.withChapters.title, "With Chapters")
        XCTAssertEqual(SmartCollectionKind.recentlyAdded.title, "Recently Added")
    }

    func testSmartCollectionPresentationHasIconsAndDescriptions() {
        for kind in SmartCollectionKind.allCases {
            XCTAssertFalse(kind.icon.isEmpty)
            XCTAssertFalse(kind.subtitle.isEmpty)
        }
    }
}

@MainActor
final class RecentlyAddedGroupingTests: XCTestCase {
    private func comic(_ path: String) -> Comic {
        Comic(url: URL(fileURLWithPath: path), series: "Series", isArchive: true, coverURL: nil,
              pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
    }
    func testSixtyChaptersOccupyOneSlotAndOpenTheirFolder() throws {
        let chapters = (1...60).map { comic("/library/Series/Chapter \($0).cbz") }
        let single = comic("/library/Single.cbz")
        let entries = RecentlyAddedEntry.grouped(chapters + [single], roots: [URL(fileURLWithPath: "/library")]) {
            Date(timeIntervalSince1970: $0.url.lastPathComponent == "Chapter 60.cbz" ? 200 : 100)
        }
        XCTAssertEqual(entries.count, 2)
        let group = try XCTUnwrap(entries.first)
        XCTAssertEqual(group.title, "Series")
        XCTAssertEqual(group.count, 60)
        XCTAssertEqual(group.comic.url.lastPathComponent, "Chapter 1.cbz")
        XCTAssertEqual(group.addedAt, Date(timeIntervalSince1970: 200))
        let router = AppRouter()
        router.route = .collections
        router.openRecentlyAdded(group)
        XCTAssertEqual(router.route, .library)
        XCTAssertEqual(router.path.map(\.path), ["/library/Series"])
        XCTAssertNil(router.selectedComic)
    }
    func testRootFolderGroupsAndEqualNamedFoldersStaySeparate() {
        let input = [comic("/library/A.cbz"), comic("/library/B.cbz"),
                     comic("/library/One/Series/1.cbz"), comic("/library/One/Series/2.cbz"),
                     comic("/library/Two/Series/1.cbz"), comic("/library/Two/Series/2.cbz")]
        let entries = RecentlyAddedEntry.grouped(input, roots: [URL(fileURLWithPath: "/library")])
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.first(where: { $0.folder?.path == "/library" })?.count, 2)
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
    }
    func testBackgroundSnapshotAndCollectionAgreeOnGrouping() async throws {
        let root = URL(fileURLWithPath: "/grouping-fixture-\(UUID().uuidString)")
        let comics = (1...60).map { comic(root.appendingPathComponent("Series/Chapter \($0).cbz").path) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LibraryModel(remoteHistory: RemoteReadingHistory(fileURL: directory.appendingPathComponent("history.json")),
            offlineStore: OfflineComicStore(directory: directory.appendingPathComponent("offline")), rootFolders: [root], initialComics: comics)
        await model.refreshHomeSnapshot()
        XCTAssertEqual(model.homeSnapshot?.recentlyAddedEntries.count, 1)
        XCTAssertEqual(model.homeSnapshot?.recentlyAddedEntries.first?.count, 60)
        XCTAssertEqual(model.homeSnapshot?.shelves.first(where: { $0.kind == .recentlyAdded })?.comics.count, 1)
        XCTAssertEqual(SmartCollectionKind.recentlyAdded.comics(in: model).count, 1)
    }
    func testSeriesConfiguredAsTheLibraryRootStillGroupsAllChapters() {
        let entries = RecentlyAddedEntry.grouped((1...60).map { comic("/series/Chapter \($0).cbz") }, roots: [URL(fileURLWithPath: "/series")])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.folder?.path, "/series")
        XCTAssertEqual(entries.first?.count, 60)
    }

}

final class HomeRecommendationTests: XCTestCase {
    private func comic(_ path: String, page: Int? = nil, count: Int = 20) -> Comic {
        Comic(url: URL(fileURLWithPath: "/fixture/Library/" + path), series: "Fixture",
              isArchive: true, coverURL: nil, pageCount: count,
              progress: page.map { ComicProgress(page: $0, count: count) },
              chapterCount: 0, metaTitle: nil, tooltip: nil)
    }

    @MainActor
    func testCorruptCollectionFileDoesNotHideLastKnownGoodCollections() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Favorites")
        let damagedFile = root.appendingPathComponent("damaged.json")
        try Data("not valid JSON".utf8).write(to: damagedFile)

        store.reloadFromDisk()

        XCTAssertEqual(store.collections.map(\.id), [id])
        XCTAssertTrue(store.persistenceError?.contains("damaged.json") == true)

        try FileManager.default.removeItem(at: damagedFile)
        store.reloadFromDisk()
        XCTAssertEqual(store.collections.map(\.id), [id])
        XCTAssertNil(store.persistenceError)
    }

    @MainActor
    func testOneReadingStatusDrivesSmartFiltersAndHomeRules() async throws {
        let examples: [(String, Int?, Int, ReadingStatus)] = [
            ("No progress", nil, 0, .unread),
            ("Unknown first page", 1, 0, .unread),
            ("Known first page", 1, 10, .unread),
            ("Unknown started", 2, 0, .inProgress),
            ("Known started", 2, 10, .inProgress),
            ("One page", 1, 1, .completed),
            ("Finished", 10, 10, .completed),
            ("Past end", 11, 10, .completed)
        ]
        let fixtureID = UUID().uuidString
        let comics = examples.map { title, page, count, _ in
            comic("\(fixtureID)/\(title)/Issue.cbz", page: page, count: count)
        }
        let stateFiles = comics.map { CentralStore.stateURL(for: $0.readingKey) }
        defer { for file in stateFiles { try? FileManager.default.removeItem(at: file) } }
        try FileManager.default.createDirectory(at: CentralStore.stateDir, withIntermediateDirectories: true)
        for (example, comic) in zip(examples, comics) {
            guard let page = example.1 else { continue }
            var state = ComicState()
            state.lastIndex = page - 1
            state.pageCount = example.2
            state.path = comic.readingKey
            try JSONEncoder().encode(state).write(to: CentralStore.stateURL(for: comic.readingKey), options: .atomic)
        }
        let library = LibraryModel(rootFolders: [], initialComics: comics)
        await library.refreshHomeSnapshot()

        for (example, comic) in zip(examples, comics) {
            let expected = example.3
            XCTAssertEqual(ReadingStatus.of(comic.progress), expected, example.0)
            XCTAssertEqual(HomeRecommendations.unread(comic), expected == .unread, example.0)
            XCTAssertEqual(HomeRecommendations.completed(comic), expected == .completed, example.0)
        }
        let unread = SavedSmartCollection(name: "Unread", readState: .unread).comics(in: library)
        let inProgress = SavedSmartCollection(name: "In Progress", readState: .inProgress).comics(in: library)
        let completed = SavedSmartCollection(name: "Completed", readState: .completed).comics(in: library)
        XCTAssertEqual(Set(unread.map(\.id)), Set(comics.filter { ReadingStatus.of($0.progress) == .unread }.map(\.id)))
        XCTAssertEqual(Set(inProgress.map(\.id)), Set(comics.filter { ReadingStatus.of($0.progress) == .inProgress }.map(\.id)))
        XCTAssertEqual(Set(completed.map(\.id)), Set(comics.filter { ReadingStatus.of($0.progress) == .completed }.map(\.id)))
        let homeUnread = library.homeSnapshot?.shelves.first { $0.kind == .unread }?.comics ?? []
        XCTAssertEqual(Set(homeUnread.map(\.id)), Set(unread.map(\.id)))
        XCTAssertEqual(Set(SmartCollectionKind.unread.comics(in: library).map(\.id)), Set(unread.map(\.id)))
        XCTAssertEqual(Set(SmartCollectionKind.completed.comics(in: library).map(\.id)), Set(completed.map(\.id)))
    }

    func testUpNextUsesNaturalOrderAndSkipsFinishedOrActiveSeries() {
        let first = comic("Series/Issue 1.cbz", page: 20)
        let second = comic("Series/Issue 2.cbz", page: 20)
        let tenth = comic("Series/Issue 10.cbz")
        let active = comic("Active/Issue 2.cbz", page: 5)
        let inputs = [tenth, second, first, comic("Active/Issue 1.cbz", page: 20), active,
                      comic("Active/Issue 3.cbz"), comic("Done/Issue 1.cbz", page: 20),
                      comic("Unstarted/Issue 1.cbz"), comic("Unstarted/Issue 2.cbz")]
        XCTAssertEqual(HomeRecommendations.upNext(inputs, roots: [], readDates: [:]).map(\.id), [tenth.id])
    }

    func testUpNextKeepsFoldersSeparateExcludesRootAndUsesCompletedIssueRecency() {
        let old = comic("Old/1.cbz", page: 20)
        let recent = comic("Recent/1.cbz", page: 20)
        let a = comic("Old/2.cbz")
        let b = comic("Recent/2.cbz")
        let roots = [URL(fileURLWithPath: "/fixture/Library")]
        let candidates = [old, recent, a, b, comic("1.cbz", page: 20), comic("2.cbz")]
        XCTAssertEqual(HomeRecommendations.upNext(candidates, roots: roots,
            readDates: [old.id: Date(timeIntervalSince1970: 1), recent.id: Date(timeIntervalSince1970: 2)])
            .map(\.id), [b.id, a.id])
    }

    func testRediscoverIsStableBoundedAndExcludesReadingAndCompletedComics() {
        let unread = (0..<80).map { comic("Series/\($0).cbz") }
        let excluded = [comic("Reading.cbz", page: 5), comic("Finished.cbz", page: 20),
                        comic("Unknown.cbz", page: 4, count: 0)]
        let first = HomeRecommendations.rediscover(unread + excluded, seed: 10)
        XCTAssertEqual(first.count, 18)
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: Set(excluded.map(\.id))))
        XCTAssertEqual(first, HomeRecommendations.rediscover(Array((unread + excluded).reversed()), seed: 10))
        XCTAssertNotEqual(first, HomeRecommendations.rediscover(unread + excluded, seed: 11))
        XCTAssertEqual(HomeRecommendations.rediscover([], seed: 1), [])
        XCTAssertEqual(HomeRecommendations.rediscover(unread, seed: 1, limit: 0), [])
    }

    func testShelfOrderMigratesAndRetainsHiddenShelvesWhenMoved() {
        let saved = "recentlyRead,invalid,recentlyRead,continueReading"
        let order = HomeSection.ordered(saved)
        XCTAssertEqual(order.first, .recentlyRead)
        XCTAssertEqual(Set(order), Set(HomeSection.allCases))
        XCTAssertEqual(order.count, HomeSection.allCases.count)
        let moved = HomeSection.moving(.continueReading, by: -1, in: saved)
        XCTAssertEqual(HomeSection.ordered(moved).first, .continueReading)
        XCTAssertEqual(HomeSection.moving(.continueReading, by: -1, in: moved), moved)
    }

    @MainActor
    func testPinningRoundTripsAndFailedWritesLeaveCollectionUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Favorites")
        let initial = try XCTUnwrap(store.collection(id))
        try store.setPinned(true, in: id)
        let saved = try XCTUnwrap(store.collection(id))
        XCTAssertEqual(saved.pinned, true)
        XCTAssertEqual(saved.items, initial.items)
        XCTAssertEqual(saved.created, initial.created)
        XCTAssertEqual(CollectionStore(directory: root).collection(id)?.pinned, true)
        let file = root.appendingPathComponent(id + ".json")
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.setPinned(false, in: id))
        XCTAssertEqual(store.collection(id)?.pinned, true)
        let dropped = try ["One", "Two"].map { title in
            try JSONDecoder().decode(CollectionItem.self, from: JSONSerialization.data(withJSONObject: [
                "id": title, "kind": "online", "title": title, "mirrors": [], "mustRead": false
            ]))
        }
        XCTAssertFalse(store.add(dropped, to: id), "A multi-item drop must fail as one operation")
        XCTAssertTrue(store.collection(id)?.items.isEmpty == true, "Failed batch must not publish partial additions")
        XCTAssertThrowsError(try store.rename(id, to: "Broken rename"))
        XCTAssertEqual(store.collection(id)?.name, "Favorites")
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        try store.setPinned(false, in: id)
        try store.rename(id, to: "Renamed")
        XCTAssertNil(CollectionStore(directory: root).collection(id)?.pinned)
        XCTAssertEqual(CollectionStore(directory: root).collection(id)?.name, "Renamed")
        try FileManager.default.removeItem(at: file)
        store.delete(id)
        XCTAssertNotNil(store.collection(id), "Failed deletion must retain the visible collection")
        XCTAssertNotNil(store.persistenceError)
        try original.write(to: file)
        store.delete(id)
        XCTAssertNil(store.collection(id))

        let blockedDirectory = root.appendingPathComponent("blocked")
        try Data("file".utf8).write(to: blockedDirectory)
        let blockedStore = CollectionStore(directory: blockedDirectory)
        XCTAssertEqual(blockedStore.create(name: "Unavailable"), "")
        XCTAssertTrue(blockedStore.collections.isEmpty)
        XCTAssertNotNil(blockedStore.persistenceError)
    }

    @MainActor
    func testLegacyMigrationKeepsSourceOnFailureAndRetries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("collections")
        let blockedDirectory = root.appendingPathComponent("blocked")
        try Data("block".utf8).write(to: blockedDirectory)
        let legacy = root.appendingPathComponent("legacy-collections.json")
        let originalCollection = Collection(name: "Legacy Favorites")
        try JSONEncoder().encode([originalCollection]).write(to: legacy)

        let failedMigration = CollectionStore(directory: blockedDirectory, legacyFile: legacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path), "Failed migration must preserve its source")
        XCTAssertNotNil(failedMigration.persistenceError, "A failed migration must be reported even when existing files load")

        try FileManager.default.removeItem(at: blockedDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var alreadyMigrated = originalCollection
        alreadyMigrated.name = "Edited after partial migration"
        try JSONEncoder().encode(alreadyMigrated).write(to: directory.appendingPathComponent(alreadyMigrated.id + ".json"))
        let migrated = CollectionStore(directory: directory, legacyFile: legacy)
        XCTAssertEqual(migrated.collection(originalCollection.id)?.name, "Edited after partial migration")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathExtension("migrated").path))
    }

    @MainActor
    func testPinnedCollectionReturnsToHomeWithoutIntermediateCollectionsPage() {
        let router = AppRouter(model: AppModel())
        router.showHome()
        router.openCollection("pinned")
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, "pinned")
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.route, .library)
        router.goForward()
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, "pinned")
    }
}
