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

    private func makeArchive(in root: URL) throws -> URL {
        let archive = root.appendingPathComponent("profile.cbz")
        var names: [String] = []
        for page in 0..<20 {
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try makeArchive(in: root)
        let model = AppModel()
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
        XCTAssertEqual(model.items.count, 20)
        let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        var peak = try residentMiB()
        var peakCache = 0
        var draws: [Double] = []
        var maxHosts = 0
        for index in 0..<20 {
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
        XCTAssertLessThanOrEqual(maxHosts, 4)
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
        XCTAssertLessThanOrEqual(peakCache, ReaderSession.cacheBudget)
        model.cleanupTempDirs()
        let remaining = await model.decodedCacheBytes
        XCTAssertEqual(remaining, 0)
        XCTAssertNil(model.current)
        draws.sort()
        print("CBZ_PROFILE pages=20 first_ms=\(first) draw_median_ms=\(draws[10]) draw_p95_ms=\(draws[18]) rss_start_mib=\(baseline) rss_sample_max_mib=\(peak) cache_max_mib=\(Double(peakCache) / 1_048_576) max_hosts=\(maxHosts)")
    }
}
