import CoreGraphics
import ImageIO
import Foundation

/// Local cover variants, downsampled before display and retained in bounded decoded memory.
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private struct Key: Hashable { let url: URL; let maxPixel: Int }
    private var store: [Key: CGImage] = [:]
    private var order: [Key] = []
    private var inFlight: [Key: Task<CGImage?, Never>] = [:]
    private var costs: [Key: Int] = [:]
    private var revisions: [URL: Int] = [:]
    private let maxBytes: Int
    private(set) var estimatedMemoryBytes = 0
    var imageCount: Int { store.count }
    private let dir: URL

    init(cacheDirectory: URL = CentralStore.baseDir.appendingPathComponent("thumbs", isDirectory: true),
         maxBytes: Int = 96 * 1024 * 1024) {
        dir = cacheDirectory
        self.maxBytes = max(1, maxBytes)
    }

    func thumbnail(for url: URL, maxPixel: Int) async -> CGImage? {
        let maxPixel = max(1, maxPixel)
        if !url.isFileURL { return await RemoteImageCache.shared.image(for: url, maxPixel: maxPixel) }
        let key = Key(url: url, maxPixel: maxPixel)
        if let hit = store[key] { touch(key); return hit }
        let revision = revisions[url, default: 0]
        if let running = inFlight[key] {
            let image = await running.value
            return revisions[url, default: 0] == revision ? image : nil
        }
        let directory = dir
        let task = Task.detached(priority: .userInitiated) {
            if !FileManager.default.fileExists(atPath: url.path) { await ArchiveSessionManager.shared.ensurePage(url) }
            guard !Task.isCancelled else { return nil as CGImage? }
            return Self.loadOrMake(url, maxPixel: maxPixel, directory: directory)
        }
        inFlight[key] = task
        let cg = await task.value
        guard revisions[url, default: 0] == revision else { return nil }
        inFlight[key] = nil
        if let cg { insert(key, cg) }
        return cg
    }

    func invalidate(_ url: URL) async {
        guard url.isFileURL else { return }
        revisions[url, default: 0] += 1
        let running = inFlight.filter { $0.key.url == url }
        for (key, task) in running { task.cancel(); inFlight[key] = nil }
        for key in order.filter({ $0.url == url }) { remove(key) }
        for (_, task) in running { _ = await task.value }
        let prefix = CentralStore.sha256(url.path) + "-"
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: file) }
    }

    func preload(_ urls: [URL], maxPixel: Int) async {
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            var it = urls.makeIterator()
            func pump() {
                while running < 4, !Task.isCancelled, let url = it.next() {
                    if store[Key(url: url, maxPixel: max(1, maxPixel))] != nil { continue }
                    running += 1
                    group.addTask { _ = await self.thumbnail(for: url, maxPixel: maxPixel) }
                }
            }
            pump()
            while await group.next() != nil { running -= 1; pump() }
        }
    }

    private func insert(_ key: Key, _ cg: CGImage) {
        let cost = cg.bytesPerRow * cg.height
        guard cost <= maxBytes else { return }
        remove(key)
        store[key] = cg; costs[key] = cost; estimatedMemoryBytes += cost
        touch(key)
        while estimatedMemoryBytes > maxBytes || order.count > 800 {
            guard let victim = order.first else { break }
            remove(victim)
        }
    }

    private func remove(_ key: Key) {
        store[key] = nil
        estimatedMemoryBytes -= costs.removeValue(forKey: key) ?? 0
        order.removeAll { $0 == key }
    }
    private func touch(_ key: Key) { order.removeAll { $0 == key }; order.append(key) }

    private nonisolated static func loadOrMake(_ url: URL, maxPixel: Int, directory: URL) -> CGImage? {
        let fm = FileManager.default
        let file = directory.appendingPathComponent(CentralStore.sha256(url.path) + "-\(maxPixel).jpg")
        if let cached = mtime(file), let src = mtime(url), cached >= src,
           let cg = ImageLoader.decodeDisplay(file, maxPixel: maxPixel)?.cgImage { return cg }
        guard let cg = ImageLoader.decodeDisplay(url, maxPixel: maxPixel)?.cgImage, !Task.isCancelled else { return nil }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        return cg
    }
    private nonisolated static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
