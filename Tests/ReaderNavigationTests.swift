import XCTest
import SwiftUI

@testable import ComicViewer

@MainActor
final class ReaderViewportTests: XCTestCase {
    private let square = CGSize(width: 400, height: 400)

    func testWidthStartsAtTopAndRotationUsesDisplayedWidth() {
        let pixels = CGSize(width: 800, height: 1600)
        let upright = ReaderPageGeometry(pixels: pixels, portrait: true, rotate: false,
                                         fitWide: true, container: square)
        XCTAssertEqual(upright.fitted, CGSize(width: 200, height: 400))
        XCTAssertEqual(upright.baseline(.width).zoom, 2)
        XCTAssertEqual(upright.baseline(.width).pan, CGSize(width: 0, height: 200))
        let rotated = ReaderPageGeometry(pixels: pixels, portrait: true, rotate: true,
                                         fitWide: true, container: square)
        XCTAssertEqual(rotated.fitted, CGSize(width: 400, height: 200))
        XCTAssertEqual(rotated.baseline(.fit).zoom, 1)
        XCTAssertEqual(rotated.baseline(.height).zoom, 2)
        XCTAssertEqual(rotated.baseline(.actual).zoom, 4)
    }

    func testAutomaticWidthAndResolutionCaps() {
        let wide = ReaderPageGeometry(pixels: CGSize(width: 1200, height: 800), portrait: false,
                                      rotate: true, fitWide: true, container: CGSize(width: 900, height: 300))
        XCTAssertEqual(wide.baseline(.fit).zoom, 2)
        XCTAssertEqual(wide.baseline(.fit).pan.height, 150)
        let small = ReaderPageGeometry(pixels: square, portrait: false, rotate: false,
                                       fitWide: false, container: square)
        XCTAssertEqual(small.maximumZoom, 2.5)
        let large = ReaderPageGeometry(pixels: CGSize(width: 8000, height: 8000), portrait: false,
                                       rotate: false, fitWide: false, container: square)
        XCTAssertEqual(large.baseline(.actual).zoom, 8)
        let empty = ReaderPageGeometry(pixels: .zero, portrait: false, rotate: false,
                                       fitWide: false, container: .zero)
        XCTAssertEqual(empty.baseline(.width).zoom, 1)
        XCTAssertEqual(empty.clamped(square, zoom: 3), .zero)
    }

    func testPinchAnchorAndKeyboardHandoffAtPageEdge() {
        let geometry = ReaderPageGeometry(pixels: square, portrait: false, rotate: false,
                                          fitWide: false, container: square)
        let viewport = ReaderViewport()
        viewport.resize(geometry)
        XCTAssertFalse(viewport.panBy(dx: 1, dy: 0, in: geometry))
        viewport.magnify(from: 1, offset: .zero, scale: 2, anchor: CGPoint(x: 150, y: 250), in: geometry)
        XCTAssertEqual(viewport.pan, CGSize(width: 50, height: -50))
        XCTAssertTrue(viewport.panBy(dx: 1, dy: 0, in: geometry))
        viewport.move(by: CGSize(width: 1000, height: 0), in: geometry)
        XCTAssertEqual(viewport.pan.width, 200)
        XCTAssertFalse(viewport.panBy(dx: 1, dy: 0, in: geometry))
        XCTAssertTrue(viewport.panBy(dx: -1, dy: 0, in: geometry))
        viewport.smartZoom(at: .zero, in: geometry)
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.pan, .zero)
    }

    func testFitShortcutResetsMagnificationBeforeCycling() {
        let geometry = ReaderPageGeometry(pixels: square, portrait: false, rotate: false,
                                          fitWide: false, container: square)
        let viewport = ReaderViewport()
        viewport.resize(geometry)
        viewport.zoomBy(1.25, in: geometry)
        XCTAssertEqual(viewport.cycleFit(in: geometry), "Fit to screen")
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.cycleFit(in: geometry), "Fit width")
        XCTAssertEqual(viewport.cycleFit(in: geometry), "Fit height")
        XCTAssertEqual(viewport.cycleFit(in: geometry), "Actual size")
        XCTAssertEqual(viewport.cycleFit(in: geometry), "Fit page")
    }
}

final class ReaderTimelinePositionTests: XCTestCase {
    func testChapterRangesIncludeFrontMatterAndStopBeforeNextMarker() {
        let markers = [2, 6, 9]
        XCTAssertEqual(ReaderTimelinePosition.chapter(at: 1, count: 12, markers: markers), 0..<2)
        XCTAssertEqual(ReaderTimelinePosition.chapter(at: 2, count: 12, markers: markers), 2..<6)
        XCTAssertEqual(ReaderTimelinePosition.chapter(at: 11, count: 12, markers: markers), 9..<12)
        XCTAssertEqual(ReaderTimelinePosition.chapter(at: 1, count: 4, markers: []), 0..<4)
        XCTAssertNil(ReaderTimelinePosition.chapter(at: 0, count: 0, markers: []))
        XCTAssertNil(ReaderTimelinePosition.chapter(at: 1, count: 4, markers: [0, 9]))
    }

    func testContinuationAppearsOnlyImmediatelyBeforeTheNextChapter() {
        let markers = [2, 6, 9]
        XCTAssertNil(ReaderTimelinePosition.nextChapter(at: 1, markers: markers))
        XCTAssertNil(ReaderTimelinePosition.nextChapter(at: 4, markers: markers))
        XCTAssertEqual(ReaderTimelinePosition.nextChapter(at: 5, markers: markers), 1)
        XCTAssertEqual(ReaderTimelinePosition.nextChapter(at: 8, markers: markers), 2)
        XCTAssertNil(ReaderTimelinePosition.nextChapter(at: 9, markers: markers))
    }

    func testSeriesSelectionClampsAndRoundsPagePosition() {
        XCTAssertEqual(ReaderTimelinePosition.page(at: -1, count: 10), 0)
        XCTAssertEqual(ReaderTimelinePosition.page(at: 0.5, count: 10), 5)
        XCTAssertEqual(ReaderTimelinePosition.page(at: 2, count: 10), 9)
        XCTAssertNil(ReaderTimelinePosition.page(at: 0.5, count: 1))
        XCTAssertNil(ReaderTimelinePosition.page(at: .nan, count: 10))
    }
}

final class ReadingListTests: XCTestCase {
    func testChapterThumbnailUsesSelectedPageAndKeepsCompactCachedImage() async throws {
        guard ArchiveExtractor.sevenz != nil else { throw XCTSkip("Archive listing requires 7-Zip") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("pages")
        let cache = root.appendingPathComponent("covers")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, color) in [("page0.png", CGColor(red: 0, green: 1, blue: 0, alpha: 1)),
                              ("page1.png", CGColor(red: 1, green: 0, blue: 0, alpha: 1))] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 30, bitsPerComponent: 8,
                                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(color); context.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
            let image = try XCTUnwrap(context.makeImage())
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name))
        }
        let archive = root.appendingPathComponent("pages.cbz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, archive.path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let result = await ArchiveCover.chapterThumbnail(for: archive, entry: "page1.png", cacheDirectory: cache)
        let url = try XCTUnwrap(result)
        let decoded = try XCTUnwrap(ImageLoader.decodeDisplay(url, maxPixel: 500))
        let bitmap = NSBitmapImageRep(cgImage: decoded.cgImage)
        let color = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(NSColorSpace.deviceRGB))
        XCTAssertGreaterThan(color.redComponent, 0.9)
        // JPEG/ImageIO color conversion can shift channel values; the selected red page
        // must remain clearly distinct from the green first page.
        XCTAssertGreaterThan(color.redComponent, color.greenComponent + 0.5)
        XCTAssertLessThanOrEqual(max(bitmap.pixelsWide, bitmap.pixelsHigh), 500)
        let second = await ArchiveCover.chapterThumbnail(for: archive, entry: "page1.png", cacheDirectory: cache)
        XCTAssertEqual(second, url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path), [url.lastPathComponent])
    }

    func testPageCountsInspectFoldersAndArchivesWithoutExtractingPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("pages")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<4 { try Data([0]).write(to: folder.appendingPathComponent("page\(i).png")) }
        let chapter = ReadingListEntry(title: "Chapter", comicPath: folder.path,
                                      chapterKey: "page1.png", endChapterKey: "page3.png")
        let whole = ReadingListEntry(title: "Whole comic", comicPath: folder.path)
        let pending = ReadingListEntry(title: "Pending")
        let missing = ReadingListEntry(title: "Missing", comicPath: folder.path, chapterKey: "missing.png")
        let counts = await ReadingListSupport.pageCounts(for: [chapter, whole, pending, missing])
        XCTAssertEqual(counts[chapter.id], 2)
        XCTAssertEqual(counts[whole.id], 4)
        XCTAssertNil(counts[pending.id])
        XCTAssertNil(counts[missing.id])
        guard ArchiveExtractor.sevenz != nil else { throw XCTSkip("Archive listing requires 7-Zip") }
        let archive = root.appendingPathComponent("pages.cbz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, archive.path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let archived = ReadingListEntry(title: "Archived chapter", comicPath: archive.path,
                                       chapterKey: "page1.png", endChapterKey: "page3.png")
        let archiveCounts = await ReadingListSupport.pageCounts(for: [archived])
        XCTAssertEqual(archiveCounts[archived.id], 2)
    }

    private var pages: [URL] {
        (0..<6).map { URL(fileURLWithPath: "/tmp/extraction-a/nested/page\($0).png") }
    }

    func testChapterRangeStopsAtNextBoundaryAndCanSpanChapters() throws {
        var entry = ReadingListEntry(title: "Story", chapterKey: "nested/page1.png")
        XCTAssertEqual(try ReadingListSupport.bounds(for: entry, pages: pages, chapterIndices: [1, 3, 5]), 1..<3)
        entry.endChapterKey = "nested/page5.png"
        XCTAssertEqual(try ReadingListSupport.bounds(for: entry, pages: pages, chapterIndices: [1, 3, 5]), 1..<5)
        entry.endChapterKey = "nested/page0.png"
        XCTAssertThrowsError(try ReadingListSupport.bounds(for: entry, pages: pages, chapterIndices: [1, 3, 5]))
    }

    func testResumeUsesStablePageIdentityAndStaysWithinStory() {
        var entry = ReadingListEntry(title: "Story", resumePageKey: "nested/page2.png", lastIndex: 5)
        XCTAssertEqual(ReadingListSupport.resumeIndex(for: entry, pages: pages, bounds: 1..<4), 2)
        entry.resumePageKey = "nested/page5.png"
        XCTAssertEqual(ReadingListSupport.resumeIndex(for: entry, pages: pages, bounds: 1..<4), 1)
        XCTAssertNil(ReadingListSupport.pageIndex(for: "missing.png", in: pages))
        XCTAssertNil(ReadingListSupport.pageIndex(for: "page0.png", in: pages + [URL(fileURLWithPath: "/tmp/other/page0.png")]))
    }

    func testLegacyCollectionDecodesAndReadingOrderRoundTripsWithoutSorting() throws {
        var collection = Collection(name: "Reading order")
        let legacy = try JSONEncoder().encode(collection)
        XCTAssertNil(try JSONDecoder().decode(Collection.self, from: legacy).readingOrder)
        collection.readingOrder = [ReadingListEntry(title: "Z", year: "1993"), ReadingListEntry(title: "A", year: "1994")]
        let decoded = try JSONDecoder().decode(Collection.self, from: JSONEncoder().encode(collection))
        XCTAssertEqual(decoded.readingOrder?.map(\.title), ["Z", "A"])
        XCTAssertEqual(decoded.entryCount, 2)
        collection.readingOrder = [ReadingListEntry(title: "Shared title", series: "Series A"),
                                   ReadingListEntry(title: "Shared title", series: "Series B")]
        let withSeries = try JSONDecoder().decode(Collection.self, from: JSONEncoder().encode(collection))
        XCTAssertEqual(withSeries.readingOrder?.map(\.series), ["Series A", "Series B"])
        XCTAssertNotEqual(withSeries.readingOrder?[0].id, withSeries.readingOrder?[1].id)
    }

    @MainActor
    func testCrossFileNavigationProgressPersistenceAndEscapeReturnsToList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let storeDir = root.appendingPathComponent("collections")
        let model = AppModel()
        defer {
            model.cleanupTempDirs()
            for folder in [first, second] { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: CentralStore.key(for: folder))) }
            try? FileManager.default.removeItem(at: root)
        }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=")!
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<3 { try png.write(to: folder.appendingPathComponent("page\(i).png")) }
        }
        let store = CollectionStore(directory: storeDir)
        let id = store.create(name: "Test order")
        let a = ReadingListEntry(title: "First", comicPath: first.path, chapterKey: "page1.png", endChapterKey: "page2.png")
        let b = ReadingListEntry(title: "Second", comicPath: second.path)
        let pending = ReadingListEntry(title: "Not linked")
        store.setReadingOrder([a, b, pending], in: id)
        let coordinator = ReadingListCoordinator(collections: store, model: model, library: LibraryModel(rootFolders: []))
        let request = try await coordinator.prepare(collectionID: id, entryID: b.id, fromEnd: true)
        let prepared = try XCTUnwrap(request)
        XCTAssertEqual(prepared.start, 2)
        coordinator.leave()
        XCTAssertFalse(coordinator.activate(prepared))
        XCTAssertNil(coordinator.readingListSession)
        let router = AppRouter(collectionStore: store, model: model)
        try await router.openReadingListEntry(collectionID: id, entryID: a.id)
        try await waitForPage(model)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(router.readingListSession?.bounds, 1..<2)
        try await router.openAdjacentReadingListEntry(offset: 1)
        try await waitForPage(model)
        XCTAssertEqual(model.currentComicKey, CentralStore.key(for: second))
        XCTAssertEqual(model.index, 0)
        XCTAssertTrue(try XCTUnwrap(store.collection(id)?.readingOrder?[0]).completed)
        do { try await router.openAdjacentReadingListEntry(offset: 1); XCTFail("Unlinked stories must stop the sequence") }
        catch { XCTAssertEqual(router.readingListSession?.entryID, b.id) }
        model.goTo(index: 1)
        try await waitForPage(model)
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, id)
        XCTAssertNil(router.readingListSession)
        let restored = CollectionStore(directory: storeDir)
        XCTAssertEqual(restored.collection(id)?.readingOrder?[1].lastIndex, 1)
        try await router.openReadingListEntry(collectionID: id, entryID: b.id)
        try await waitForPage(model)
        XCTAssertEqual(model.index, 1)
        try await router.openAdjacentReadingListEntry(offset: -1)
        try await waitForPage(model)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(model.currentComicKey, CentralStore.key(for: first))
    }

    @MainActor private func waitForPage(_ model: AppModel) async throws {
        for _ in 0..<100 {
            if !model.isOpening && !model.isLoadingPage { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Reader did not become ready")
    }
}

final class ReaderNavigationTests: XCTestCase {
    func testPreparedLabelsTrackChapterEditsAndSessionReplacement() {
        var navigation = ReaderNavigation()
        navigation.configure(items: makePages(count: 20), folder: nil)
        for page in [2, 7, 15] {
            _ = navigation.goTo(index: page)
            _ = navigation.toggleChapter()
        }
        XCTAssertTrue(navigation.renameChapter(atIndex: 7, to: "New"))
        XCTAssertEqual(navigation.chapterEntries[1].name, "New")
        XCTAssertEqual(navigation.orderedChapters[1].name, "New")
        XCTAssertTrue(navigation.deleteChapter(atIndex: 2))
        XCTAssertEqual(navigation.chapterIndices, [7, 15])
        XCTAssertEqual(navigation.chapterEntries.last?.ordinal, 2)
        navigation.configure(items: makePages(count: 2), folder: nil)
        XCTAssertTrue(navigation.chapterEntries.isEmpty)
        XCTAssertTrue(navigation.orderedChapters.isEmpty)
    }

    func testChapterBoundaryJumpsStayWithinChapterAndHandleFrontMatter() {
        var navigation = ReaderNavigation()
        navigation.configure(items: makePages(count: 9), folder: nil)
        _ = navigation.goTo(index: 2); _ = navigation.toggleChapter()
        _ = navigation.goTo(index: 5); _ = navigation.toggleChapter()
        _ = navigation.goTo(index: 3)
        XCTAssertTrue(navigation.lastOfChapter())
        XCTAssertEqual(navigation.index, 4)
        XCTAssertTrue(navigation.firstOfChapter())
        XCTAssertEqual(navigation.index, 2)
        _ = navigation.goTo(index: 5)
        XCTAssertTrue(navigation.lastOfChapter())
        XCTAssertEqual(navigation.index, 8)
        _ = navigation.goTo(index: 0)
        XCTAssertTrue(navigation.lastOfChapter())
        XCTAssertEqual(navigation.index, 1)
        XCTAssertTrue(navigation.firstOfChapter())
        XCTAssertEqual(navigation.index, 0)
    }

    func testChapterBoundaryJumpsWithoutMarkersUseComicBoundaries() {
        var navigation = ReaderNavigation()
        navigation.configure(items: makePages(count: 4), folder: nil)
        _ = navigation.goTo(index: 1)
        XCTAssertTrue(navigation.lastOfChapter())
        XCTAssertEqual(navigation.index, 3)
        XCTAssertTrue(navigation.firstOfChapter())
        XCTAssertEqual(navigation.index, 0)
        navigation.configure(items: [], folder: nil)
        XCTAssertFalse(navigation.lastOfChapter())
    }

    @MainActor
    func testPageClipboardContainsPasteableImageWithOriginalPixelDimensions() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 20, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 20))
        let image = try XCTUnwrap(context.makeImage())
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ComicViewerTests." + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(PageClipboard.copy(image, to: pasteboard))
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        let png = try XCTUnwrap(pasteboard.data(forType: .png))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(decoded.pixelsWide, 12)
        XCTAssertEqual(decoded.pixelsHigh, 20)
    }

    func testPrefetchPrioritizesAdjacentPagesAndLooksAheadWithoutWrapping() {
        var navigation = ReaderNavigation()
        let pages = makePages(count: 5)
        navigation.configure(items: pages, folder: nil)
        _ = navigation.goTo(index: 2)
        XCTAssertEqual(navigation.neighbors(), [pages[3], pages[1], pages[4]])
        _ = navigation.goTo(index: 4)
        XCTAssertEqual(navigation.neighbors(), [pages[3]])
    }

    func testChapterOrderingUsesPageOrderAndCustomNames() {
        var navigation = ReaderNavigation()
        let pages = makePages(count: 5)

        navigation.configure(items: pages, folder: nil)

        XCTAssertEqual(navigation.goTo(index: 1), true)
        XCTAssertTrue(navigation.toggleChapter().contains("Chapter 1"))

        XCTAssertEqual(navigation.goTo(index: 4), true)
        XCTAssertTrue(navigation.toggleChapter().contains("Chapter 2"))

        navigation.renameChapter(atIndex: 4, to: "Finale")

        XCTAssertEqual(
            navigation.orderedChapters.map(\.name),
            ["Chapter 1", "Finale"]
        )
        XCTAssertEqual(
            navigation.chapterEntries.map(\.index),
            [1, 4]
        )
    }

    func testLoadStateMapsSavedPageAndChaptersToCurrentItems() {
        var navigation = ReaderNavigation()
        let pages = makePages(count: 3)

        let state = ComicState(
            version: 3,
            chapters: [pages[1].absoluteString],
            chapterNames: [pages[1].absoluteString: "Chapter Two"],
            lastPage: pages[2].absoluteString,
            lastIndex: 2,
            pageCount: 3,
            manualRotate: nil,
            path: nil
        )

        navigation.configure(items: pages, folder: nil)
        navigation.loadState(state)

        XCTAssertEqual(navigation.resumeIndex(), 2)
        XCTAssertEqual(navigation.orderedChapters.first?.name, "Chapter Two")
    }

    func testNavigationBoundariesDoNotMove() {
        var navigation = ReaderNavigation()
        let pages = makePages(count: 2)

        navigation.configure(items: pages, folder: nil)

        XCTAssertFalse(navigation.prev())
        XCTAssertEqual(navigation.index, 0)

        XCTAssertTrue(navigation.last())
        XCTAssertEqual(navigation.index, 1)

        XCTAssertFalse(navigation.next())
        XCTAssertEqual(navigation.index, 1)
    }

    func testChapterIndexTracksMarkerDeletionResetAndReconfiguredPages() {
        var navigation = ReaderNavigation()
        let pages = makePages(count: 5)
        navigation.configure(items: pages, folder: nil)
        _ = navigation.goTo(index: 1)
        _ = navigation.toggleChapter()
        _ = navigation.goTo(index: 3)
        _ = navigation.toggleChapter()
        XCTAssertEqual(navigation.chapterEntries.map(\.index), [1, 3])
        XCTAssertTrue(navigation.deleteChapter(atIndex: 1))
        XCTAssertEqual(navigation.chapterEntries.map(\.index), [3])
        let saved = navigation.makeState(comicKey: nil)
        navigation.loadState(nil)
        XCTAssertTrue(navigation.chapterEntries.isEmpty)
        navigation.loadState(saved)
        XCTAssertEqual(navigation.chapterEntries.map(\.index), [3])
        navigation.configure(items: [pages[3], pages[0]], folder: nil)
        navigation.loadState(saved)
        XCTAssertEqual(navigation.chapterEntries.map(\.index), [0])
        _ = navigation.goTo(index: 0)
        XCTAssertTrue(navigation.isCurrentChapter)
        _ = navigation.toggleChapter()
        XCTAssertTrue(navigation.chapterEntries.isEmpty)
        XCTAssertFalse(navigation.isCurrentChapter)
    }

    private func makePages(count: Int) -> [URL] {
        (1...count).map {
            URL(fileURLWithPath: "/tmp/ComicViewerTests/page\($0).jpg")
        }
    }
}

@MainActor
final class AppNavigationTests: XCTestCase {
    func testReadingReturnsToOriginalCollectionAndConsumesReaderHistoryEntry() {
        let model = AppModel()
        let router = AppRouter(model: model)
        defer { model.cleanupTempDirs() }
        router.showCollections()
        router.selectedCollection = "original"
        router.collectionQuery = "Doctor Strange"
        let comic = Comic(url: URL(fileURLWithPath: "/tmp/navigation-fixture/01.cbz"), series: "Fixture",
            isArchive: true, coverURL: nil, pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        router.openComic(comic, origin: .collections)
        router.selectedCollection = "changed"
        router.collectionQuery = "changed"
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, "original")
        XCTAssertEqual(router.collectionQuery, "Doctor Strange")
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.route, .collections)
        XCTAssertNil(router.selectedCollection)
    }

    func testDownloadedBundleReturnsThroughChooserToOriginalBrowseContext() throws {
        let model = AppModel()
        let router = AppRouter(model: model)
        defer { model.cleanupTempDirs() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        router.route = .browse
        router.openDownloadedURL(folder, title: "Two comics", origin: .browse)
        let bundle = try XCTUnwrap(router.downloadBundle)
        XCTAssertEqual(router.route, .browse)
        let comic = Comic(url: folder.appendingPathComponent("02.cbz"), series: "Fixture",
            isArchive: true, coverURL: nil, pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        router.openDownloadedChoice(comic, in: bundle)
        XCTAssertEqual(router.route, .reader)
        XCTAssertNil(router.downloadBundle)
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .browse)
        XCTAssertEqual(router.downloadBundle?.id, bundle.id)
        XCTAssertEqual(router.downloadBundle?.selectedID, comic.id)
        XCTAssertTrue(router.escapeBack())
        XCTAssertNil(router.downloadBundle)
        XCTAssertEqual(router.route, .browse)
        router.openDownloadedChoice(comic, in: bundle, reopenChooser: false)
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .browse)
        XCTAssertNil(router.downloadBundle)
        router.openDownloadedURL(folder, title: "Two comics", origin: .browse)
        XCTAssertTrue(router.goBack())
        XCTAssertNil(router.downloadBundle)
        XCTAssertEqual(router.route, .browse)
    }

    func testBrowseParentRestoresSearchWindowAnchorAndLastOpenedComic() throws {
        let suite = "ComicViewer.BrowseReturn." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let browse = BrowseState(defaults: defaults)
        browse.selectedSourceKey = "fixture"
        browse.searchText = "Strange"
        browse.activeQuery = "Strange"
        browse.windowStart = 400
        browse.windowCount = 800
        browse.anchorID = "top-visible"
        browse.lastOpenedID = "clicked-comic"
        browse.push(RemoteCatalog(name: "Details", sourceURL: URL(string: "https://fixture.example/book")!, comics: [], childCatalogs: []))
        XCTAssertNil(browse.lastOpenedID)
        _ = browse.pop()
        XCTAssertEqual(browse.searchText, "Strange")
        XCTAssertEqual(browse.activeQuery, "Strange")
        XCTAssertEqual(browse.windowStart, 400)
        XCTAssertEqual(browse.windowCount, 800)
        XCTAssertEqual(browse.anchorID, "top-visible")
        XCTAssertEqual(browse.lastOpenedID, "clicked-comic")
    }

    func testReaderBackVisitsChaptersBeforeSeries() {
        let router = AppRouter()
        let series = URL(fileURLWithPath: "/tmp/navigation-series")
        let comic = Comic(url: series.appendingPathComponent("issue.cbz"), series: "Series",
                          isArchive: true, coverURL: nil, pageCount: 20, progress: nil,
                          chapterCount: 2, metaTitle: nil, tooltip: nil)
        router.selectedComic = comic
        router.readerOrigin = .library(path: [series])
        router.route = .reader
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .library)
        XCTAssertEqual(router.selectedComic?.url, comic.url)
        XCTAssertEqual(router.path, [series])
        XCTAssertTrue(router.escapeBack())
        XCTAssertNil(router.selectedComic)
        XCTAssertEqual(router.path, [series])
        XCTAssertTrue(router.escapeBack())
        XCTAssertTrue(router.path.isEmpty)
    }

    func testReaderWithoutChaptersReturnsDirectlyToSeries() {
        let router = AppRouter()
        let series = URL(fileURLWithPath: "/tmp/navigation-series")
        router.readerOrigin = .library(path: [series])
        router.route = .reader
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .library)
        XCTAssertNil(router.selectedComic)
        XCTAssertEqual(router.path, [series])
    }

    func testHomeAlwaysReturnsToDashboard() {
        let router = AppRouter()
        router.path = [URL(fileURLWithPath: "/tmp/series")]
        router.route = .local
        router.showHome()
        XCTAssertEqual(router.route, .library)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertNil(router.selectedComic)
    }

    func testReaderReturnsToSearchResults() {
        let router = AppRouter()
        router.route = .reader
        router.readerOrigin = .onlineSearch
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .onlineSearch)
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .browse)
    }

    func testOnlineBackPopsOneCatalogAndReturnsToSearch() {
        let router = AppRouter()
        let browse = BrowseState.shared
        let previous = browse.stack
        let previousReturn = browse.returnToSearch
        defer { browse.stack = previous; browse.returnToSearch = previousReturn }
        let root = RemoteCatalog(name: "Parent", sourceURL: URL(string: "https://example.org/parent")!, comics: [], childCatalogs: [])
        let child = RemoteCatalog(name: "Child", sourceURL: URL(string: "https://example.org/child")!, comics: [], childCatalogs: [])
        browse.beginExternal(root, returningTo: .onlineSearch)
        browse.push(child)
        router.route = .browse
        router.escapeBack()
        XCTAssertEqual(browse.stack.count, 1)
        XCTAssertEqual(router.route, .browse)
        router.escapeBack()
        XCTAssertTrue(browse.stack.isEmpty)
        XCTAssertEqual(router.route, .onlineSearch)
        XCTAssertFalse(browse.returnToSearch)
    }
}

@MainActor
final class NavigationLayoutTests: XCTestCase {
    func testGridRestoresExactOffsetWithoutJumpingToEstimatedAnchor() async throws {
        struct Entry: Identifiable { let id: String }
        let key = "restore-fixture-" + UUID().uuidString
        let positionKey = "catalog:" + key
        VerticalScrollPositionMemory.offsets[positionKey] = 240
        let grid = WindowedCoverGrid(items: (0..<200).map { Entry(id: "item-\($0)") }, letters: [],
            windowStart: .constant(0), windowCount: .constant(200), resetKey: key, showRail: false,
            restoreID: "item-170", header: { EmptyView() }, leading: { EmptyView() }) { entry in
                Text(entry.id).frame(maxWidth: .infinity).frame(height: 230)
            }
        let host = NSHostingView(rootView: grid)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.contentView = nil
            VerticalScrollPositionMemory.offsets[positionKey] = nil
            VerticalScrollPositionMemory.persist()
        }
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(800))
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { scrollView(in: $0) }.first
        }
        let scroll = try XCTUnwrap(scrollView(in: host))
        XCTAssertEqual(scroll.contentView.bounds.minY, 240, accuracy: 2)
    }

    func testSidebarKeepsSearchCenteredInContentWhenExpandedOrCollapsed() async throws {
        let suite = "ComicViewer-sidebar-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (width, expanded) in [(640.0, true), (1200.0, true), (1200.0, false)] {
            defaults.set(expanded, forKey: "navigation.sidebarExpanded")
            var searchFrame = CGRect.zero
            let content = AppNavigationShell {
                VStack(spacing: 0) {
                    SectionToolbar {
                        Text("A long catalog name that should truncate before the search field")
                    } search: {
                        NavigationSearchField(prompt: "Search this catalog", text: .constant(""))
                            .background(GeometryReader { geometry in
                                Color.clear
                                    .onAppear { searchFrame = geometry.frame(in: .named("shell")) }
                                    .onChange(of: geometry.size) { _, _ in searchFrame = geometry.frame(in: .named("shell")) }
                            })
                    } actions: {
                        HStack { Image(systemName: "line.3.horizontal.decrease.circle"); Image(systemName: "arrow.clockwise") }
                    }
                    Spacer()
                }.background(Color.black)
            }
            .defaultAppStorage(defaults)
            .environment(AppRouter())
            .appEnvironment(.shared)
            .environment(\.colorScheme, .dark)
            .frame(width: width, height: 500)
            .coordinateSpace(name: "shell")
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            for _ in 0..<20 {
                if searchFrame.width > 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: "/tmp/comic-sidebar-\(Int(width))-\(expanded).png"))
                }
            }
            try await Task.sleep(for: .milliseconds(100))
            let sidebarWidth = width >= 900 && expanded ? 220.0 : 56.0
            XCTAssertGreaterThan(searchFrame.width, 0)
            XCTAssertEqual(searchFrame.midX, sidebarWidth + (width - sidebarWidth) / 2, accuracy: 1)
            window.orderOut(nil)
        }
    }
}

@MainActor
final class NavigationMemoryTests: XCTestCase {
    func testHomeShelfHasIndependentSearchAndRestoresHome() {
        let router = AppRouter(model: AppModel())
        router.showHome()
        router.collectionQuery = "saved collection search"
        router.showShelf(.recentlyAdded)
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedSmartCollection, "recentlyAdded")
        XCTAssertEqual(router.collectionQuery, "")
        router.collectionQuery = "new"
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.route, .library)
        router.goForward()
        XCTAssertEqual(router.selectedSmartCollection, "recentlyAdded")
        XCTAssertEqual(router.collectionQuery, "new")
        router.showCollections()
        XCTAssertNil(router.selectedSmartCollection)
        XCTAssertEqual(router.collectionQuery, "saved collection search")
    }

    func testAncestorNavigationAndRootKeepHistory() {
        let router = AppRouter(model: AppModel())
        router.showLocalRoot()
        let parent = URL(fileURLWithPath: "/tmp/library")
        let child = parent.appendingPathComponent("series")
        router.path = [parent, child]
        router.navigateToAncestor(0)
        XCTAssertEqual(router.path, [parent])
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.path, [parent, child])
        router.showLocalRoot()
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.path, [parent, child])
    }

    func testCollectionsReturnIsNotOverriddenByChapterAvailability() {
        let router = AppRouter(model: AppModel())
        router.selectedCollection = "favorites"
        router.collectionQuery = "story"
        router.readerOrigin = .collections
        router.route = .reader
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, "favorites")
        XCTAssertEqual(router.collectionQuery, "story")
        router.showLocal()
        router.showCollections()
        XCTAssertEqual(router.selectedCollection, "favorites")
    }

    func testLibraryLocationSurvivesSectionSwitchesAndHistory() {
        let router = AppRouter(model: AppModel())
        router.showLocal()
        let folder = URL(fileURLWithPath: "/tmp/Library/Series")
        router.path = [folder]
        router.localQuery = "Batman"
        router.showCollections()
        XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.route, .local)
        XCTAssertEqual(router.path, [folder])
        router.goForward()
        XCTAssertEqual(router.route, .collections)
        router.showHome()
        router.showLocal()
        XCTAssertEqual(router.path, [folder])
        XCTAssertEqual(router.localQuery, "Batman")
    }

    func testLastSectionAndLocalLocationPersistAcrossRouterInstances() {
        let suite = "ComicViewer.NavigationTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let router = AppRouter(model: AppModel(), defaults: defaults)
        router.showLocal()
        let folder = URL(fileURLWithPath: "/tmp/remembered-folder")
        router.path = [folder]
        router.localQuery = "Issue"
        router.showCollections()
        router.selectedCollection = "remembered-collection"
        let restored = AppRouter(model: AppModel(), defaults: defaults)
        XCTAssertEqual(restored.route, .collections)
        XCTAssertEqual(restored.selectedCollection, "remembered-collection")
        restored.showLocal()
        XCTAssertEqual(restored.path, [folder])
        XCTAssertEqual(restored.localQuery, "Issue")
    }
}

@MainActor
final class ReaderOriginContinuationTests: XCTestCase {
    func testAdjacentIssuesKeepTheCollectionOrigin() {
        let model = AppModel()
        defer { model.cleanupTempDirs() }
        let router = AppRouter(model: model)
        router.route = .reader
        router.readerOrigin = .collections
        router.selectedCollection = "favorites"
        router.openAdjacentIssue(ReadingListSupport.comic(at: "/tmp/navigation-missing.cbz"), startIndex: 0)
        XCTAssertEqual(router.readerOrigin, .collections)
        XCTAssertTrue(router.escapeBack())
        XCTAssertEqual(router.route, .collections)
        XCTAssertEqual(router.selectedCollection, "favorites")
    }
}

@MainActor
final class InjectedLibraryOpeningTests: XCTestCase {
    func testReadingListPathResolutionUsesSuppliedLibraryInstance() {
        let url = URL(fileURLWithPath: "/tmp/injected-library-opening/issue.cbz")
        let expected = Comic(url: url, series: "Injected Series", isArchive: true, coverURL: nil,
                             pageCount: 24, progress: ComicProgress(page: 7, count: 24),
                             chapterCount: 2, metaTitle: "Injected metadata", tooltip: "Injected library fixture")
        let isolatedLibrary = LibraryModel(rootFolders: [], initialComics: [expected])

        let resolved = ReadingListSupport.comic(at: url.path, library: isolatedLibrary)

        XCTAssertEqual(resolved, expected)
        XCTAssertEqual(resolved.tooltip, "Injected library fixture")
    }
}

final class ReaderNumberInputTests: XCTestCase {
    func testOneThenZeroFormsTenAndExtendsDeadline() {
        var input = ReaderNumberInput()
        input.append(1, at: 10)
        XCTAssertEqual(input.number, 1)
        XCTAssertEqual(input.deadline, 11)
        input.append(0, at: 10.8)
        XCTAssertEqual(input.digits, "10")
        XCTAssertEqual(input.number, 10)
        XCTAssertEqual(input.deadline!, 11.8, accuracy: 0.001)
    }

    func testEachDigitProvidesAnImmediateDestinationWithinOneSecondWindow() {
        var input = ReaderNumberInput()
        input.append(1, at: 10)
        XCTAssertEqual(input.number, 1)
        input.append(2, at: 10.9)
        XCTAssertEqual(input.number, 12)
        input.append(3, at: 11.8)
        XCTAssertEqual(input.number, 123)
        input.append(4, at: 12.8)
        XCTAssertEqual(input.number, 4, "The next number starts fresh at the deadline")
    }

    func testMissingCombinedNumberFallsBackToLatestDigitAndResetsPrefix() {
        var input = ReaderNumberInput()
        input.append(1, at: 0)
        XCTAssertEqual(input.resolve(maximum: 3), 1)
        input.append(2, at: 0.2)
        XCTAssertEqual(input.resolve(maximum: 3), 2)
        XCTAssertEqual(input.digits, "2")
        XCTAssertEqual(input.deadline, 1.2)
        input.append(1, at: 0.4)
        XCTAssertEqual(input.resolve(maximum: 30), 21)
        input.cancel()
        input.append(1, at: 1)
        input.append(2, at: 1.1)
        XCTAssertEqual(input.resolve(maximum: 12), 12, "An available combined number still wins")
        input.append(0, at: 1.2)
        XCTAssertNil(input.resolve(maximum: 12), "No chapter zero is invented")
    }

    func testLaterInputStartsANewNumberAndSupportsThreeDigits() {
        var input = ReaderNumberInput()
        input.append(1, at: 0)
        input.append(2, at: 2.1)
        XCTAssertEqual(input.number, 2)
        input.append(3, at: 2.2)
        input.append(4, at: 2.3)
        XCTAssertEqual(input.number, 234)
    }

    func testZeroInvalidInputOverflowEditingAndCancellation() {
        var input = ReaderNumberInput()
        input.append(0, at: 0)
        XCTAssertNil(input.number)
        input.append(1, at: 0.1)
        XCTAssertEqual(input.number, 1)
        input.append(10, at: 0.2)
        XCTAssertEqual(input.digits, "01")
        input.removeLast(at: 0.3)
        XCTAssertEqual(input.digits, "0")
        input.cancel()
        XCTAssertNil(input.number)
        XCTAssertNil(input.deadline)
        for _ in 0..<100 { input.append(9, at: 1) }
        XCTAssertNil(input.number)
        input.cancel()
        input.append(7, at: 2)
        input.removeLast(at: 2.1)
        XCTAssertEqual(input.digits, "")
        XCTAssertNil(input.deadline)
    }

    func testNumbersResolveToChapterOrderAndInvalidNumbersKeepPosition() {
        var navigation = ReaderNavigation()
        let pages = (0..<24).map { URL(fileURLWithPath: "/tmp/numbered-chapter-\($0).jpg") }
        navigation.configure(items: pages, folder: nil)
        navigation.loadState(ComicState(chapters: stride(from: 0, to: 20, by: 2).reversed().map { pages[$0].absoluteString }))
        XCTAssertTrue(navigation.jumpToChapter(orderedIndex: 9))
        XCTAssertEqual(navigation.index, 18)
        XCTAssertTrue(navigation.jumpToChapter(orderedIndex: 0))
        XCTAssertEqual(navigation.index, 0)
        XCTAssertFalse(navigation.jumpToChapter(orderedIndex: 10))
        XCTAssertEqual(navigation.index, 0)
    }
}

final class NumberedIssueNavigatorTests: XCTestCase {
    private func fixture() throws -> (root: URL, issues: [URL]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let issues = ["Issue 1", "Issue 2", "Issue 10"].map { root.appendingPathComponent($0) }
        for issue in issues {
            try FileManager.default.createDirectory(at: issue, withIntermediateDirectories: true)
            try Data([0]).write(to: issue.appendingPathComponent("page.png"))
        }
        return (root, issues)
    }

    func testNaturalFolderOrderRangeAndImmediateSiblings() async throws {
        let (root, issues) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Other series/Nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data([0]).write(to: nested.appendingPathComponent("page.png"))
        let navigator = NumberedIssueNavigator()
        let second = try await navigator.target(number: 2, current: issues[0])
        XCTAssertEqual(second, issues[1].standardizedFileURL)
        let first = try await navigator.target(number: 1, current: issues[2])
        XCTAssertEqual(first, issues[0].standardizedFileURL)
        for number in [0, 4] {
            do { _ = try await navigator.target(number: number, current: issues[0]); XCTFail("Invalid issue number accepted") }
            catch NumberedIssueNavigator.Failure.outsideRange(let count) { XCTAssertEqual(count, 3) }
        }
    }

    func testLibraryRootStandaloneIssuesAreBlockedButSeriesSubfoldersStillWork() async throws {
        let (root, issues) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let navigator = NumberedIssueNavigator()
        do {
            _ = try await navigator.target(number: 2, current: issues[0], libraryRoots: [root])
            XCTFail("Standalone comics in a library root must not be linked")
        } catch NumberedIssueNavigator.Failure.standaloneFolder { }
        let seriesTarget = try await navigator.target(number: 2, current: issues[0], libraryRoots: [root.deletingLastPathComponent()])
        XCTAssertEqual(seriesTarget, issues[1].standardizedFileURL)
        do {
            _ = try await navigator.target(number: 2, current: root.appendingPathComponent("Comics/unrelated.cbz"))
            XCTFail("The shared Comics container must not be inspected as a series")
        } catch NumberedIssueNavigator.Failure.standaloneFolder { }
    }

    func testAnySiblingWithManualChaptersDisablesFileNumbersEvenAfterWarmCheck() async throws {
        let (root, issues) = try fixture()
        let stateURL = CentralStore.stateURL(for: CentralStore.key(for: issues[2]))
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: stateURL) }
        let navigator = NumberedIssueNavigator()
        _ = try await navigator.target(number: 2, current: issues[0])
        try JSONEncoder().encode(ComicState(chapters: ["page.png"])).write(to: stateURL, options: .atomic)
        do { _ = try await navigator.target(number: 2, current: issues[0]); XCTFail("Manual chapter ignored") }
        catch NumberedIssueNavigator.Failure.containsChapters { }
    }

    func testAnySiblingWithComicInfoChaptersDisablesFileNumbers() async throws {
        let (root, issues) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let xml = #"<ComicInfo><Pages><Page Image="0" Bookmark="Story" /></Pages></ComicInfo>"#
        try Data(xml.utf8).write(to: issues[2].appendingPathComponent("ComicInfo.xml"))
        do { _ = try await NumberedIssueNavigator().target(number: 2, current: issues[0]); XCTFail("Embedded chapter ignored") }
        catch NumberedIssueNavigator.Failure.containsChapters { }
    }

    func testArchiveMetadataInspectionAndSidecarInvalidation() async throws {
        guard ArchiveExtractor.sevenz != nil else { throw XCTSkip("Archive inspection requires 7-Zip") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("input")
        let series = root.appendingPathComponent("series")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: series, withIntermediateDirectories: true)
        try Data([0]).write(to: input.appendingPathComponent("page.png"))
        let archives = ["Issue 1.cbz", "Issue 2.cbz", "Issue 10.cbz"].map { series.appendingPathComponent($0) }
        for archive in archives {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", input.path, archive.path]
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        let navigator = NumberedIssueNavigator()
        let second = try await navigator.target(number: 2, current: archives[0])
        XCTAssertEqual(second, archives[1].standardizedFileURL)
        let xml = #"<ComicInfo><Pages><Page Image="0" Bookmark="Story" /></Pages></ComicInfo>"#
        let sidecar = ComicInfo.sidecarURL(forArchive: archives[2])
        try Data(xml.utf8).write(to: sidecar)
        do { _ = try await navigator.target(number: 2, current: archives[0]); XCTFail("New sidecar chapter ignored") }
        catch NumberedIssueNavigator.Failure.containsChapters { }
        try FileManager.default.removeItem(at: sidecar)
        _ = try await navigator.target(number: 2, current: archives[0])
        // A fresh archive with embedded chapters must also block folder-wide issue numbering.
        try Data(xml.utf8).write(to: input.appendingPathComponent("ComicInfo.xml"))
        try FileManager.default.removeItem(at: archives[2])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", input.path, archives[2].path]
        try process.run(); process.waitUntilExit()
        do { _ = try await navigator.target(number: 2, current: archives[0]); XCTFail("New archive chapter ignored") }
        catch NumberedIssueNavigator.Failure.containsChapters { }
    }

    func testCancelledInspectionDoesNotReturnATarget() async throws {
        let (root, issues) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { () throws -> URL in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NumberedIssueNavigator().target(number: 2, current: issues[0])
        }
        do { _ = try await task.value; XCTFail("Cancelled inspection returned a target") }
        catch is CancellationError { }
    }
}

@MainActor
final class ReaderNumberShortcutUITests: XCTestCase {
    private enum UIWaitFailure: Error { case timeout }
    private func waitUntil(_ label: String = "Reader UI", _ condition: () -> Bool) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("\(label) timed out (active: \(NSApp.isActive), key window: \(NSApp.keyWindow?.title ?? "none"))")
        throw UIWaitFailure.timeout
    }

    private func focus(_ window: NSWindow) async throws {
        for _ in 0..<40 {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if NSApp.isActive && NSApp.keyWindow === window { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw XCTSkip("Interactive key-event checks require a foreground macOS session")
    }

    private func send(_ text: String, code: UInt16, to window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        NSApp.postEvent(event, atStart: false)
    }

    private func pages(in folder: URL, count: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 6, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        for i in 0..<count { try png.write(to: folder.appendingPathComponent(String(format: "%02d.png", i))) }
    }

    private func window(model: AppModel, router: AppRouter) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Numbered navigation test"
        window.contentView = NSHostingView(rootView: ContentView().environment(model).environment(router)
            .environment(LibraryModel(rootFolders: []))
            .appEnvironment(.shared))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        return window
    }

    func testImmediateChaptersLetterShortcutsAndEscapeClearsPrefix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try pages(in: root, count: 26)
        let stateURL = CentralStore.stateURL(for: CentralStore.key(for: root))
        try JSONEncoder().encode(ComicState(chapters: stride(from: 0, to: 24, by: 2).map { String(format: "%02d.png", $0) })).write(to: stateURL)
        let model = AppModel()
        let router = AppRouter(model: model)
        router.route = .reader
        model.open(urls: [root], startIndex: 8)
        let window = window(model: model, router: router)
        defer {
            window.contentView = nil; window.close(); model.cleanupTempDirs()
            try? FileManager.default.removeItem(at: stateURL)
            try? FileManager.default.removeItem(at: root)
        }
        try await focus(window)
        try await waitUntil("Chapter fixture ready") { model.current != nil && model.chapterEntries.count == 12 }
        try await Task.sleep(for: .milliseconds(150))
        try send("1", code: 18, to: window)
        try await waitUntil("Immediate chapter 1") { model.index == 0 }
        try await Task.sleep(for: .milliseconds(350))
        try send("2", code: 19, to: window)
        try await waitUntil("Combined chapter 12") { model.index == 22 }
        // Enter ends the prefix; keypad 2 immediately chooses a fresh chapter 2.
        try send("\r", code: 36, to: window)
        try send("2", code: 84, to: window)
        try await waitUntil("Immediate keypad chapter 2") { model.index == 2 }
        try send("\r", code: 36, to: window)
        try send("1", code: 18, to: window)
        try await waitUntil("Chapter 1 before fallback") { model.index == 0 }
        try send("3", code: 20, to: window)
        try await waitUntil("Missing chapter 13 falls back to 3") { model.index == 4 }
        try send("p", code: 35, to: window)
        try await waitUntil("Last page") { model.index == 25 }
        try send("q", code: 12, to: window)
        try await waitUntil("Chapter start") { model.index == 22 }
        try send("w", code: 13, to: window)
        try await waitUntil("Chapter end") { model.index == 25 }
        try send("o", code: 31, to: window)
        try await waitUntil("First page") { model.index == 0 }
        try send("3", code: 20, to: window)
        try await waitUntil("Immediate chapter 3") { model.index == 4 }
        try send("\u{1b}", code: 53, to: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.index, 4)
        XCTAssertEqual(router.route, .reader, "Escape cancels the number before leaving the reader")
    }

    func testImmediateIssueJumpKeepsPrefixAcrossOpeningAndKeepsOrigin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let issues = (1...12).map { root.appendingPathComponent("Issue \($0)") }
        for issue in issues { try pages(in: issue, count: 3) }
        let model = AppModel()
        let router = AppRouter(model: model)
        router.route = .reader; router.readerOrigin = .collections
        router.selectedCollection = "fixture"
        model.open(urls: [issues[2]])
        let window = window(model: model, router: router)
        defer {
            window.contentView = nil; window.close(); model.cleanupTempDirs()
            for issue in issues { try? FileManager.default.removeItem(at: CentralStore.stateURL(for: CentralStore.key(for: issue))) }
            try? FileManager.default.removeItem(at: root)
        }
        try await focus(window)
        try await waitUntil("Issue fixture ready") { model.current != nil }
        try await Task.sleep(for: .milliseconds(150))
        try send("1", code: 18, to: window)
        try await waitUntil("Immediate issue 1") { model.currentComicKey == CentralStore.key(for: issues[0]) && !model.isOpening }
        try send("2", code: 19, to: window)
        try await waitUntil("Combined issue 12") { model.currentComicKey == CentralStore.key(for: issues[11]) && !model.isOpening }
        XCTAssertEqual(model.index, 0)
        XCTAssertEqual(router.readerOrigin, .collections)
        XCTAssertEqual(router.selectedCollection, "fixture")
        try send("\r", code: 36, to: window)
        try send("1", code: 18, to: window)
        try await waitUntil("Issue 1 before fallback") { model.currentComicKey == CentralStore.key(for: issues[0]) && !model.isOpening }
        try send("3", code: 20, to: window)
        try await waitUntil("Missing issue 13 falls back to 3") { model.currentComicKey == CentralStore.key(for: issues[2]) && !model.isOpening }
        try await Task.sleep(for: .milliseconds(1100))
        try send("2", code: 84, to: window)
        try await waitUntil("Expired prefix starts issue 2") { model.currentComicKey == CentralStore.key(for: issues[1]) && !model.isOpening }
    }

}


final class StandaloneComicNavigationTests: XCTestCase {
    func testCommonContainersDoNotBecomeSeries() {
        let root = URL(fileURLWithPath: "/library")
        XCTAssertFalse(LibraryIssueNavigation.isSeriesFolder(root, roots: [root]))
        XCTAssertFalse(LibraryIssueNavigation.isSeriesFolder(root.appendingPathComponent("Comics"), roots: [root]))
        XCTAssertFalse(LibraryIssueNavigation.isSeriesFolder(root.appendingPathComponent("COMICS"), roots: []))
        XCTAssertTrue(LibraryIssueNavigation.isSeriesFolder(root.appendingPathComponent("Batman"), roots: [root]))
        XCTAssertTrue(LibraryIssueNavigation.isSeriesFolder(root.appendingPathComponent("Comics/Batman"), roots: [root]))
    }

}


final class ComicCreditsTests: XCTestCase {
    func testDetailsKeepDistinctCreatorRolesAndAdditionalMetadata() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let xml = "<ComicInfo><Writer>Writer</Writer><Penciller>Penciller</Penciller><Inker>Inker</Inker><Colorist>Colorist</Colorist><Letterer>Letterer</Letterer><Editor>Editor</Editor><LanguageISO>en</LanguageISO><Teams>Team</Teams></ComicInfo>"
        try Data(xml.utf8).write(to: folder.appendingPathComponent("ComicInfo.xml"))
        let info = try XCTUnwrap(ComicInfo.load(fromFolder: folder))
        let rows = Dictionary(uniqueKeysWithValues: info.metadataRows.map { ($0.key, $0.value) })
        XCTAssertEqual(rows["Pencils"], "Penciller"); XCTAssertEqual(rows["Inks"], "Inker")
        XCTAssertEqual(rows["Colors"], "Colorist"); XCTAssertEqual(rows["Letters"], "Letterer")
        XCTAssertEqual(rows["Editor"], "Editor"); XCTAssertEqual(rows["Language"], "en")
        XCTAssertEqual(rows["Teams"], "Team")
    }
}

final class NavigationSessionTests: XCTestCase {
    private final class CountingDefaults: UserDefaults, @unchecked Sendable {
        var snapshots = 0
        override func set(_ value: Any?, forKey key: String) {
            if key == "navigation.lastView" { snapshots += 1 }
            super.set(value, forKey: key)
        }
    }

    @MainActor
    func testSectionChangesPersistOneCompleteSnapshot() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(CountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let router = AppRouter(defaults: defaults)
        router.showLocalRoot()
        router.path = [URL(fileURLWithPath: "/tmp/example")]
        defaults.snapshots = 0
        router.showHome()
        XCTAssertEqual(defaults.snapshots, 1)
        let saved = try XCTUnwrap(NavigationArchive.load(from: defaults))
        XCTAssertEqual(saved.current.route, .library)
        XCTAssertTrue(saved.current.path.isEmpty)
        XCTAssertEqual(saved.local?.path.last?.lastPathComponent, "example")
        router.showLocal()
        XCTAssertEqual(defaults.snapshots, 2)
        XCTAssertEqual(router.path.last?.lastPathComponent, "example")
    }

    private func screen(_ index: Int) -> NavigationSnapshot {
        NavigationSnapshot(route: .local, path: [], comic: nil, comicOrigin: .home,
                           collection: nil, smartCollection: nil, localQuery: String(index), collectionQuery: "")
    }

    func testHistoryBoundsAndBranching() {
        var history = NavigationHistory()
        for index in 0...50 { history.record(screen(index)) }
        history.record(screen(50))
        XCTAssertEqual(history.back.count, 50)
        XCTAssertEqual(history.back.first, screen(1))
        XCTAssertEqual(history.goBack(from: screen(51)), screen(50))
        XCTAssertEqual(history.goForward(from: screen(50)), screen(51))
        XCTAssertEqual(history.goBack(from: screen(51)), screen(50))
        history.record(screen(50))
        XCTAssertTrue(history.forward.isEmpty)
    }

    func testLegacySnapshotAndArchiveRoundTrip() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(screen(2)), forKey: "navigation.lastView")
        let legacy = try XCTUnwrap(NavigationArchive.load(from: defaults))
        XCTAssertEqual(legacy.current, screen(2))
        XCTAssertTrue(legacy.back.isEmpty)
        XCTAssertTrue(legacy.forward.isEmpty)
        NavigationArchive(current: legacy.current, local: screen(0), back: [screen(1)],
                          forward: [screen(3)]).save(to: defaults)
        let saved = try XCTUnwrap(NavigationArchive.load(from: defaults))
        XCTAssertEqual(saved.current, screen(2))
        XCTAssertEqual(saved.local, screen(0))
        XCTAssertEqual(saved.back, [screen(1)])
        XCTAssertEqual(saved.forward, [screen(3)])
    }
}
