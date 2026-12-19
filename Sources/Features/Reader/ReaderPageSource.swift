import Foundation

/// Describes where reader pages come from.
///
/// Keeping this as a type instead of a Boolean remoteMode makes the loading pipeline explicit
/// and gives future sources (OPDS/WebDAV/Komga/etc.) a single extension point.
enum ReaderPageSource: Sendable {
    case local(streamer: ArchiveStreamer?)
    case remote
    case offline(pages: [URL: URL])

    var isRemote: Bool {
        if case .remote = self { return true }
        return false
    }

    func localURL(for url: URL) -> URL? {
        if case .offline(let pages) = self { return pages[url] }
        return url.isFileURL ? url : nil
    }

    /// Load one visible page from the current reader source.
    func loadVisiblePage(
        primary: URL,
        maxPixel: Int,
        cache: ImageCache
    ) async -> DisplayImage? {
        switch self {
        case .remote:
            return await RemotePageCache.shared.image(for: primary, maxPixel: maxPixel)

        case .offline(let pages):
            guard let local = pages[primary] else { return nil }
            return await cache.image(for: local, maxPixel: maxPixel)

        case .local(let streamer):
            return await loadLocalPage(
                primary,
                streamer: streamer,
                cache: cache,
                maxPixel: maxPixel
            )
        }
    }

    func prefetch(
        _ urls: [URL],
        maxPixel: Int,
        cache: ImageCache
    ) async {
        switch self {
        case .remote:
            await RemotePageCache.shared.prefetch(urls, maxPixel: maxPixel)

        case .offline(let pages):
            await cache.prefetch(urls.compactMap { pages[$0] }, maxPixel: maxPixel)

        case .local(let streamer):
            guard let streamer else { await cache.prefetch(urls, maxPixel: maxPixel); return }
            // Begin decoding each ready neighbor immediately instead of waiting for every
            // archive extraction. Extraction remains serialized inside the streamer.
            await withTaskGroup(of: Void.self) { group in
                let targets = await cache.preparePrefetch(Array(urls.prefix(3)))
                for url in targets {
                    guard !Task.isCancelled else { break }
                    guard await streamer.ensure(url), !Task.isCancelled else { continue }
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        _ = await cache.preload(url, maxPixel: maxPixel)
                    }
                }
            }
        }
    }

    func cancelPrefetch() async {
        if isRemote {
            await RemotePageCache.shared.cancelPrefetch()
        }
    }

    private func loadLocalPage(
        _ url: URL,
        streamer: ArchiveStreamer?,
        cache: ImageCache,
        maxPixel: Int
    ) async -> DisplayImage? {
        _ = await streamer?.ensure(url)
        return await cache.image(for: url, maxPixel: maxPixel)
    }
}
