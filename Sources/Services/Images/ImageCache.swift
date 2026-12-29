import Foundation

/// Actor-backed LRU of decoded images, so revisiting and prefetched neighbours are
/// instant and decoding never blocks the main thread. Keyed by URL (single display
/// size per session). Small capacity keeps memory bounded.
actor ImageCache {
    nonisolated let remotePages = RemotePageCache()
    private nonisolated let store = ResidentStore<URL, DisplayImage>()

    /// Read-only fast path for recycled continuous page hosts. No I/O or additional ownership.
    nonisolated func residentPage(for url: URL) -> DisplayImage? { store[url] }
    func markDisplayed(_ url: URL) {
        if store[url] != nil { touch(url) }
    }
    private var order: [URL] = []          // oldest → newest
    private var costs: [URL: Int] = [:]
    private var totalBytes = 0
    private var inFlight: [URL: Task<DisplayImage?, Never>] = [:]
    private var demandedURL: URL?
    private var neighbors: [URL] = []
    private(set) var decodeCount = 0
    private(set) var firstDecodeMS: Double?
    private let maxBytes: Int
    private let maxPages: Int
    private let maxConcurrentPrefetch = 3

    init(maxBytes: Int = 64 * 1024 * 1024, maxPages: Int = .max) {
        self.maxPages = max(1, maxPages)
        self.maxBytes = max(1, maxBytes)
    }

    /// Return a cached image, or decode + cache it.
    ///
    /// A detached task performs the actual ImageIO decode so independent pages can decode in
    /// parallel without serializing on this actor. Requests for the same URL share that task.
    func image(for url: URL, maxPixel: Int) async -> DisplayImage? {
        demandedURL = url
        neighbors = []
        return await load(url, maxPixel: maxPixel, speculative: false)
    }

    /// The reader supplies next, previous, then next + 2 in preference order.
    /// Estimate capacity before extracting archive entries. Check actual costs on insertion.
    func preparePrefetch(_ urls: [URL]) -> [URL] {
        guard !Task.isCancelled else { return [] }
        var seen = Set<URL>()
        let candidates = urls.filter { $0 != demandedURL && seen.insert($0).inserted }
        let capacity: Int
        if let demandedURL, let cost = costs[demandedURL], cost > 0 {
            capacity = max(0, maxBytes / cost - 1)
        } else {
            capacity = candidates.count
        }
        neighbors = Array(candidates.prefix(min(capacity, maxPages - 1)))
        return neighbors.filter { store[$0] == nil && inFlight[$0] == nil }
    }

    func preload(_ url: URL, maxPixel: Int) async -> Bool {
        guard !Task.isCancelled, neighbors.contains(url) else { return false }
        return await load(url, maxPixel: maxPixel, speculative: true) != nil
    }

    private func load(_ url: URL, maxPixel: Int, speculative: Bool) async -> DisplayImage? {
        if let hit = store[url] {
            touch(url)
            ReaderPerformance.event("image_cache hit bytes=\(totalBytes) items=\(store.count)")
            return hit
        }

        if let running = inFlight[url] {
            ReaderPerformance.event("image_cache coalesced")
            return await running.value
        }

        ReaderPerformance.event("image_cache miss")
        decodeCount += 1
        let firstStart = decodeCount == 1 ? ReaderPerformance.now() : nil
        let task = Task.detached(priority: speculative ? .utility : .userInitiated) {
            autoreleasepool { ImageLoader.decodeDisplay(url, maxPixel: maxPixel) }
        }
        inFlight[url] = task

        let img = await task.value
        if let firstStart { firstDecodeMS = ReaderPerformance.milliseconds(since: firstStart) }
        inFlight[url] = nil

        guard let img else {
            ReaderPerformance.event("image_cache decode_failed")
            return nil
        }

        // A foreground request may have joined this decode while the actor was suspended.
        if url != demandedURL {
            // Multiple continuous hosts can request visible pages at once. Keep a
            // completed foreground page even when another host has since asked for one.
            let rank = neighbors.firstIndex(of: url)
            guard rank != nil || (!speculative && !Task.isCancelled) else { return img }
            let protected = Set(neighbors.prefix(rank ?? 0)).union([demandedURL].compactMap { $0 })
            guard protected.count < maxPages else { return img }
            let reserved = protected.reduce(0) { $0 + (costs[$1] ?? 0) }
            let cost = Self.estimatedCost(of: img)
            guard cost <= maxBytes - reserved else { return img }
            while totalBytes > maxBytes - cost || order.count >= maxPages, let victim = order.first(where: { !protected.contains($0) }) {
                remove(victim)
            }
        }
        insert(url, img)
        ReaderPerformance.event("image_cache inserted bytes=\(totalBytes) items=\(store.count)")
        return img
    }

    /// Warm the cache for nearby pages with bounded parallelism.
    ///
    /// The cache is budgeted by decoded bitmap bytes rather than page count. Large pages therefore
    /// consume proportionally more of the budget and evict older pages sooner.
    func prefetch(_ urls: [URL], maxPixel: Int) async {
        guard !Task.isCancelled else { return }
        let targets = preparePrefetch(urls)

        guard !targets.isEmpty else {
            ReaderPerformance.event("image_cache prefetch_requested=0 decoded=0")
            return
        }

        var decoded = 0
        var nextIndex = 0

        await withTaskGroup(of: Bool.self) { group in
            let initialCount = min(maxConcurrentPrefetch, targets.count)
            for index in 0..<initialCount {
                let url = targets[index]
                group.addTask {
                    guard !Task.isCancelled else { return false }
                    return await self.preload(url, maxPixel: maxPixel)
                }
                nextIndex += 1
            }

            while let result = await group.next() {
                if result { decoded += 1 }

                guard !Task.isCancelled, nextIndex < targets.count else { continue }

                let url = targets[nextIndex]
                group.addTask {
                    guard !Task.isCancelled else { return false }
                    return await self.preload(url, maxPixel: maxPixel)
                }
                nextIndex += 1
            }
        }

        ReaderPerformance.event(
            "image_cache prefetch_requested=\(targets.count) decoded=\(decoded)"
        )
    }

    /// Approximate resident bitmap memory, exposed for diagnostics and tests.
    var estimatedMemoryBytes: Int {
        totalBytes
    }

    /// Number of resident decoded images, exposed for diagnostics and tests.
    var imageCount: Int {
        store.count
    }

    /// The memory cost used for a decoded CGImage.
    static func estimatedCost(of image: DisplayImage) -> Int {
        image.cgImage.bytesPerRow * image.cgImage.height
    }

    private func insert(_ url: URL, _ img: DisplayImage) {
        let newCost = Self.estimatedCost(of: img)

        if let previousCost = costs.removeValue(forKey: url) {
            totalBytes -= previousCost
        }
        store[url] = img
        touch(url)
        costs[url] = newCost
        totalBytes += newCost

        // An individual page can legitimately exceed the normal budget. Keep that page as a
        // single cache entry rather than immediately evicting it; this bounds the cache to the
        // current oversized page instead of causing an endless decode/evict/decode loop.
        if newCost > maxBytes {
            for victim in order where victim != url {
                remove(victim)
            }
            ReaderPerformance.event(
                "image_cache oversize_page bytes=\(newCost) budget=\(maxBytes)"
            )
            return
        }

        while totalBytes > maxBytes || order.count > maxPages, let victim = order.first {
            remove(victim)
        }
    }

    private func remove(_ url: URL) {
        store[url] = nil
        if let cost = costs.removeValue(forKey: url) {
            totalBytes -= cost
        }
        order.removeAll { $0 == url }
    }

    private func touch(_ url: URL) {
        order.removeAll { $0 == url }
        order.append(url)
    }
}

/// Retain the foreground page even if it alone exceeds the decoded bitmap budget.
struct RemotePageStore {
    let maxBytes: Int
    private var store: [String: DisplayImage] = [:]
    private var order: [String] = []
    private var demanded: String?
    private(set) var bytes = 0

    init(maxBytes: Int) { self.maxBytes = max(1, maxBytes) }

    mutating func demand(_ key: String) { demanded = key }
    func contains(_ key: String) -> Bool { store[key] != nil }

    var prefetchLimit: Int {
        guard let demanded, let current = store[demanded] else { return 7 }
        return min(7, max(0, maxBytes / max(1, ImageCache.estimatedCost(of: current)) - 1))
    }

    mutating func image(for key: String) -> DisplayImage? {
        guard let image = store[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return image
    }

    mutating func insert(_ key: String, _ image: DisplayImage) {
        guard store[key] == nil else { return }
        let cost = ImageCache.estimatedCost(of: image)
        if key != demanded {
            let reserved = demanded.flatMap { store[$0] }.map { ImageCache.estimatedCost(of: $0) } ?? 0
            guard cost <= maxBytes - reserved else { return }
        }
        while order.count >= 8 || bytes > maxBytes - cost {
            guard let index = order.firstIndex(where: { $0 != demanded }) else { break }
            let victim = order.remove(at: index)
            if let removed = store.removeValue(forKey: victim) {
                bytes -= ImageCache.estimatedCost(of: removed)
            }
        }
        store[key] = image
        order.append(key)
        bytes += cost
    }
}

/// Reader page cache for **web comics** — fetches page images over the network and decodes them in
/// memory only (nothing is written to disk, matching the "streamed, not stored" intent). Small LRU;
/// duplicate in-flight requests for the same page are coalesced.
actor RemotePageCache {
    private var closed = false
    typealias Fetch = @Sendable (PluginResourceRequest, Int, @escaping @Sendable (DisplayImage) -> Void) async throws -> Data
    private let fetch: Fetch
    private struct Delivery {
        let id = UUID()
        var preview: DisplayImage?
        var listeners: [PagePreviewHandler] = []
    }
    private var deliveries: [String: Delivery] = [:]
    private struct Prepared {
        let bytes: Data
        let image: DisplayImage
        var cost: Int { bytes.count + ImageCache.estimatedCost(of: image) }
    }
    private struct Preparation {
        let id: UUID
        let task: Task<Prepared?, Never>
    }
    private var prepared: [String: Prepared] = [:]
    private var preparing: [String: Preparation] = [:]
    private var window: [String] = []
    private var kickoff: Task<Void, Never>?
    private var preparedBytes: Int { prepared.values.reduce(0) { $0 + $1.cost } }

    init() {
        fetch = { try await PluginResourceTransport.pageData(for: $0, maxPixel: $1, preview: $2) }
    }
    init(fetch: @escaping @Sendable (PluginResourceRequest) async throws -> Data) {
        self.fetch = { resource, _, _ in try await fetch(resource) }
    }
    init(stream: @escaping Fetch) { fetch = stream }

    private func publish(_ image: DisplayImage, key: String, id: UUID) async {
        guard !closed, var delivery = deliveries[key], delivery.id == id, delivery.preview == nil else { return }
        delivery.preview = image
        deliveries[key] = delivery
        for listener in delivery.listeners { await listener(image) }
    }

    /// A cache belongs to exactly one reader generation. A new book gets a fresh one.
    func close() async {
        closed = true
        pages = RemotePageStore(maxBytes: pages.maxBytes)
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        deliveries.removeAll()
        kickoff?.cancel()
        for job in preparing.values { job.task.cancel() }
        preparing.removeAll()
        prepared.removeAll()
        window.removeAll()
        await prefetchScheduler.cancel()
    }

    var estimatedMemoryBytes: Int { pages.bytes + preparedBytes }
    var preparedCount: Int { prepared.count }
    /// Paged navigation has one visible target. Continuous scrolling has multiple
    /// visible hosts and must never cancel another host's request this way.
    func focus(on urls: [URL], maxPixel: Int) async {
        guard !closed, !Task.isCancelled else { return }
        window = urls.map {
            PluginResourceRegistry.shared.request(for: $0).cacheKey(maxPixel: maxPixel)
        }
        let keep = Set(window)
        kickoff?.cancel()
        prepared = prepared.filter { keep.contains($0.key) }
        for key in Array(preparing.keys) where !keep.contains(key) {
            preparing.removeValue(forKey: key)?.task.cancel()
        }
        for key in Array(inFlight.keys) where !keep.contains(key) {
            deliveries[key] = nil
            inFlight.removeValue(forKey: key)?.cancel()
        }
        // Let the foreground request get a head start, and skip intermediate
        // windows while the reader is rapidly scrubbing through a book.
        kickoff = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            await self?.prefetch(Array(urls.dropFirst()), maxPixel: maxPixel)
        }
        await prefetchScheduler.cancel()
    }
    // Split the existing 128 MiB cache allowance between full pages and lookahead.
    private var pages = RemotePageStore(maxBytes: 104 * 1024 * 1024)
    private var inFlight: [String: Task<DisplayImage?, Never>] = [:]
    private lazy var prefetchScheduler = RemotePrefetchScheduler { [weak self] url, maxPixel in
        guard let self else { return }
        let request = PluginResourceRegistry.shared.request(for: url)
        await self.prepare(request, maxPixel: maxPixel)
    }

    private func prepare(_ request: PluginResourceRequest, maxPixel: Int) async {
        let key = request.cacheKey(maxPixel: maxPixel)
        guard !closed, !Task.isCancelled, window.contains(key), prepared[key] == nil,
              !pages.contains(key), inFlight[key] == nil else { return }
        if let running = preparing[key] { _ = await running.task.value; return }
        let fetch = self.fetch
        let id = UUID()
        let emit: @Sendable (DisplayImage) -> Void = { [weak self] image in
            Task { await self?.forwardScan(image, key: key, preparation: id) }
        }
        let task = Task<Prepared?, Never>.detached(priority: .utility) {
            guard !Task.isCancelled, let bytes = try? await fetch(request, maxPixel, emit),
                  !Task.isCancelled, let image = autoreleasepool(invoking: {
                      ImageLoader.decodeDisplay(data: bytes, maxPixel: min(768, maxPixel))
                  }) else { return nil }
            return Prepared(bytes: bytes, image: image)
        }
        preparing[key] = Preparation(id: id, task: task)
        let value = await task.value
        guard preparing[key]?.id == id else { return }
        preparing[key] = nil
        guard !closed, let value, inFlight[key] == nil, !pages.contains(key) else { return }
        prepared[key] = value
        for candidate in window.reversed() where preparedBytes > 24 * 1024 * 1024 {
            prepared[candidate] = nil
        }
    }

    private func forwardScan(_ image: DisplayImage, key: String, preparation: UUID) async {
        guard preparing[key]?.id == preparation, let id = deliveries[key]?.id else { return }
        await publish(image, key: key, id: id)
    }

    /// How many times to (re)try fetching a page before giving up. Streamed pages routinely fail
    /// transiently under a burst of requests or a flaky connection, but succeed on a retry — so we
    /// keep trying (with backoff) rather than flashing "couldn't load" for a page that will load.
    private static let maxAttempts = 3

    func image(for url: URL, maxPixel: Int, preview: PagePreviewHandler? = nil) async -> DisplayImage? {
        await load(PluginResourceRegistry.shared.request(for: url), maxPixel: maxPixel, preview: preview)
    }

    func image(for request: PluginResourceRequest, maxPixel: Int) async -> DisplayImage? {
        await load(request, maxPixel: maxPixel)
    }

    private func load(_ request: PluginResourceRequest, maxPixel: Int,
                      preview: PagePreviewHandler? = nil) async -> DisplayImage? {
        guard !closed, !Task.isCancelled else { return nil }
        let key = request.cacheKey(maxPixel: maxPixel)
        pages.demand(key)
        if let hit = pages.image(for: key) {
            OnlinePageMetrics.totals.withLock { $0.fullHits += 1 }
            ReaderPerformance.event("remote_page_cache hit")
            return hit
        }
        if let running = inFlight[key] {
            ReaderPerformance.event("remote_page_cache coalesced")
            if let preview {
                if let image = deliveries[key]?.preview { await preview(image) }
                else { deliveries[key]?.listeners.append(preview) }
            }
            let result = await running.value
            return closed ? nil : result
        }
        let ready = prepared.removeValue(forKey: key)
        let pending = preparing[key]?.task
        OnlinePageMetrics.totals.withLock {
            if ready != nil { $0.preparedHits += 1 }
            else if pending != nil { $0.waiting += 1 }
            else { $0.cold += 1 }
        }
        ReaderPerformance.event(ready != nil ? "remote_page_cache prepared" :
            pending != nil ? "remote_page_cache preparing" : "remote_page_cache miss")
        let startedAt = ReaderPerformance.now()
        let fetch = self.fetch
        var delivery = Delivery()
        if let preview { delivery.listeners.append(preview) }
        deliveries[key] = delivery
        let id = delivery.id
        let emit: @Sendable (DisplayImage) -> Void = { [weak self] image in
            Task { await self?.publish(image, key: key, id: id) }
        }
        let task = Task<DisplayImage?, Never>.detached(priority: .userInitiated) { [weak self] in
            let warm: Prepared?
            if let ready { warm = ready } else { warm = await pending?.value }
            if let warm, !Task.isCancelled {
                await self?.publish(warm.image, key: key, id: id)
                guard !Task.isCancelled else { return nil }
                if let image = autoreleasepool(invoking: { ImageLoader.decodeDisplay(data: warm.bytes, maxPixel: maxPixel) }) {
                    return image
                }
            }
            for attempt in 0..<Self.maxAttempts {
                if Task.isCancelled { return nil }
                do {
                    let data = try await fetch(request, maxPixel, emit)
                    try Task.checkCancellation()
                    if let image = autoreleasepool(invoking: { ImageLoader.decodeDisplay(data: data, maxPixel: maxPixel) }) { return image }
                } catch let error as PluginResourceError {
                    if !error.retryable { return nil }
                } catch { return nil }
                // Transient failure (network error, non-2xx, or partial/corrupt decode) — wait a
                // little (increasing, capped) and try again.
                if attempt < Self.maxAttempts - 1 {
                    do { try await Task.sleep(for: .milliseconds(min(1200, 300 * (attempt + 1)))) } catch { return nil }
                }
            }
            return nil
        }
        inFlight[key] = task
        let img = await task.value
        // A fast jump away and back may have started a newer transfer for this key.
        guard deliveries[key]?.id == id else { return nil }
        ReaderPerformance.metric(
            "remote_page_load",
            milliseconds: ReaderPerformance.milliseconds(since: startedAt)
        )
        inFlight[key] = nil
        deliveries[key] = nil
        guard !closed else { return nil }
        if let img { pages.insert(key, img) }
        return img
    }

    func prefetch(_ urls: [URL], maxPixel: Int) async {
        guard !closed, !Task.isCancelled else { return }
        let targets = urls.prefix(6).filter {
            let key = PluginResourceRegistry.shared.request(for: $0).cacheKey(maxPixel: maxPixel)
            return !pages.contains(key) && inFlight[key] == nil && prepared[key] == nil
        }
        await prefetchScheduler.setTarget(targets, maxPixel: maxPixel)
        ReaderPerformance.event(
            "remote_page_cache prefetch_target=\(targets.count)"
        )
    }

    func cancelPrefetch() async {
        kickoff?.cancel()
        await prefetchScheduler.cancel()
        ReaderPerformance.event("remote_page_cache prefetch_cancelled")
    }
}
