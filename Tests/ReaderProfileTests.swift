import AppKit
import Darwin
import ImageIO
import XCTest
@testable import ComicViewer

@MainActor
final class ReaderProfileTests: XCTestCase {
    private func residentMiB() throws -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw CocoaError(.fileReadUnknown) }
        return Double(info.resident_size) / 1_048_576
    }

    private func makeArchive(in root: URL, count: Int) throws -> URL {
        let archive = root.appendingPathComponent("profile.cbz")
        var names: [String] = []
        for page in 0..<count {
            let name = String(format: "%03d.jpg", page)
            names.append(name)
            try autoreleasepool {
                let context = try XCTUnwrap(CGContext(data: nil, width: 1600, height: 2400,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                for row in 0..<60 {
                    for column in 0..<40 {
                        let hue = CGFloat((row * 37 + column * 17 + page * 13) % 101) / 101
                        context.setFillColor(red: hue, green: 1 - hue, blue: 0.4, alpha: 1)
                        context.fill(CGRect(x: column * 40, y: row * 40, width: 40, height: 40))
                    }
                }
                let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(
                    root.appendingPathComponent(name) as CFURL, "public.jpeg" as CFString, 1, nil))
                CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
                XCTAssertTrue(CGImageDestinationFinalize(writer))
            }
        }
        let zip = Process()
        zip.currentDirectoryURL = root
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-0", archive.path] + names
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return archive
    }

    func testCBZReaderResidentMemoryAndNativeDrawing() async throws {
        try await profile(count: 20)
    }

    func testSustainedCBZReading() async throws {
        try await profile(count: 100, localPath: ProcessInfo.processInfo.environment["COMIC_VIEWER_PROFILE_CBZ"])
    }

    private func profile(count: Int, localPath: String? = nil) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive: URL
        if let localPath {
            archive = root.appendingPathComponent(UUID().uuidString + ".cbz")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: localPath), to: archive)
        } else {
            archive = try makeArchive(in: root, count: count)
        }
        let model = AppModel(readingLayout: { .continuous })
        let rect = NSRect(x: 0, y: 0, width: 800, height: 900)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = ContinuousReaderScrollView(frame: rect)
        let document = ContinuousReaderDocument()
        scroll.documentView = document
        window.contentView = scroll
        window.orderFront(nil)
        let coordinator = NativeContinuousComicReader.Coordinator(model: model, makeContextMenu: { NSMenu() })
        coordinator.scroll = scroll
        defer {
            NativeContinuousComicReader.dismantleNSView(scroll, coordinator: coordinator)
            window.close()
            model.cleanupTempDirs()
            try? FileManager.default.removeItem(at: CentralStore.stateURL(for: CentralStore.key(for: archive)))
        }
        let baseline = try residentMiB()
        let start = ReaderPerformance.now()
        model.open(urls: [archive], startIndex: 0)
        let deadline = ContinuousClock.now + .seconds(30)
        while model.current == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let first = ReaderPerformance.milliseconds(since: start)
        _ = try XCTUnwrap(model.current)
        if localPath == nil { XCTAssertEqual(model.items.count, count) }
        let pages = min(count, model.items.count)
        guard pages > 1 else { throw CocoaError(.fileReadCorruptFile) }
        let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        let firstRSS = try residentMiB()
        var peak = firstRSS
        var peakCache = 0
        var draws: [Double] = []
        var maxHosts = 0
        for index in 0..<pages {
            if index != 0 { model.goTo(index: index) }
            coordinator.synchronize()
            let limit = ContinuousClock.now + .seconds(10)
            while (!coordinator.tasks.isEmpty || model.isLoadingPage) && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertTrue(coordinator.tasks.isEmpty)
            XCTAssertEqual(model.index, index)
            let hosts = document.subviews.compactMap { $0 as? ContinuousReaderPageHost }
            maxHosts = max(maxHosts, hosts.count)
            XCTAssertFalse(hosts.isEmpty)
            XCTAssertTrue(hosts.allSatisfy { $0.image.image != nil })
            let before = ReaderPerformance.now()
            autoreleasepool {
                scroll.layoutSubtreeIfNeeded()
                scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
            }
            draws.append(ReaderPerformance.milliseconds(since: before))
            peakCache = max(peakCache, await model.decodedCacheBytes)
            peak = max(peak, try residentMiB())
        }
        if localPath == nil {
            XCTAssertLessThanOrEqual(maxHosts, 4)
            XCTAssertLessThanOrEqual(coordinator.createdHostCount, 4)
        }
        model.goTo(index: 0)
        coordinator.synchronize()
        let outstanding = Array(coordinator.tasks.values)
        XCTAssertFalse(outstanding.isEmpty)
        NativeContinuousComicReader.dismantleNSView(scroll, coordinator: coordinator)
        XCTAssertTrue(outstanding.allSatisfy { $0.isCancelled })
        XCTAssertTrue(coordinator.tasks.isEmpty)
        XCTAssertTrue(document.subviews.isEmpty)
        XCTAssertNil(coordinator.scroll)
        XCTAssertGreaterThan(peakCache, 0)
        XCTAssertLessThanOrEqual(ReaderSession.cacheBudget, 64 * 1024 * 1024)
        if localPath == nil { XCTAssertLessThanOrEqual(peakCache, ReaderSession.cacheBudget) }
        let stats = await model.decodeStats
        let firstDecode = try XCTUnwrap(stats.firstMS)
        model.closeReader()
        let remaining = await model.decodedCacheBytes
        XCTAssertEqual(remaining, 0)
        XCTAssertNil(model.current)
        let closedRSS = try residentMiB()
        draws.sort()
        print("CBZ_PROFILE pages=\(pages) first_ms=\(first) first_decode_ms=\(firstDecode) decodes=\(stats.count) rss_first_mib=\(firstRSS) rss_closed_mib=\(closedRSS) draw_median_ms=\(draws[pages / 2]) draw_p95_ms=\(draws[(pages * 95 - 1) / 100]) rss_delta_mib=\(peak - baseline) rss_start_mib=\(baseline) rss_sample_max_mib=\(peak) cache_max_mib=\(Double(peakCache) / 1_048_576) hosts_created=\(coordinator.createdHostCount) max_hosts=\(maxHosts)")
    }
}
