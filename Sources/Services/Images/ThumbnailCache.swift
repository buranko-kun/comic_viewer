import CoreGraphics
import ImageIO
import os
import Foundation

/// Local cover variants, downsampled before display and retained in bounded decoded memory.
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private struct Key: Hashable { let url: URL; let maxPixel: Int }
    // A card can resolve through an archive or custom artwork. Index the exact
    // decoded instance for synchronous display, with the same lifetime as store.
    struct Card: Hashable, Sendable {
        enum Kind: Hashable, Sendable { case comic, folder, chapter, mosaic }
        let kind: Kind
        let source: URL?
        let cover: URL?
        var archive: URL? = nil
        let revision: Int
        let pixels: Int
    }
    private nonisolated let visible = OSAllocatedUnfairLock(initialState: [Card: CGImage]())
    private var resolved: [Card: Key] = [:]
    private var cards: [Key: Set<Card>] = [:]

    nonisolated func preview(_ card: Card) -> CGImage? {
        visible.withLock { $0[card] }
    }

    func cover(_ card: Card) async -> CGImage? {
        if let hit = preview(card) {
            if let key = resolved[card] { touch(key) }
            return hit
        }
        guard !Task.isCancelled else { return nil }
        if card.kind == .folder, let folder = card.source,
           let custom = CentralStore.loadState(forKey: CentralStore.key(for: folder))?.customCover,
           let image = await resolve(CoverArtwork.url(for: custom), for: card) { return image }
        guard !Task.isCancelled else { return nil }
        if let url = card.cover { return await resolve(url, for: card) }
        guard let archive = card.archive, let url = await ArchiveCover.make(for: archive), !Task.isCancelled else { return nil }
        return await resolve(url, for: card)
    }

    private func resolve(_ url: URL, for card: Card) async -> CGImage? {
        guard let image = await thumbnail(for: url, maxPixel: card.pixels) else { return nil }
        let key = Key(url: url, maxPixel: card.pixels)
        guard store[key] === image else { return image }
        // Bound aliases even when artwork is shared or the revision changes repeatedly.
        if let old = resolved[card] { cards[old]?.remove(card) }
        if cards[key, default: []].count >= 8, let victim = cards[key]?.first {
            resolved[victim] = nil
            cards[key]?.remove(victim)
            visible.withLock { $0[victim] = nil }
        }
        resolved[card] = key
        cards[key, default: []].insert(card)
        visible.withLock { $0[card] = image }
        return image
    }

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
        if let aliases = cards.removeValue(forKey: key) {
            for card in aliases { resolved[card] = nil }
            visible.withLock { previews in
                for card in aliases { previews[card] = nil }
            }
        }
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
