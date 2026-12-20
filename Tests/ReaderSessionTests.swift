import XCTest
import ImageIO

@testable import ComicViewer

@MainActor
final class ReaderSessionTests: XCTestCase {
    private var session: ReaderSession!

    private func makePagePNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 24, bitsPerComponent: 8,
            bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    override func setUp() {
        super.setUp()
        session = ReaderSession()
    }

    override func tearDown() {
        session.cancel()
        session = nil
        super.tearDown()
    }

    func testCloseDropsPageStateAndReopensAtSavedPosition() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            session.cancel()
            try? FileManager.default.removeItem(at: CentralStore.stateURL(for: folder.path))
            try? FileManager.default.removeItem(at: folder)
        }
        let pages = (0..<4).map { folder.appendingPathComponent("\($0).png") }
        for page in pages { try makePagePNG().write(to: page) }
        session.prepareForOpen(name: "Test", remote: false)
        session.beginComic(items: pages, folder: folder, comicKey: folder.path)
        session.goTo(index: 2)
        session.cancel()
        await Task.yield()
        XCTAssertTrue(session.items.isEmpty)
        XCTAssertTrue(session.chapters.isEmpty)
        XCTAssertNil(session.current)
        XCTAssertNil(session.currentComicKey)
        XCTAssertNil(session.comicTitle)
        XCTAssertFalse(session.isLoadingPage)
        session.prepareForOpen(name: "Test", remote: false)
        session.beginComic(items: pages, folder: folder, comicKey: folder.path)
        XCTAssertEqual(session.index, 2)
    }

    func testColdSeriesDefaultIsResolvedBeforeFirstPageAppears() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let issue = folder.appendingPathComponent("issue")
        try FileManager.default.createDirectory(at: issue, withIntermediateDirectories: true)
        let previous = ReaderSettings.shared.defaultView
        defer {
            session.cancel(); ReaderSettings.shared.defaultView = previous
            for key in [folder.path, issue.path] { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: key)) }
            try? FileManager.default.removeItem(at: folder)
            ComicFormatStore.shared.invalidate()
        }
        var state = ComicState(path: folder.path); state.horizontalFormat = true
        try JSONEncoder().encode(state).write(to: CentralStore.stateURL(for: folder.path), options: .atomic)
        let page = issue.appendingPathComponent("001.png")
        try makePagePNG().write(to: page)
        ComicFormatStore.shared.invalidate()
        ReaderSettings.shared.defaultView = .vertical
        session.prepareForOpen(name: "Issue inheriting a horizontal series", remote: false)
        session.beginComic(items: [page], folder: issue, comicKey: issue.path)
        for _ in 0..<100 where session.current == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(session.current)
        XCTAssertFalse(session.readingPortrait, "The first visible page must already use the inherited default")
    }

    func testHorizontalIssueOverridesGlobalRotationAndReopensHorizontally() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = CentralStore.key(for: folder), file = CentralStore.stateURL(for: key)
        let previous = ReaderSettings.shared.defaultView
        defer {
            session.cancel(); ReaderSettings.shared.defaultView = previous
            try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: file)
        }
        let page = folder.appendingPathComponent("001.png")
        try makePagePNG().write(to: page)
        var state = ComicState(path: key); state.horizontalFormat = true
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
        ReaderSettings.shared.defaultView = .vertical
        session.prepareForOpen(name: "Horizontal issue", remote: false)
        session.beginComic(items: [page], folder: folder, comicKey: key)
        XCTAssertFalse(session.readingPortrait)
        _ = session.toggleReadingRotation()
        XCTAssertTrue(session.readingPortrait, "R still permits temporary rotation")
        session.prepareForOpen(name: "Horizontal issue", remote: false)
        session.beginComic(items: [page], folder: folder, comicKey: key)
        XCTAssertFalse(session.readingPortrait, "The issue's default survives reopening")
        ComicFormatStore.shared.remember(false, for: key)
        session.applyComicFormatPreference()
        XCTAssertTrue(session.readingPortrait, "Unchecking the preference restores the global default")
    }

    func testDefaultRotationTogglePersistsAndClearsCurrentComicOverride() {
        let settings = ReaderSettings.shared
        let previous = settings.defaultView
        defer { settings.defaultView = previous }
        settings.defaultView = .horizontal
        _ = session.toggleReadingRotation()
        XCTAssertTrue(session.readingPortrait)
        XCTAssertEqual(settings.defaultView, .horizontal, "R only rotates this comic")
        XCTAssertEqual(session.toggleDefaultReadingRotation(), "Default rotation: Vertical")
        XCTAssertEqual(settings.defaultView, .vertical)
        XCTAssertTrue(session.readingPortrait)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "reader.defaultView"), "vertical")
        _ = session.toggleDefaultReadingRotation()
        XCTAssertFalse(session.readingPortrait, "The default replaces the earlier per-comic override")
        XCTAssertEqual(settings.defaultView, .horizontal)
    }

    func testBeginComicSetsExplicitStartIndex() {
        let pages = (1...3).map {
            URL(fileURLWithPath: "/tmp/ComicViewerTests/page\($0).jpg")
        }

        session.beginComic(
            items: pages,
            folder: nil,
            comicKey: nil,
            start: 1
        )

        XCTAssertEqual(session.items, pages)
        XCTAssertEqual(session.index, 1)
    }

    func testResetOpenComicReturnsToStartAndOptionallyRemovesChapterMarkers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = CentralStore.key(for: folder)
        defer {
            session.cancel()
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: CentralStore.stateURL(for: key))
        }
        let pages = (0..<3).map { folder.appendingPathComponent("\($0).png") }
        for page in pages { try makePagePNG().write(to: page) }
        session.beginComic(items: pages, folder: folder, comicKey: key, start: 1)
        _ = session.toggleChapter()
        session.goTo(index: 2)
        for _ in 0..<30 { session.recordReadingActivity(seconds: 1) }
        session.resetReading()
        session.flushState()
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.chapters.count, 1)
        let reset = try XCTUnwrap(CentralStore.loadState(forKey: key))
        XCTAssertNil(reset.lastPage)
        XCTAssertEqual(reset.readingQualified, false)
        session.resetReading(removingChapters: true)
        session.flushState()
        XCTAssertTrue(session.chapters.isEmpty)
        XCTAssertNil(CentralStore.loadState(forKey: key)?.lastPage)
    }

    func testContinuousPageLoadingDoesNotAdvanceReadingPosition() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try makePagePNG()
        let pages = (0..<3).map { directory.appendingPathComponent("\($0).png") }
        for page in pages { try data.write(to: page) }
        session.beginComic(items: pages, folder: directory, comicKey: nil, start: 1)
        let neighbor = await session.continuousPage(at: 2, maxPixel: 100)
        XCTAssertNotNil(neighbor)
        XCTAssertEqual(session.index, 1, "Preparing a scrolling neighbor must not mark it as the current page")
        XCTAssertEqual(session.items, pages)
        let invalid = await session.continuousPage(at: 3, maxPixel: 100)
        XCTAssertNil(invalid)
        session.goTo(index: 2)
        XCTAssertEqual(session.index, 2)
    }

    func testReaderPageSourceTypeDistinguishesRemoteAndLocal() {
        let local = ReaderPageSource.local(streamer: nil)
        let remote = ReaderPageSource.remote

        XCTAssertFalse(local.isRemote)
        XCTAssertTrue(remote.isRemote)
    }
    func testRetryFailedPageKeepsPositionAndLoadsRecoveredFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = directory.appendingPathComponent("page.png")
        session.beginComic(items: [page], folder: directory, comicKey: nil, start: 0)
        for _ in 0..<100 {
            if !session.isLoadingPage { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.canRetryPage)
        XCTAssertNil(session.current)
        let png = try makePagePNG()
        try png.write(to: page)
        session.retryPage()
        for _ in 0..<100 {
            if !session.isLoadingPage { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.index, 0)
        XCTAssertEqual(session.items, [page])
        XCTAssertNotNil(session.current)
        XCTAssertNil(session.failedURL)
    }
    func testLocalOpeningYieldsTheMainActorAndRejectsStaleFolderScans() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let stateURLs = [first, second].map { CentralStore.stateURL(for: CentralStore.key(for: $0)) }
        defer { try? FileManager.default.removeItem(at: root); for file in stateURLs { try? FileManager.default.removeItem(at: file) } }
        let png = try makePagePNG()
        for index in 0..<500 { try png.write(to: first.appendingPathComponent("\(index).png")) }
        try png.write(to: second.appendingPathComponent("selected.png"))
        let opener = SourceOpener(reader: session)
        opener.open(urls: [first])
        XCTAssertTrue(session.items.isEmpty, "Discovery must be deferred rather than blocking open()")
        // A mixed selection containing just one supported image still uses folder resume state.
        opener.open(urls: [second.appendingPathComponent("selected.png"), second.appendingPathComponent("ignored.txt")])
        for _ in 0..<150 {
            if session.items.count == 1 && !session.isLoadingPage { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.items.first?.lastPathComponent, "selected.png")
        XCTAssertEqual(session.currentComicKey, CentralStore.key(for: second))
        XCTAssertNotNil(session.current)
        opener.cancel()
    }

}
