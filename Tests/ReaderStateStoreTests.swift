import XCTest

@testable import ComicViewer

@MainActor
final class ReaderStateStoreTests: XCTestCase {
    func testBackgroundSaveThenImmediateCloseKeepsLatestPage() async throws {
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [])
        store.scheduleSave(ComicState(lastPage: "a.jpg", lastIndex: 0))
        for _ in 0..<100 {
            if store.load().state?.lastPage == "a.jpg" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.load().state?.lastPage, "a.jpg")
        store.scheduleSave(ComicState(lastPage: "b.jpg", lastIndex: 1))
        store.close()
        XCTAssertEqual(try ComicStateFiles.read(at: stateURL).lastPage, "b.jpg")
    }

    func testConcurrentTransactionsKeepAllAnnotations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = ComicStateFiles(directory: directory).url(for: "book")
        try ComicStateFiles.write(ComicState(), to: url)
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            do {
                try ComicStateFiles.transaction(at: url) {
                    var state = try ComicStateFiles.read(at: url)
                    state.chapters.append(String(index))
                    try ComicStateFiles.write(state, to: url)
                }
            } catch { XCTFail(String(describing: error)) }
        }
        XCTAssertEqual(try Set(ComicStateFiles.read(at: url).chapters), Set((0..<32).map { String($0) }))
    }

    func testDelayedDesktopAnnotationsRespectPhoneProgressUntilNavigation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ComicStateFiles(directory: directory)
        let reader = ReaderStateStore(files: files)
        let key = "book"
        var desktop = ComicState(lastPage: "a", lastIndex: 0, pageCount: 10, path: key)
        try files.save(desktop, forKey: key)
        reader.configure(comicKey: key, legacyStateURLs: [])
        desktop.chapters = ["a"]
        reader.scheduleSave(desktop)
        XCTAssertTrue(try ServerProgress.commit(key: key, index: 5, count: 10, lastPage: "f",
            seconds: 31, visited: 4, clientID: UUID().uuidString, sequence: 1, directory: directory))
        reader.flush()
        XCTAssertEqual(files.load(forKey: key)?.lastIndex, 5)
        XCTAssertEqual(files.load(forKey: key)?.chapters, ["a"])
        desktop.lastPage = "b"
        desktop.lastIndex = 1
        XCTAssertTrue(reader.save(desktop).succeeded)
        XCTAssertEqual(files.load(forKey: key)?.lastIndex, 1)
        XCTAssertEqual(files.load(forKey: key)?.readingQualified, true)
        let damaged = Data("damaged".utf8)
        try damaged.write(to: files.url(for: key))
        XCTAssertFalse(reader.save(desktop).succeeded)
        XCTAssertThrowsError(try ServerProgress.commit(key: key, index: 2, count: 10, lastPage: "c",
            seconds: 31, visited: 4, clientID: nil, sequence: nil, directory: directory))
        XCTAssertEqual(try Data(contentsOf: files.url(for: key)), damaged)
    }

    func testReaderAndLibraryShareInjectedFilesAcrossRelocation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ComicStateFiles(directory: directory)
        let library = LibraryReadingState(directory: directory)
        let reader = ReaderStateStore(files: files)
        let key = "/fixture/book"
        var state = ComicState(path: key)
        state.horizontalFormat = true
        state.progressVersions = ["device": 4]
        try library.save(state, forKey: key)
        reader.configure(comicKey: key, legacyStateURLs: [])
        XCTAssertEqual(reader.load().state?.horizontalFormat, true)
        reader.save(ComicState(lastPage: "1.jpg", lastIndex: 0, pageCount: 2, path: key))
        let saved = try XCTUnwrap(library.load(forKey: key))
        XCTAssertEqual(saved.progressVersions?["device"], 4)
        XCTAssertEqual(saved.lastIndex, 0)
        reader.relocateDestination(to: "/fixture/new")
        reader.save(ComicState(lastPage: "2.jpg", lastIndex: 1, pageCount: 2, path: "/fixture/new"))
        XCTAssertEqual(library.load(forKey: "/fixture/new")?.lastIndex, 1)
        XCTAssertEqual(library.load(forKey: key)?.lastIndex, 0)
    }

    func testSeriesFormatAppliesToNestedAndFutureIssuesWithoutAffectingSiblingSeries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file: (String) -> URL = { root.appendingPathComponent(CentralStore.sha256($0) + ".json") }
        let folder = URL(fileURLWithPath: "/library/The Private Eye")
        let first = folder.appendingPathComponent("001.cbz").path
        let nested = folder.appendingPathComponent("extras").path
        let extra = folder.appendingPathComponent("extras/002.cbz").path
        let future = folder.appendingPathComponent("003.cbz").path
        let sibling = "/library/The Private Eye Extra/001.cbz"
        var state = ComicState(chapters: ["chapter"], lastPage: "p", lastIndex: 6, pageCount: 20)
        state.horizontalFormat = false; state.customCover = "cover.jpg"
        try JSONEncoder().encode(state).write(to: file(first))
        var nestedState = ComicState(); nestedState.horizontalFormat = false
        try JSONEncoder().encode(nestedState).write(to: file(nested))
        let formats = ComicFormatStore(stateURL: file)
        try formats.setHorizontal(true, forSeries: folder, comicKeys: [first, extra, sibling])
        XCTAssertTrue(formats.isHorizontal(first))
        XCTAssertTrue(formats.isHorizontal(extra))
        XCTAssertTrue(formats.isHorizontal(future), "New issues inherit the saved series preference")
        XCTAssertFalse(formats.isHorizontal(sibling), "Folder prefix boundaries must be respected")
        let saved = try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: file(first)))
        XCTAssertEqual(saved.lastIndex, 6); XCTAssertEqual(saved.chapters, ["chapter"])
        XCTAssertEqual(saved.customCover, "cover.jpg"); XCTAssertNil(saved.horizontalFormat)
        let restored = ComicFormatStore(stateURL: file)
        await restored.load(future)
        XCTAssertTrue(restored.isHorizontal(future))
        try restored.setHorizontal(false, forSeries: folder, comicKeys: [first, extra])
        XCTAssertFalse(restored.isHorizontal(first))
        XCTAssertFalse(restored.isHorizontal(future))
    }

    func testIssueCanOptOutOfSeriesAndProgressResetKeepsThatOverride() async throws {
        let folder = URL(fileURLWithPath: "/tmp/SeriesFormatTests-" + UUID().uuidString)
        let issue = folder.appendingPathComponent("001.cbz").path
        defer {
            for key in [folder.path, issue] { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: key)) }
        }
        let formats = ComicFormatStore()
        try formats.setHorizontal(true, forSeries: folder, comicKeys: [issue])
        try formats.setHorizontal(false, for: issue)
        XCTAssertFalse(formats.isHorizontal(issue))
        XCTAssertEqual(CentralStore.loadState(forKey: issue)?.horizontalFormat, false)
        let store = ReaderStateStore()
        store.configure(comicKey: issue, legacyStateURLs: [])
        XCTAssertTrue(store.save(ComicState()).succeeded)
        store.resetReading(ComicState())
        XCTAssertEqual(CentralStore.loadState(forKey: issue)?.horizontalFormat, false)
        let restored = ComicFormatStore()
        await restored.load(issue)
        XCTAssertFalse(restored.isHorizontal(issue))
        XCTAssertTrue(restored.isHorizontal(folder.path))
    }

    func testSeriesChangePreflightsDamagedStateBeforeChangingAnyIssue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file: (String) -> URL = { root.appendingPathComponent(CentralStore.sha256($0) + ".json") }
        let folder = URL(fileURLWithPath: "/library/Series")
        let issue = folder.appendingPathComponent("001.cbz").path
        let corrupt = Data("corrupt annotations".utf8)
        try corrupt.write(to: file(issue))
        let formats = ComicFormatStore(stateURL: file)
        XCTAssertThrowsError(try formats.setHorizontal(true, forSeries: folder, comicKeys: [issue]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(folder.path).path))
        XCTAssertEqual(try Data(contentsOf: file(issue)), corrupt)
    }

    func testSeriesChangeRollsBackFolderRuleIfDescendantWriteFails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = URL(fileURLWithPath: "/library/Series"), issue = "/library/Series/001.cbz"
        let rule = root.appendingPathComponent("folder.json"), book = locked.appendingPathComponent("book.json")
        var state = ComicState(chapters: ["keep-me"]); state.horizontalFormat = false
        let original = try JSONEncoder().encode(state)
        try original.write(to: book)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let formats = ComicFormatStore(stateURL: { key in
            if key == folder.path { return rule }
            if key == issue { return book }
            return root.appendingPathComponent(CentralStore.sha256(key) + ".json")
        })
        XCTAssertThrowsError(try formats.setHorizontal(true, forSeries: folder, comicKeys: [issue]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rule.path))
        XCTAssertEqual(try Data(contentsOf: book), original)
    }

    func testHorizontalPreferencePreservesStateAndCanBeRemoved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("state.json")
        let formats = ComicFormatStore(stateURL: { _ in file })
        try formats.setHorizontal(true, for: "book")
        var state = try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: file))
        XCTAssertEqual(state.horizontalFormat, true)
        XCTAssertEqual(state.readingQualified, false, "Changing the format must not count as reading")
        state.chapters = ["a"]; state.lastPage = "b"; state.lastIndex = 4
        state.customCover = "cover.jpg"; state.progressVersions = ["device": 8]
        try JSONEncoder().encode(state).write(to: file)
        let restored = ComicFormatStore(stateURL: { _ in file })
        await restored.load("book")
        XCTAssertTrue(restored.isHorizontal("book"))
        try restored.setHorizontal(false, for: "book")
        state = try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: file))
        XCTAssertNil(state.horizontalFormat)
        XCTAssertEqual(state.chapters, ["a"]); XCTAssertEqual(state.lastIndex, 4)
        XCTAssertEqual(state.customCover, "cover.jpg"); XCTAssertEqual(state.progressVersions, ["device": 8])
    }

    func testFormatChangeRejectsDamagedStateInsteadOfOverwritingIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data("damaged state requiring recovery".utf8)
        try bytes.write(to: file)
        let formats = ComicFormatStore(stateURL: { _ in file })
        XCTAssertThrowsError(try formats.setHorizontal(true, for: "book"))
        XCTAssertFalse(formats.isHorizontal("book"))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testPendingReaderSaveAndResetPreserveHorizontalFormat() throws {
        let key = "/tmp/HorizontalComicTests-" + UUID().uuidString
        let file = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ReaderStateStore()
        store.configure(comicKey: key, legacyStateURLs: [])
        var progress = ComicState(lastPage: "page.jpg", lastIndex: 3, pageCount: 10)
        store.scheduleSave(progress)
        let formats = ComicFormatStore(stateURL: { _ in file }, willChange: { _ in store.flush() })
        try formats.setHorizontal(true, for: key)
        XCTAssertEqual(CentralStore.loadState(forKey: key)?.lastIndex, 3)
        progress.lastIndex = 4
        XCTAssertTrue(store.save(progress).succeeded)
        XCTAssertEqual(CentralStore.loadState(forKey: key)?.horizontalFormat, true)
        store.resetReading(ComicState())
        let reset = try XCTUnwrap(CentralStore.loadState(forKey: key))
        XCTAssertEqual(reset.horizontalFormat, true)
        XCTAssertNil(reset.lastPage)
        XCTAssertEqual(reset.readingQualified, false)
    }

    func testLibraryResetIncludingChaptersKeepsIssueFormat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = root.path, file = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: file) }
        var state = ComicState(chapters: ["001.jpg"], lastPage: "001.jpg", lastIndex: 0, pageCount: 1, path: key)
        state.horizontalFormat = true; state.readingQualified = true
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
        let comic = Comic(url: root, series: "", isArchive: false, coverURL: nil,
            pageCount: 1, progress: nil, chapterCount: 1, metaTitle: nil, tooltip: nil)
        let library = LibraryModel(rootFolders: [])
        library.resetState(comic, removingChapters: true)
        let reset = try XCTUnwrap(CentralStore.loadState(forKey: key))
        XCTAssertEqual(reset.horizontalFormat, true)
        XCTAssertTrue(reset.chapters.isEmpty)
        XCTAssertNil(reset.lastIndex)
        XCTAssertEqual(reset.readingQualified, false)
    }

    func testHorizontalFormatIsBackwardCompatibleAndIncludedInBackups() throws {
        let legacy = try JSONDecoder().decode(ComicState.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.horizontalFormat)
        var state = ComicState(path: "/tmp/book.cbz")
        state.horizontalFormat = true
        let backup = ReadingStateBackup(libraryRoots: [], entries: [
            .init(path: "/tmp/book.cbz", relativePaths: [], state: state)
        ])
        let restored = try ReadingStateBackup.decode(ReadingStateBackup.encode(backup))
        XCTAssertEqual(restored.entries.first?.state.horizontalFormat, true)
    }

    func testOnlineKeysKeepHostQueryAndLocalCompatibility() throws {
        let urls = ["https://first.example/issue?id=1", "https://first.example/issue?id=2",
                    "https://second.example/issue?id=1"].map { URL(string: $0)! }
        XCTAssertEqual(Set(urls.map(CentralStore.key)).count, 3)
        XCTAssertEqual(CentralStore.key(for: URL(fileURLWithPath: "/tmp/book.cbz")), "/tmp/book.cbz")
        for (index, url) in urls.enumerated() {
            let store = ReaderStateStore()
            let key = CentralStore.key(for: url)
            defer { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: key)) }
            store.configure(comicKey: key, legacyStateURLs: [])
            var state = ComicState()
            state.lastPage = "page-\(index)"
            state.lastIndex = index
            XCTAssertTrue(store.save(state).succeeded)
            XCTAssertEqual(CentralStore.loadState(forKey: key)?.lastIndex, index)
        }
    }

    func testOnlineMigrationRequiresUniquePageOwnershipAndKeepsOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = RemoteReadingHistory.ReadIssue(key: "https://a.example/issue", series: "", title: "A",
            cover: nil, pages: ["https://a.example/page.jpg"])
        let second = RemoteReadingHistory.ReadIssue(key: "https://b.example/issue", series: "", title: "B",
            cover: nil, pages: ["https://b.example/page.jpg"])
        let old = root.appendingPathComponent(CentralStore.sha256("/issue") + ".json")
        var state = ComicState()
        state.lastPage = first.pages[0]
        state.lastIndex = 14
        try JSONEncoder().encode(state).write(to: old)
        CentralStore.migrateOnlineStates([first, second], directory: root)
        let key = CentralStore.key(for: URL(string: first.key)!)
        let migrated = root.appendingPathComponent(CentralStore.sha256(key) + ".json")
        XCTAssertEqual(try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: migrated)).lastIndex, 14)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        let other = root.appendingPathComponent(CentralStore.sha256(CentralStore.key(for: URL(string: second.key)!)) + ".json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.removeItem(at: migrated)
        CentralStore.migrateOnlineStates([first, second], directory: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: migrated.path), "Reset progress must not reappear from legacy data")
        try FileManager.default.removeItem(at: root.appendingPathComponent(CentralStore.sha256(key) + ".online-migrated"))
        let ambiguous = RemoteReadingHistory.ReadIssue(key: second.key, series: "", title: "B",
            cover: nil, pages: first.pages)
        CentralStore.migrateOnlineStates([first, ambiguous], directory: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: migrated.path))
    }

    func testStablePluginIdentitySurvivesURLChangesAndSeparatesSources() throws {
        let identity = OnlineIssueIdentity(sourceID: "source-a", issueID: "issue-42")
        let other = OnlineIssueIdentity(sourceID: "source-b", issueID: "issue-42")
        var comic = Comic(url: URL(string: "https://example.com/old?token=1")!, series: "", isArchive: false,
            coverURL: nil, pageCount: 1, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil,
            remotePages: [URL(string: "https://example.com/page.jpg")!], onlineIdentity: identity)
        let key = comic.readingKey
        XCTAssertNotEqual(key, other.key)
        let changed = Comic(url: URL(string: "https://new.example.com/new?token=2")!, series: "", isArchive: false,
            coverURL: nil, pageCount: 1, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil,
            remotePages: comic.remotePages, onlineIdentity: identity)
        XCTAssertEqual(changed.readingKey, key)
        XCTAssertEqual(changed.id, comic.id)
        XCTAssertEqual(comic.withReadingState(nil).readingKey, key)
        XCTAssertEqual(try JSONDecoder().decode(Comic.self, from: JSONEncoder().encode(comic)).readingKey, key)
        comic.onlineIdentity = other
        XCTAssertNotEqual(comic.id, changed.id)
    }

    func testSourceIdentityHistoryRetainsTwoSourcesAtSameURL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json"))
        var comic = Comic(url: URL(string: "https://example.com/shared")!, series: "", isArchive: false,
            coverURL: nil, pageCount: 1, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil,
            remotePages: [URL(string: "https://example.com/page.jpg")!],
            onlineIdentity: OnlineIssueIdentity(sourceID: "a", issueID: "1"))
        history.record(comic)
        comic.onlineIdentity = OnlineIssueIdentity(sourceID: "b", issueID: "1")
        history.record(comic)
        XCTAssertEqual(history.issues.count, 2)
        XCTAssertEqual(Set(history.issues.map(\.readingKey)).count, 2)
        history.remove(comic)
        XCTAssertEqual(history.issues.count, 1)
        XCTAssertEqual(history.issues.first?.onlineIdentity?.sourceID, "a")
    }

    func testHomeSnapshotKeepsProgressForTwoSourcesWithSameIssueURL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = RemoteReadingHistory(fileURL: root.appendingPathComponent("history.json"))
        var keys: [String] = []
        defer {
            try? FileManager.default.removeItem(at: root)
            for key in keys { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: key)) }
        }
        for source in ["a", "b"] {
            let identity = OnlineIssueIdentity(sourceID: source, issueID: UUID().uuidString)
            let comic = Comic(url: URL(string: "https://example.com/shared")!, series: source, isArchive: false,
                coverURL: nil, pageCount: 10, progress: nil, chapterCount: 0, metaTitle: source, tooltip: nil,
                remotePages: [URL(string: "https://example.com/page.jpg")!], onlineIdentity: identity)
            history.record(comic)
            keys.append(comic.readingKey)
            let state = ComicState(lastPage: "page.jpg", lastIndex: 3, pageCount: 10, path: comic.readingKey,
                lastReadAt: Date(), readingQualified: true)
            try JSONEncoder().encode(state).write(to: CentralStore.stateURL(for: comic.readingKey), options: .atomic)
        }
        let snapshot = try HomeSnapshotBuilder.build(HomeSnapshotInput(comics: [], history: history.issues,
            offline: [], offlineDirectory: root, dismissals: [:]))
        let comics = snapshot.shelves.first { $0.kind == .continueReading }?.comics ?? []
        XCTAssertEqual(comics.count, 2)
        XCTAssertEqual(Set(comics.map(\.readingKey)), Set(keys))
    }

    func testExistingStableStateRetiresLegacyMigrationBeforeReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = "online:v1:https://example.com/issue"
        let key = OnlineIssueIdentity(sourceID: "fixture", issueID: "issue").key
        let destination = directory.appendingPathComponent(CentralStore.sha256(key) + ".json")
        let legacy = directory.appendingPathComponent(CentralStore.sha256(old) + ".json")
        try JSONEncoder().encode(ComicState(lastPage: "old.jpg", lastIndex: 9)).write(to: legacy)
        try JSONEncoder().encode(ComicState(lastPage: "new.jpg", lastIndex: 3)).write(to: destination)
        CentralStore.migrateOnlineState(from: old, to: key, directory: directory)
        try FileManager.default.removeItem(at: destination)
        CentralStore.migrateOnlineState(from: old, to: key, directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    private var comicKey: String!
    private var stateURL: URL!

    override func setUp() {
        super.setUp()
        comicKey = "/tmp/ComicViewerTests/state-" + UUID().uuidString
        stateURL = CentralStore.stateURL(for: comicKey)
        try? FileManager.default.removeItem(at: stateURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: stateURL)
        stateURL = nil
        comicKey = nil
        super.tearDown()
    }

    func testSaveAndLoadRoundTrip() {
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [])

        let state = ComicState(
            version: 3,
            chapters: ["page-2.jpg"],
            chapterNames: ["page-2.jpg": "Chapter Two"],
            lastPage: "page-3.jpg",
            lastIndex: 2,
            pageCount: 3,
            manualRotate: nil,
            path: comicKey
        )

        store.save(state)
        let loaded = store.load()

        XCTAssertFalse(loaded.migratedFromLegacy)
        XCTAssertEqual(loaded.state?.chapters, state.chapters)
        XCTAssertEqual(loaded.state?.chapterNames, state.chapterNames)
        XCTAssertEqual(loaded.state?.lastPage, state.lastPage)
        XCTAssertEqual(loaded.state?.lastIndex, state.lastIndex)
        XCTAssertEqual(loaded.state?.pageCount, state.pageCount)
    }

    func testResetDropsPendingProgressAndRestartsReadingQualification() async throws {
        var initial = ComicState(chapters: ["02.jpg"], chapterNames: ["02.jpg": "Chapter two"],
            lastPage: "03.jpg", lastIndex: 2, pageCount: 5, path: comicKey)
        initial.readingQualified = true
        initial.lastReadAt = Date()
        initial.customCover = "chosen.jpg"
        try JSONEncoder().encode(initial).write(to: stateURL)
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [])
        for _ in 0..<30 { store.recordActivity(seconds: 1, page: 2) }
        store.scheduleSave(initial)
        store.resetReading(initial)
        store.flush()
        try await Task.sleep(for: .milliseconds(700))
        let reset = try XCTUnwrap(store.load().state)
        XCTAssertNil(reset.lastPage)
        XCTAssertNil(reset.lastIndex)
        XCTAssertNil(reset.lastReadAt)
        XCTAssertEqual(reset.readingQualified, false)
        XCTAssertEqual(reset.chapters, initial.chapters)
        XCTAssertEqual(reset.customCover, "chosen.jpg")
        XCTAssertFalse(store.qualifiesAsReading)
        store.recordActivity(seconds: 1, page: 0)
        store.save(ComicState(chapters: initial.chapters, lastPage: "01.jpg", lastIndex: 0, pageCount: 5))
        XCTAssertEqual(store.load().state?.readingQualified, false)
        XCTAssertNil(store.load().state?.lastReadAt)
    }

    func testReadingAndResetKeepChosenArtwork() throws {
        var saved = ComicState()
        saved.customCover = "chosen-artwork.jpg"
        try JSONEncoder().encode(saved).write(to: stateURL)
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [])
        store.save(ComicState(lastPage: "03.jpg", lastIndex: 2, pageCount: 10))
        XCTAssertEqual(store.load().state?.customCover, "chosen-artwork.jpg")
        store.save(ComicState())
        XCTAssertEqual(store.load().state?.customCover, "chosen-artwork.jpg")
        XCTAssertNil(store.load().state?.lastPage)
    }

    func testLegacySidecarIsLoadedAndMarkedForMigration() throws {
        let legacyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicViewerLegacy-" + UUID().uuidString + ".comicviewer.json")
        defer { try? FileManager.default.removeItem(at: legacyURL) }

        let data = Data(#"{ "version": 1, "chapters": ["page-2.jpg"] }"#.utf8)
        try data.write(to: legacyURL, options: .atomic)

        let store = ReaderStateStore()
        store.configure(
            comicKey: comicKey,
            legacyStateURLs: [legacyURL]
        )

        let loaded = store.load()

        XCTAssertTrue(loaded.migratedFromLegacy)
        XCTAssertEqual(loaded.state?.chapters, ["page-2.jpg"])
    }

    func testFailedLegacyMigrationKeepsSidecarAndRetriesPendingSave() throws {
        let legacyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicViewerLegacy-" + UUID().uuidString + ".comicviewer.json")
        defer { try? FileManager.default.removeItem(at: legacyURL) }
        try Data(#"{ "version": 1, "chapters": ["page-2.jpg"] }"#.utf8).write(to: legacyURL)

        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [legacyURL])
        let legacy = store.load()
        XCTAssertTrue(legacy.migratedFromLegacy)

        XCTAssertFalse(store.save(try XCTUnwrap(legacy.state)).succeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))

        try FileManager.default.removeItem(at: stateURL)
        store.flush()
        XCTAssertEqual(store.load().state?.chapters, ["page-2.jpg"])
        XCTAssertTrue(store.save(try XCTUnwrap(legacy.state)).succeeded)
        store.removeLegacyStateFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    func testConfigureFlushesPendingSaveToPreviousComicOnly() async {
        let firstKey = comicKey!
        let secondKey = "/tmp/ComicViewerTests/state-" + UUID().uuidString

        let store = ReaderStateStore()
        store.configure(comicKey: firstKey, legacyStateURLs: [])

        let first = ComicState(
            version: 3,
            chapters: [],
            chapterNames: [:],
            lastPage: "page-1.jpg",
            lastIndex: 0,
            pageCount: 1,
            manualRotate: nil,
            path: firstKey
        )
        store.scheduleSave(first)

        store.configure(comicKey: secondKey, legacyStateURLs: [])

        try? await Task.sleep(for: .seconds(0.8))

        let saved = try? JSONDecoder().decode(ComicState.self, from: Data(contentsOf: CentralStore.stateURL(for: firstKey)))
        XCTAssertEqual(saved?.lastPage, "page-1.jpg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: CentralStore.stateURL(for: secondKey).path))
        try? FileManager.default.removeItem(at: CentralStore.stateURL(for: secondKey))
    }
    func testCancelFlushesLatestPositionImmediately() {
        let store = ReaderStateStore()
        store.configure(comicKey: comicKey, legacyStateURLs: [])
        var state = ComicState(version: 3, chapters: [], chapterNames: [:], lastPage: "1.jpg", lastIndex: 0, pageCount: 4, manualRotate: nil, path: comicKey)
        store.scheduleSave(state)
        state.lastPage = "3.jpg"; state.lastIndex = 2
        store.scheduleSave(state)
        store.cancel()
        XCTAssertEqual(store.load().state?.lastPage, "3.jpg")
        XCTAssertEqual(store.load().state?.lastIndex, 2)
    }

}

@MainActor
final class ReadingQualificationTests: XCTestCase {
    func testPreviewPreservesResumeWithoutAppearingInHistory() throws {
        let key = "/tmp/preview-" + UUID().uuidString
        let url = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ReaderStateStore()
        store.configure(comicKey: key, legacyStateURLs: [])
        for page in 0..<5 { store.recordActivity(seconds: 1, page: page) }
        store.save(ComicState(lastPage: "5.jpg", lastIndex: 4, pageCount: 10, path: key))
        XCTAssertEqual(store.load().state?.lastIndex, 4)
        XCTAssertEqual(store.load().state?.readingQualified, false)
        XCTAssertNil(CentralStore.lastReadDate(forKey: key))
    }

    func testDurationOrDurationWithProgressQualifies() {
        let store = ReaderStateStore()
        store.configure(comicKey: nil, legacyStateURLs: [])
        for _ in 0..<29 { store.recordActivity(seconds: 1, page: 0) }
        XCTAssertFalse(store.qualifiesAsReading)
        store.recordActivity(seconds: 1, page: 0)
        XCTAssertTrue(store.qualifiesAsReading)
        store.configure(comicKey: nil, legacyStateURLs: [])
        for i in 0..<9 { store.recordActivity(seconds: 1, page: i % 3) }
        XCTAssertFalse(store.qualifiesAsReading)
        store.recordActivity(seconds: 1, page: 2)
        XCTAssertTrue(store.qualifiesAsReading)
    }

    func testPreviewDoesNotPromoteAnEarlierRead() throws {
        let key = "/tmp/read-preview-" + UUID().uuidString
        let url = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: url) }
        let date = Date(timeIntervalSince1970: 100)
        try JSONEncoder().encode(ComicState(lastPage: "1.jpg", path: key, lastReadAt: date, readingQualified: true)).write(to: url)
        let store = ReaderStateStore()
        store.configure(comicKey: key, legacyStateURLs: [])
        store.recordActivity(seconds: 1, page: 1)
        store.save(ComicState(lastPage: "2.jpg", path: key))
        XCTAssertEqual(store.load().state?.lastReadAt, date)
        XCTAssertEqual(CentralStore.lastReadDate(forKey: key), date)
    }
}
