import AppKit
import Observation

/// The collection screen owns one open request. Cancelling it also clears the progress UI.
@MainActor
@Observable
final class CollectionItemOpener {
    @ObservationIgnored private var openTask: Task<Void, Never>?
    private(set) var opening = false
    var openError: String?
    var failedItem: CollectionItem?

    func cancel() {
        openTask?.cancel()
        openTask = nil
        opening = false
    }

    func open(_ item: CollectionItem, router: AppRouter, library: LibraryModel, catalogs: CatalogAggregator) {
        openError = nil
        failedItem = nil
        cancel()
        switch item.kind {
        case .online:
            if let url = router.downloadedURL(for: item) {
                router.openDownloadedURL(url, title: item.title, origin: .collections)
                return
            }
            opening = true
            openTask = Task { @MainActor [weak self] in
                do {
                    if item.remoteComic == nil && item.openingPluginID(in: catalogs.pluginStore.plugins) == nil && !catalogs.loadedOnce {
                        await catalogs.loadRoots()
                    }
                    try Task.checkCancellation()
                    let candidates = catalogs.comics + BrowseState.shared.stack.flatMap(\.comics)
                    let action = try await CollectionOpening.resolve(item, candidates: candidates,
                        plugins: catalogs.pluginStore.plugins) { plugin, url in
                            try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url)
                        }
                    try Task.checkCancellation()
                    switch action {
                    case .comic(let comic): try await PluginComicOpener.open(comic, router: router, origin: .collections)
                    case .catalog(let catalog): PluginComicOpener.showCatalog(catalog, router: router, origin: .collections)
                    case .website(let url): NSWorkspace.shared.open(url)
                    }
                } catch {
                    if !Task.isCancelled {
                        self?.failedItem = item
                        self?.openError = error.localizedDescription
                    }
                }
                if !Task.isCancelled { self?.opening = false; self?.openTask = nil }
            }
        case .library:
            guard let p = item.path, FileManager.default.fileExists(atPath: p) else {
                openError = "The local comic could not be found. It may have been moved or deleted. Restore the file or add its new location to this collection."
                return
            }
            router.openComic(ReadingListSupport.comic(at: p, library: library), origin: .collections)
        }
    }

}
