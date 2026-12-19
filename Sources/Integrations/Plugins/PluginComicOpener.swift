import AppKit

/// Resolves an online catalog item into an app route or a direct reader session.
/// Shared by Browse, Search, and Collection screens.
@MainActor
enum PluginComicOpener {
    static func open(_ comic: RemoteComic, router: AppRouter, origin: AppRouter.ReaderOrigin = .browse,
                     startIndex: Int? = nil) async throws {
        if openDownloaded(comic, router: router, origin: origin, startIndex: startIndex) { return }
        guard let url = comic.pageURL else { return }
        if comic.canRead, let offline = OfflineComicStore.shared.entry(for: comic) {
            let readingComic = OfflineComicStore.shared.readingComic(for: offline)
            RemoteReadingHistory.shared.record(readingComic)
            router.openComic(readingComic, origin: origin, startIndex: startIndex)
            return
        }
        guard let id = comic.sourceID, let plugin = SourcePluginStore.shared.plugin(id: id), plugin.enabled else {
            NSWorkspace.shared.open(url)
            return
        }
        if comic.opensCatalog {
            let catalog = try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url)
            try Task.checkCancellation()
            showCatalog(catalog, router: router, origin: origin)
        } else if comic.canRead {
            let resources = try await SourcePluginRuntime.shared.pageResources(for: plugin, comic: comic)
            let pages = resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }
            try Task.checkCancellation()
            guard !pages.isEmpty else { throw SourcePluginRuntime.PluginError.invalidResult }
            let readingComic = Comic(url: url, series: comic.series ?? comic.title, isArchive: false,
                                     coverURL: plugin.capabilities?.contains("first-page-covers") == true ? pages.first : (comic.coverRequest.map { PluginResourceRegistry.shared.boundURL(for: $0) } ?? pages.first), pageCount: pages.count,
                                     progress: nil, chapterCount: 0, metaTitle: comic.title,
                                     tooltip: comic.description, remotePages: pages, onlineIdentity: comic.onlineIdentity)
            RemoteReadingHistory.shared.record(readingComic)
            router.openComic(readingComic, origin: origin, startIndex: startIndex)
        } else { NSWorkspace.shared.open(url) }
    }

    @discardableResult
    static func openDownloaded(_ comic: RemoteComic, router: AppRouter,
                               origin: AppRouter.ReaderOrigin = .browse, startIndex: Int? = nil) -> Bool {
        guard let url = router.downloadedURL(for: CollectionItem(remote: comic)) else { return false }
        router.openDownloadedURL(url, title: comic.title, origin: origin, startIndex: startIndex)
        return true
    }

    static func showCatalog(_ catalog: RemoteCatalog, router: AppRouter, origin: AppRouter.ReaderOrigin) {
        if case .onlineSearch = origin {
            BrowseState.shared.beginExternal(catalog, returningTo: .onlineSearch)
        } else if case .collections = origin {
            BrowseState.shared.beginExternal(catalog, returningTo: .collections)
        } else if case .home = origin {
            BrowseState.shared.beginExternal(catalog, returningTo: .library)
        } else {
            BrowseState.shared.push(catalog)
        }
        router.showOnline()
    }
}
