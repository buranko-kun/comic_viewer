import XCTest
import CoreGraphics
import ImageIO
import SwiftUI

@testable import ComicViewer

final class ImageCacheTests: XCTestCase {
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
        let warmResult = await cache.thumbnail(for: source, maxPixel: 600)
        let warm = try XCTUnwrap(warmResult)
        XCTAssertTrue(warm === large)
        _ = await cache.thumbnail(for: source, maxPixel: 500)
        let evictedBytes = await cache.estimatedMemoryBytes
        let evictedCount = await cache.imageCount
        XCTAssertLessThanOrEqual(evictedBytes, 1_100_000)
        XCTAssertEqual(evictedCount, 1)
        await cache.invalidate(source)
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
