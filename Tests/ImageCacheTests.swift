import XCTest
import CoreGraphics
import ImageIO
import SwiftUI
import Swifter

@testable import ComicViewer

final class ImageCacheTests: XCTestCase {
    @MainActor
    func testFullPageSuppressesPendingPreviewAndLateCallbacks() async throws {
        let gate = PreviewGate(start: ReaderPerformance.now())
        gate.offer { XCTFail("Should not flash before full quality"); return true }
        gate.finish()
        gate.offer { XCTFail("Stale preview"); return true }
        try await Task.sleep(for: .milliseconds(75))
        XCTAssertFalse(gate.shown)
    }

    @MainActor
    func testSlowPageGetsOnePreviewAndRapidTurnSkipsTimer() async throws {
        let gate = PreviewGate(start: ReaderPerformance.now())
        let shown = expectation(description: "Slow display")
        gate.offer { shown.fulfill(); return true }
        gate.offer { XCTFail("Duplicate preview"); return true }
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertTrue(gate.shown)
        gate.finish()
        let rapid = PreviewGate(start: ReaderPerformance.now(), rapid: true)
        rapid.offer { true }
        XCTAssertTrue(rapid.shown)
        rapid.finish()
    }

    func testComparisonBalancesSpeedGroupsAndSeparatesQualityTimes() {
        var comparison = PreviewComparison()
        let a = comparison.allowPreview(rapid: false)
        let b = comparison.allowPreview(rapid: true)
        XCTAssertNotEqual(comparison.allowPreview(rapid: true), b)
        XCTAssertNotEqual(comparison.allowPreview(rapid: false), a)
        var metrics = OnlinePageMetrics()
        metrics.recordVisible(55)
        metrics.arms[0].first(55, preview: true)
        metrics.recordFull(130, arm: 0, hadPreview: true)
        metrics.recordFull(30, arm: 1, hadPreview: false)
        XCTAssertEqual(metrics.visible, 2)
        XCTAssertEqual(metrics.visibleMS, 85)
        XCTAssertEqual(metrics.fullMS, 160)
        XCTAssertEqual(metrics.arms[0].visibleMS, 55)
        XCTAssertEqual(metrics.arms[0].fullMS, 130)
        XCTAssertEqual(metrics.arms[1].under50, 1)
        XCTAssertEqual(metrics.arms[1].previews, 0)
        XCTAssertEqual(metrics.arms[0].values.count, PageArmMetrics.columns.count)
        var speed = PageReadAhead()
        speed.turn(at: 100)
        XCTAssertFalse(speed.rapid)
        speed.turn(at: 300_000_100)
        XCTAssertTrue(speed.rapid)
        speed.turn(at: 650_000_100)
        XCTAssertFalse(speed.rapid)
    }

    func testPaceExpandsWindowAndReturnsToNormalAfterPause() {
        var pace = PageReadAhead()
        pace.turn(at: 1)
        XCTAssertEqual(pace.depth, 12)
        XCTAssertEqual(pace.concurrency, 2)
        pace.turn(at: 400_000_000)
        pace.turn(at: 800_000_000)
        XCTAssertEqual(pace.depth, 15)
        XCTAssertEqual(pace.concurrency, 4)
        pace.turn(at: 3_000_000_000)
        XCTAssertEqual(pace.concurrency, 2)
        var nav = ReaderNavigation()
        let urls = (0..<49).map { URL(string: "https://fixture.invalid/\($0)")! }
        nav.configure(items: urls, folder: nil)
        XCTAssertEqual(nav.remoteNeighbors(ahead: 12, includeTail: true).count, 12)
        nav.configure(items: Array(urls.prefix(34)), folder: nil)
        XCTAssertEqual(nav.remoteNeighbors(ahead: 12, includeTail: true), Array(urls[1..<34]))
    }

    func testCompressedBufferEvictionAndClose() async {
        let buffer = OnlinePageBuffer(limit: 6)
        let payload = Data([1,2,3])
        await buffer.save(payload, key: "one")
        await buffer.save(payload, key: "two")
        let first = await buffer.read("one")
        XCTAssertEqual(first, payload)
        await buffer.save(payload, key: "three")
        let victim = await buffer.read("two")
        let cost = await buffer.bytes
        XCTAssertNil(victim)
        XCTAssertEqual(cost, 6)
        await buffer.close()
        let stale = await buffer.read("one")
        let accepted = await buffer.save(payload, key: "late")
        let remaining = await buffer.bytes
        XCTAssertNil(stale)
        XCTAssertFalse(accepted)
        XCTAssertEqual(remaining, 0)
    }

    func testVisibleLatencyBuckets() {
        var metrics = OnlinePageMetrics()
        for ms in [10.0, 49.9, 50, 500, 2430] { metrics.recordVisible(ms) }
        XCTAssertEqual(metrics.visible, 5)
        XCTAssertEqual(metrics.under50, 2)
        XCTAssertEqual(metrics.over500, 2)
        XCTAssertEqual(metrics.slowest, 2430)
    }

    func testReadingWindowFollowsPageTurns() {
        let urls = (0..<12).map { URL(string: "https://fixture.invalid/\($0)")! }
        var navigation = ReaderNavigation()
        navigation.configure(items: urls, folder: nil)
        navigation.goTo(index: 6)
        XCTAssertEqual(navigation.remoteNeighbors(), [7,8,9,10,11,5].map { urls[$0] })
        navigation.prev()
        XCTAssertEqual(navigation.remoteNeighbors(), [4,3,2,1,0,6].map { urls[$0] })
    }

    @MainActor
    func testPreparedNonProgressivePageDisplaysEarlyWithoutFetchingAgain() async throws {
        actor Counter {
            var calls = 0
            func increment() { calls += 1 }
        }
        let counter = Counter()
        let png = try makeImage(named: "lookahead", width: 1000, height: 1500)
        defer { try? FileManager.default.removeItem(at: png) }
        let bytes = try Data(contentsOf: png)
        let pages = ["current", "next"].map { URL(string: "https://fixture.invalid/" + $0)! }
        let cache = RemotePageCache { _ in
            await counter.increment()
            return bytes
        }
        await cache.focus(on: pages, maxPixel: 2048)
        for _ in 0..<300 {
            if await cache.preparedCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let ready = await cache.preparedCount
        XCTAssertEqual(ready, 1)
        await cache.focus(on: [pages[1]], maxPixel: 2048)
        var heights: [Int] = []
        let full = await cache.image(for: pages[1], maxPixel: 2048) { heights.append($0.cgImage.height) }
        XCTAssertEqual(heights, [512])
        XCTAssertEqual(full?.cgImage.height, 1500)
        let calls = await counter.calls
        XCTAssertEqual(calls, 1)
        await cache.close()
        let remaining = await cache.estimatedMemoryBytes
        XCTAssertEqual(remaining, 0)
    }

    /// Constant grey 1024 x 1536 JPEG with separate DC and AC scans. Each
    /// block needs one zero bit per scan with these one-symbol Huffman tables.
    private func twoScanJPEG() -> (Data, Int) {
        var data = Data([255,216,255,219,0,67,0])
        data.append(Data(repeating: 1, count: 64))
        data.append(contentsOf: [255,194,0,11,8,6,0,4,0,1,1,17,0])
        for table: UInt8 in [0,16] {
            data.append(contentsOf: [255,196,0,20,table,1])
            data.append(Data(repeating: 0, count: 16))
        }
        data.append(contentsOf: [255,218,0,8,1,1,0,0,0,0])
        data.append(Data(repeating: 0, count: 3072))
        let split = data.count
        data.append(contentsOf: [255,218,0,8,1,1,0,1,63,0])
        data.append(Data(repeating: 0, count: 3072))
        data.append(contentsOf: [255,217])
        return (data, split)
    }

    func testFirstScanPreviewIsBoundedAndDoesNotChangeOriginal() throws {
        let (bytes, split) = twoScanJPEG()
        var scanner = PagePreview()
        for end in [1, 4, 29, 100, split-1, split+1] {
            XCTAssertNil(scanner.decode(bytes.prefix(end), maxPixel: 2048))
        }
        let preview = try XCTUnwrap(scanner.decode(bytes.prefix(split+2), maxPixel: 2048))
        XCTAssertEqual(preview.cgImage.height, 768)
        XCTAssertTrue(scanner.finished)
        XCTAssertNil(scanner.decode(bytes, maxPixel: 2048))
        XCTAssertEqual(ImageLoader.decodeDisplay(data: bytes, maxPixel: 2048)?.cgImage.height, 1536)
        var baseline = PagePreview()
        XCTAssertNil(baseline.decode(Data([255,216,255,192]), maxPixel: 768))
        XCTAssertTrue(baseline.finished)
        var malformed = PagePreview()
        XCTAssertNil(malformed.decode(Data([255,216,255,224,0,0]), maxPixel: 768))
        XCTAssertTrue(malformed.finished)
    }

    @MainActor
    func testRemotePreviewIsReplacedAndOnlyFinalImageIsCached() async throws {
        let (bytes, _) = twoScanJPEG()
        let rough = try XCTUnwrap(ImageLoader.decodeDisplay(data: bytes, maxPixel: 512))
        let url = URL(string: "https://fixture.invalid/page.jpg")!
        let (gate, signal) = AsyncStream<Void>.makeStream()
        let cache = RemotePageCache(stream: { _, _, send in
            send(rough)
            for await _ in gate { break }
            return bytes
        })
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            signal.finish()
        }
        defer { timeout.cancel() }
        var delivered: [Int] = []
        let full = await cache.image(for: url, maxPixel: 2048) { preview in
            delivered.append(preview.cgImage.height)
            signal.finish()
        }
        XCTAssertEqual(delivered, [512])
        XCTAssertEqual(full?.cgImage.height, 1536)
        let hit = await cache.image(for: url, maxPixel: 2048) { _ in XCTFail("Preview on cache hit") }
        XCTAssertEqual(hit?.id, full?.id)
    }

    func testRemoteJumpCancelsDistantPageAndLoadsNewTarget() async throws {
        let (data, _) = twoScanJPEG()
        let old = URL(string: "https://fixture.invalid/old.jpg")!
        let next = URL(string: "https://fixture.invalid/next.jpg")!
        let (events, started) = AsyncStream<Void>.makeStream()
        let cache = RemotePageCache { request in
            if request.url == old {
                started.yield(())
                try await Task.sleep(for: .seconds(3))
            }
            return data
        }
        let task = Task { await cache.image(for: old, maxPixel: 768) }
        for await _ in events { break }
        await cache.focus(on: [next], maxPixel: 768)
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        let image = await cache.image(for: next, maxPixel: 768)
        XCTAssertNotNil(image)
    }

    func testNetworkPreviewArrivesBeforeServerReleasesFinalScan() async throws {
        let (bytes, split) = twoScanJPEG()
        let server = HttpServer()
        let gate = DispatchSemaphore(value: 0)
        let received = expectation(description: "Display first scan before finishing download")
        server["/image"] = { request in
            guard request.headers["referer"]?.contains("/issue") == true else {
                return .raw(403, "Forbidden", [:], nil)
            }
            return .raw(200, "OK", ["Content-Type": "image/jpeg", "Content-Length": String(bytes.count)]) { writer in
                try writer.write(Data(bytes.prefix(split + 2)))
                guard gate.wait(timeout: .now() + 5) == .success else { return }
                try writer.write(Data(bytes.dropFirst(split + 2)))
            }
        }
        try server.start(0, forceIPv4: true)
        defer { server.stop() }
        let base = "http://127.0.0.1:\(try server.port())"
        let request = PluginResourceRequest(url: URL(string: base + "/image")!,
            referrer: URL(string: base + "/issue"), pluginID: "fixture")
        let downloaded = try await PluginResourceTransport.pageData(for: request, maxPixel: 2048) { image in
            XCTAssertEqual(image.cgImage.height, 768)
            received.fulfill()
            gate.signal()
        }
        await fulfillment(of: [received], timeout: 1)
        XCTAssertEqual(downloaded, bytes)
    }

    @MainActor
    func testMemoryTraceWritesBoundedNumericFieldsWithoutPaths() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let trace = try MemoryTraceFile(directory: folder)
        let state = MemoryTraceFile.ReaderState(model: AppModel(), section: .library)
        try await trace.append(state, pageBytes: 1_572_864)
        try await trace.close()
        let lines = try String(contentsOf: trace.url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        let row = try XCTUnwrap(lines.last).split(separator: ",", omittingEmptySubsequences: false)
        XCTAssertEqual(row.count, MemoryTraceFile.header.split(separator: ",").count)
        XCTAssertEqual(row[1], "library")
        XCTAssertEqual(row[12], "1.50")
        XCTAssertGreaterThan(try XCTUnwrap(Double(row[9])), 0)
        for (index, value) in row.enumerated() where index != 1 {
            XCTAssertNotNil(Double(value))
        }
    }

    func testClosedRemoteCacheReleasesPagesAndRejectsLaterRequests() async throws {
        let file = try makeImage(named: "remote-session", width: 128, height: 192)
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try Data(contentsOf: file)
        let page = URL(string: "https://fixture.invalid/1.jpg")!
        let cache = RemotePageCache { _ in data }
        let first = await cache.image(for: page, maxPixel: 192)
        XCTAssertNotNil(first)
        let bytes = await cache.estimatedMemoryBytes
        XCTAssertGreaterThan(bytes, 0)
        await cache.close()
        let after = await cache.estimatedMemoryBytes
        XCTAssertEqual(after, 0)
        let stale = await cache.image(for: page, maxPixel: 192)
        XCTAssertNil(stale)
        let next = RemotePageCache { _ in data }
        let reopened = await next.image(for: page, maxPixel: 192)
        XCTAssertNotNil(reopened)
    }

    func testRemoteBudgetProtectsDemandAndLimitsPrefetch() throws {
        let file = try makeImage(named: "remote", width: 128, height: 192)
        defer { try? FileManager.default.removeItem(at: file) }
        let image = try XCTUnwrap(ImageLoader.decodeDisplay(file, maxPixel: 192))
        let cost = ImageCache.estimatedCost(of: image)
        var pages = RemotePageStore(maxBytes: 2 * cost)
        pages.demand("current")
        pages.insert("current", image)
        XCTAssertEqual(pages.prefetchLimit, 1)
        pages.insert("previous", image)
        pages.insert("next", image)
        XCTAssertTrue(pages.contains("current"))
        XCTAssertTrue(pages.contains("next"))
        XCTAssertFalse(pages.contains("previous"))
        XCTAssertEqual(pages.bytes, 2 * cost)

        var small = RemotePageStore(maxBytes: cost - 1)
        small.demand("current")
        small.insert("current", image)
        small.insert("late", image)
        XCTAssertEqual(small.prefetchLimit, 0)
        XCTAssertFalse(small.contains("late"))
        small.demand("next")
        small.insert("next", image)
        XCTAssertFalse(small.contains("current"))
        XCTAssertEqual(small.bytes, cost)
    }

    func testRemoteEntryLimitUsesRecencyForSmallImages() throws {
        let file = try makeImage(named: "tiny", width: 32, height: 32)
        defer { try? FileManager.default.removeItem(at: file) }
        let image = try XCTUnwrap(ImageLoader.decodeDisplay(file, maxPixel: 32))
        var pages = RemotePageStore(maxBytes: 1_000_000)
        for key in 0..<8 { pages.insert(String(key), image) }
        XCTAssertNotNil(pages.image(for: "0"))
        pages.insert("8", image)
        XCTAssertFalse(pages.contains("1"))
        XCTAssertTrue(pages.contains("0"))
        XCTAssertEqual(pages.bytes, ImageCache.estimatedCost(of: image) * 8)
    }

    @MainActor
    func testReaderPageTurnBenchmark() async throws {
        var urls: [URL] = []
        let session = ReaderSession()
        defer {
            session.cancel()
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
        for index in 0..<10 {
            urls.append(try makeImage(named: "turn-\(index)", width: 1200, height: 1800))
        }
        // Include state setup and first decode, but exclude fixture generation.
        let start = ReaderPerformance.now()
        session.prepareForOpen(name: "Page turn benchmark", remote: false)
        session.beginComic(items: urls, folder: nil, comicKey: nil)
        func waitForPage(_ index: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while session.isLoadingPage && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTAssertFalse(session.isLoadingPage)
            XCTAssertEqual(session.index, index)
            XCTAssertNotNil(session.current)
            XCTAssertNil(session.failedURL)
        }
        try await waitForPage(0)
        let first = ReaderPerformance.milliseconds(since: start)
        var samples: [Double] = []
        for index in 1..<urls.count {
            try await Task.sleep(for: .milliseconds(100))
            let before = ReaderPerformance.now()
            session.next()
            try await waitForPage(index)
            samples.append(ReaderPerformance.milliseconds(since: before))
        }
        samples.sort()
        print("READER_SESSION png=1200x1800 first_ms=\(first) turns=\(samples.count) median_ms=\(samples[4]) worst_ms=\(samples[8])")
    }

    func testCacheEvictsOldestImagesToStayWithinByteBudget() async throws {
        let firstURL = try makeImage(named: "first", width: 64, height: 64)
        let secondURL = try makeImage(named: "second", width: 64, height: 64)
        defer {
            try? FileManager.default.removeItem(at: firstURL)
            try? FileManager.default.removeItem(at: secondURL)
        }

        guard let first = ImageLoader.decodeDisplay(firstURL, maxPixel: 64) else {
            return XCTFail("Could not decode first test image")
        }
        let firstCost = ImageCache.estimatedCost(of: first)
        let cache = ImageCache(maxBytes: firstCost)

        let firstResult = await cache.image(for: firstURL, maxPixel: 64)
        let firstCount = await cache.imageCount
        let firstBytes = await cache.estimatedMemoryBytes

        XCTAssertNotNil(firstResult)
        XCTAssertEqual(firstCount, 1)
        XCTAssertEqual(firstBytes, firstCost)

        let secondResult = await cache.image(for: secondURL, maxPixel: 64)
        let secondCount = await cache.imageCount
        let secondBytes = await cache.estimatedMemoryBytes

        XCTAssertNotNil(secondResult)
        XCTAssertEqual(secondCount, 1)
        XCTAssertEqual(secondBytes, firstCost)
    }

    func testOversizeImageIsKeptAsTheOnlyCachedImage() async throws {
        let url = try makeImage(named: "oversize", width: 128, height: 128)
        defer { try? FileManager.default.removeItem(at: url) }

        guard let decoded = ImageLoader.decodeDisplay(url, maxPixel: 128) else {
            return XCTFail("Could not decode test image")
        }
        let cost = ImageCache.estimatedCost(of: decoded)
        let cache = ImageCache(maxBytes: max(1, cost / 4))

        let result = await cache.image(for: url, maxPixel: 128)
        let count = await cache.imageCount
        let bytes = await cache.estimatedMemoryBytes

        XCTAssertNotNil(result)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(bytes, cost)
    }

    func testNativeAndDownsampledPageDimensions() throws {
        let url = try makeImage(named: "native", width: 128, height: 256)
        defer { try? FileManager.default.removeItem(at: url) }
        let native = try XCTUnwrap(ImageLoader.decodeDisplay(url, maxPixel: 256))
        XCTAssertEqual(native.pixelSize, CGSize(width: 128, height: 256))
        let small = try XCTUnwrap(ImageLoader.decodeDisplay(data: Data(contentsOf: url), maxPixel: 128))
        XCTAssertEqual(small.pixelSize, CGSize(width: 64, height: 128))
        XCTAssertTrue(native.isPortrait && small.isPortrait)
    }

    func testContinuousPageHitSharesBitmapAndRespectsEviction() async throws {
        let pages = try (0..<2).map { try makeImage(named: "resident-\($0)", width: 64, height: 64) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let cache = ImageCache(maxPages: 1)
        XCTAssertNil(cache.residentPage(for: pages[0]))
        let first = await cache.image(for: pages[0], maxPixel: 64)
        let hit = try XCTUnwrap(cache.residentPage(for: pages[0]))
        XCTAssertTrue(hit.cgImage === first?.cgImage)
        _ = await cache.image(for: pages[1], maxPixel: 64)
        XCTAssertNil(cache.residentPage(for: pages[0]))
        XCTAssertNotNil(cache.residentPage(for: pages[1]))
    }

    func testConcurrentVisiblePagesAreReusableInEitherCompletionOrder() async throws {
        let pages = try (0..<3).map { try makeImage(named: "parallel-\($0)", width: 768, height: 1024) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let cache = ImageCache(maxPages: 3)
        await withTaskGroup(of: Bool.self) { group in
            for page in pages {
                group.addTask { await cache.image(for: page, maxPixel: 1024) != nil }
            }
            for await loaded in group { XCTAssertTrue(loaded) }
        }
        for page in pages { _ = await cache.image(for: page, maxPixel: 1024) }
        let count = await cache.decodeCount
        XCTAssertEqual(count, 3)
    }

    func testPageLimitBoundsPrefetchAndRetainsVisiblePage() async throws {
        let pages = try (0..<5).map { try makeImage(named: "limited-\($0)", width: 64, height: 64) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let cache = ImageCache(maxPages: 3)
        let first = await cache.image(for: pages[0], maxPixel: 64)
        await cache.prefetch(Array(pages.dropFirst()), maxPixel: 64)
        let count = await cache.decodeCount
        XCTAssertEqual(count, 3)
        let again = await cache.image(for: pages[0], maxPixel: 64)
        XCTAssertTrue(first?.cgImage === again?.cgImage)
        _ = await cache.image(for: pages[4], maxPixel: 64)
        let resident = await cache.imageCount
        XCTAssertEqual(resident, 3)
    }

    func testTwoPageBudgetPrioritizesNextAndAvoidsReDecodingVisiblePage() async throws {
        let pages = try (0..<4).map { try makeImage(named: "page-\($0)", width: 768, height: 1024) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let decoded = try XCTUnwrap(ImageLoader.decodeDisplay(pages[0], maxPixel: 1024))
        let budget = 2 * ImageCache.estimatedCost(of: decoded)
        let cache = ImageCache(maxBytes: budget)
        let current = await cache.image(for: pages[1], maxPixel: 1024)
        await cache.prefetch([pages[2], pages[0], pages[3]], maxPixel: 1024)
        let again = await cache.image(for: pages[1], maxPixel: 1024)
        let next = await cache.image(for: pages[2], maxPixel: 1024)
        XCTAssertNotNil(current)
        XCTAssertTrue(current?.cgImage === again?.cgImage)
        XCTAssertNotNil(next)
        let count = await cache.decodeCount
        let bytes = await cache.estimatedMemoryBytes
        XCTAssertEqual(count, 2)
        XCTAssertLessThanOrEqual(bytes, budget)
    }

    func testOversizedPrefetchCannotEvictDemandedPage() async throws {
        let small = try makeImage(named: "small", width: 64, height: 64)
        let large = try makeImage(named: "large", width: 512, height: 512)
        defer {
            try? FileManager.default.removeItem(at: small)
            try? FileManager.default.removeItem(at: large)
        }
        let cache = ImageCache(maxBytes: 128 * 1024)
        let first = await cache.image(for: small, maxPixel: 512)
        await cache.prefetch([large], maxPixel: 512)
        let second = await cache.image(for: small, maxPixel: 512)
        XCTAssertNotNil(first)
        XCTAssertTrue(first?.cgImage === second?.cgImage)
        let bytes = await cache.estimatedMemoryBytes
        XCTAssertLessThanOrEqual(bytes, 128 * 1024)
    }

    func testSinglePageBudgetDecodeBenchmark() async throws {
        let current = try makeImage(named: "current", width: 1024, height: 1536)
        let neighbor = try makeImage(named: "neighbor", width: 1024, height: 1536)
        defer {
            try? FileManager.default.removeItem(at: current)
            try? FileManager.default.removeItem(at: neighbor)
        }
        let sample = try XCTUnwrap(ImageLoader.decodeDisplay(current, maxPixel: 1536))
        let budget = ImageCache.estimatedCost(of: sample)
        let control = ImageCache(maxBytes: budget)
        let cache = ImageCache(maxBytes: budget)
        // Reproduce the previous unconditional single-neighbor load on each refresh.
        let start = ReaderPerformance.now()
        for _ in 0..<8 {
            _ = await control.image(for: current, maxPixel: 1536)
            _ = await control.image(for: neighbor, maxPixel: 1536)
        }
        let controlMS = ReaderPerformance.milliseconds(since: start)
        let optimizedStart = ReaderPerformance.now()
        for _ in 0..<8 {
            _ = await cache.image(for: current, maxPixel: 1536)
            await cache.prefetch([neighbor], maxPixel: 1536)
        }
        let optimizedMS = ReaderPerformance.milliseconds(since: optimizedStart)
        let before = await control.decodeCount
        let after = await cache.decodeCount
        XCTAssertEqual(before, 16)
        XCTAssertEqual(after, 1)
        print("PAGE_CACHE_REFRESH budget=\(budget) control_decodes=\(before) optimized_decodes=\(after) control_ms=\(controlMS) optimized_ms=\(optimizedMS)")
    }

    private func makeImage(named name: String, width: Int, height: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicViewerImageCache-\(UUID().uuidString)-\(name).png")

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "ImageCacheTests", code: 1)
        }

        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "ImageCacheTests", code: 2)
        }
        return url
    }
}

final class ThumbnailVariantTests: XCTestCase {
    func testResidentPreviewUsesFullResourceIdentityAndReleasesEvictedImages() throws {
        let images = ResidentImages<String>()
        let url = URL(string: "https://example.org/cover.jpg")!
        let first = PluginResourceRequest(url: url, pluginID: "first")
        let second = PluginResourceRequest(url: url, pluginID: "second")
        let key = first.cacheKey(maxPixel: 320)
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        images[key] = image
        XCTAssertTrue(images[key] === image)
        XCTAssertNil(images[second.cacheKey(maxPixel: 320)])
        XCTAssertNil(images[first.cacheKey(maxPixel: 500)])
        images[key] = nil
        XCTAssertNil(images[key])
    }

    func testDifferentSizesDoNotReuseAnUndersizedImageAndStayWithinMemoryBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("cover.png")
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 1200, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let disk = root.appendingPathComponent("cache")
        let cache = ThumbnailCache(cacheDirectory: disk, maxBytes: 1_100_000)
        let smallResult = await cache.thumbnail(for: source, maxPixel: 150)
        let largeResult = await cache.thumbnail(for: source, maxPixel: 600)
        let small = try XCTUnwrap(smallResult)
        let large = try XCTUnwrap(largeResult)
        XCTAssertEqual(small.height, 150)
        XCTAssertEqual(large.height, 600)
        XCTAssertEqual(large.width, 400)
        let bytes = await cache.estimatedMemoryBytes
        XCTAssertLessThanOrEqual(bytes, 1_100_000)
        let card = ThumbnailCache.Card(kind: .comic, source: source, cover: source, revision: 0, pixels: 600)
        let warmResult = await cache.cover(card)
        XCTAssertTrue(cache.preview(card) === large)
        XCTAssertTrue(cache.preview(source, pixels: 600) === large)
        let story = ThumbnailCache.Card(kind: .story, source: root, cover: nil, revision: 0,
                                        pixels: 600, pageKey: "cover.png")
        let resolved = await cache.cover(story)
        XCTAssertTrue(resolved === large)
        XCTAssertTrue(cache.preview(story) === large)
        var other = story
        other.pageKey = "another.png"
        XCTAssertNil(cache.preview(other))
        let changed = ThumbnailCache.Card(kind: .comic, source: source, cover: source, revision: 1, pixels: 600)
        XCTAssertNil(cache.preview(changed))
        let warm = try XCTUnwrap(warmResult)
        XCTAssertTrue(warm === large)
        let smaller = ThumbnailCache.Card(kind: .chapter, source: source, cover: source, revision: 0, pixels: 500)
        _ = await cache.cover(smaller)
        XCTAssertNil(cache.preview(card))
        XCTAssertNil(cache.preview(story))
        XCTAssertNotNil(cache.preview(smaller))
        let evictedBytes = await cache.estimatedMemoryBytes
        let evictedCount = await cache.imageCount
        XCTAssertLessThanOrEqual(evictedBytes, 1_100_000)
        XCTAssertEqual(evictedCount, 1)
        await cache.invalidate(source)
        XCTAssertNil(cache.preview(smaller))
        let count = await cache.imageCount
        XCTAssertEqual(count, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: disk, includingPropertiesForKeys: nil).isEmpty)
    }

    @MainActor func testCoverResolutionRespectsBackingScale() {
        XCTAssertEqual(GridStyle.coverPixelSize(scale: 1), 300)
        XCTAssertEqual(GridStyle.coverPixelSize(scale: 2), 600)
    }
}

@MainActor
final class PortraitCoverRenderingTests: XCTestCase {
    func testHorizontalCoverTurnsCounterclockwiseAndFillsCard() throws {
        let key = "horizontal-render-test-" + UUID().uuidString
        ComicFormatStore.shared.remember(true, for: key)
        defer { ComicFormatStore.shared.remember(false, for: key) }
        let sourceContext = try XCTUnwrap(CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8,
            bytesPerRow: 2400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (index, color) in [NSColor.red, .green, .blue].enumerated() {
            sourceContext.setFillColor(color.cgColor)
            sourceContext.fill(CGRect(x: index * 200, y: 0, width: 200, height: 200))
        }
        let source = try XCTUnwrap(sourceContext.makeImage())
        let renderer = ImageRenderer(content: CroppedCoverImage(image: source, comicKey: key)
            .frame(width: 200, height: 300).background(.black))
        renderer.scale = 1
        let rendered = try XCTUnwrap(renderer.cgImage)
        let output = try XCTUnwrap(CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8,
            bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        output.draw(rendered, in: CGRect(x: 0, y: 0, width: 200, height: 300))
        let pixels = try XCTUnwrap(output.data).assumingMemoryBound(to: UInt8.self)
        let colors = [40, 150, 260].map { y -> Int in
            let offset = y * 800 + 100 * 4
            return (0..<3).max(by: { pixels[offset + $0] < pixels[offset + $1] })!
        }
        XCTAssertEqual(colors, [2, 1, 0], "Counterclockwise rotation places the original right edge at the top")
        for (x, y) in [(10, 10), (190, 10), (10, 290), (190, 290), (10, 150), (190, 150)] {
            let offset = y * 800 + x * 4
            XCTAssertGreaterThan(max(pixels[offset], pixels[offset + 1], pixels[offset + 2]), 200,
                                 "Artwork must fill the card, including its sides and corners")
        }
    }

    func testWideCoverIsCenterCroppedWithoutLetterboxingOrStretching() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8,
            bytesPerRow: 600 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (index, color) in [NSColor.red, .green, .blue].enumerated() {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: index * 200, y: 0, width: 200, height: 200))
        }
        let source = try XCTUnwrap(context.makeImage())
        let renderer = ImageRenderer(content: CoverTile {
            Image(decorative: source, scale: 1).resizable().scaledToFill()
        }.frame(width: 200, height: 300))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 300)
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8,
            bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 300))
        let bytes = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
        // A crop of the wide image retains only the central green stripe, even near the top/bottom.
        for (x, y) in [(20, 20), (180, 20), (20, 280), (180, 280)] {
            let offset = y * 800 + x * 4
            XCTAssertLessThan(bytes[offset], 30)
            XCTAssertGreaterThan(bytes[offset + 1], 200)
            XCTAssertLessThan(bytes[offset + 2], 30)
        }
    }
}

final class ReaderPrefetchPerformanceTests: XCTestCase {
    private func image(in root: URL, name: String, size: Int) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let url = root.appendingPathComponent(name + ".png")
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return url
    }
    func testOversizedVisiblePageSurvivesPreviouslyCachedPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let small = try image(in: root, name: "small", size: 16), big = try image(in: root, name: "big", size: 128)
        let cache = ImageCache(maxBytes: 4096)
        _ = await cache.image(for: small, maxPixel: 128)
        let first = await cache.image(for: big, maxPixel: 128)
        let second = await cache.image(for: big, maxPixel: 128)
        XCTAssertTrue(first?.cgImage === second?.cgImage)
        let count = await cache.imageCount
        XCTAssertEqual(count, 1)
    }
    func testAlreadyCancelledPrefetchDoesNotDecodeAnyPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = try image(in: root, name: "page", size: 32)
        let cache = ImageCache()
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await cache.prefetch([page], maxPixel: 32)
        }.value
        let count = await cache.imageCount
        XCTAssertEqual(count, 0)
    }
}

@MainActor
final class NativeCoverRecyclingTests: XCTestCase {
    func testHorizontalShelfCanScrollToOffscreenCardsAndResize() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 348),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ScrollView {
            LazyVStack {
                RecyclingCoverGrid(ids: (0..<30).map(String.init), revision: "fixture", horizontal: true) { index in
                    AnyView(Text("Comic \(index)"))
                }.frame(height: 348)
                Color.clear.frame(height: 1000)
            }
        })
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        func settle() async throws {
            for _ in 0..<5 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? RecyclingCoverGrid.CoverScrollView { return scroll }
            return view.subviews.lazy.compactMap { findScroll($0) }.first
        }
        try await settle()
        let scroll = try XCTUnwrap(findScroll(host))
        let collection = try XCTUnwrap(scroll.documentView as? NSCollectionView)
        let layout = try XCTUnwrap(collection.collectionViewLayout)
        XCTAssertGreaterThan(layout.collectionViewContentSize.width, scroll.contentView.bounds.width + 3000)
        collection.scrollToItems(at: [IndexPath(item: 29, section: 0)], scrollPosition: .right)
        try await settle()
        let last = try XCTUnwrap(collection.item(at: IndexPath(item: 29, section: 0)))
        let rect = last.view.convert(last.view.bounds, to: host)
        XCTAssertLessThanOrEqual(rect.maxX, host.bounds.maxX + 1)
        XCTAssertGreaterThan(rect.maxX, host.bounds.minX)
        collection.scrollToItems(at: [IndexPath(item: 0, section: 0)], scrollPosition: .left)
        try await settle()
        let first = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0)))
        let before = first.view.convert(first.view.bounds, to: host).minX
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -240, wheel3: 0))
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        try await settle()
        XCTAssertLessThan(first.view.convert(first.view.bounds, to: host).minX, before)
        window.setContentSize(NSSize(width: 1200, height: 348))
        try await settle()
        XCTAssertGreaterThan(layout.collectionViewContentSize.width, scroll.contentView.bounds.width + 3000)
    }

    func testLargeGridRequestsOnlyVisibleRows() throws {
        var requests = 0
        let grid = RecyclingCoverGrid(ids: (0..<10000).map(String.init), revision: "fixture") { index in
            requests += 1
            return AnyView(Text("Item \(index)"))
        }
        let coordinator = RecyclingCoverGrid.Coordinator(parent: grid)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800))
        let collection = NSCollectionView(frame: scroll.bounds)
        let layout = CoverRecyclingLayout()
        collection.collectionViewLayout = layout
        collection.register(RecyclingCoverGrid.Cell.self, forItemWithIdentifier: RecyclingCoverGrid.Cell.identifier)
        collection.dataSource = coordinator
        coordinator.collection = collection
        scroll.documentView = collection
        collection.reloadData()
        layout.prepare()
        let visible = layout.layoutAttributesForElements(in: NSRect(x: 0, y: 0, width: 1000, height: 800))
        XCTAssertLessThan(visible.count, 30)
        XCTAssertGreaterThan(visible.count, 0)
        XCTAssertGreaterThan(layout.collectionViewContentSize.height, 800_000)
        XCTAssertLessThan(requests, 30)
        let distant = layout.layoutAttributesForElements(in: NSRect(x: 0, y: 5000, width: 1000, height: 800))
        XCTAssertLessThan(distant.count, 30)
        XCTAssertTrue(distant.allSatisfy { ($0.indexPath?.item ?? 0) > 20 })
    }
}
