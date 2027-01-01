import Foundation
import SwiftUI

/// The macOS application's composition boundary.
///
/// The initial graph deliberately reuses the existing process-wide stores. Creating fresh
/// instances here would create competing directory watchers and independent in-memory snapshots
/// over the same persisted data. As feature workflows become injectable, this type is the place
/// to wire their explicit collaborators.
@MainActor
final class AppDependencies {
    static let shared = AppDependencies(
        model: .shared,
        router: .shared,
        library: .shared,
        collections: .shared,
        downloads: .shared,
        catalogs: .shared
    )

    static func sharingLibrary() -> SharingLibrary {
        SharingLibrary(library: { LibraryModel.shared },
            collections: { CollectionStore.shared.collections },
            flush: { key in
                let model = AppModel.shared
                if model.currentComicKey == key { model.flushCurrentState() }
            })
    }

    static func downloadServices() -> DownloadManager.Services {
        // Resolve the reader and library on use. Constructing a queue alone should not start watchers.
        DownloadManager.Services(
            offline: .shared,
            destination: .shared,
            libraryFolder: { LibraryModel.shared.downloadFolder(forTitle: $0) },
            rescan: { LibraryModel.shared.rescan() },
            removed: { entry, pages in
                Task { for page in pages { await ThumbnailCache.shared.invalidate(page) } }
                resumeStreaming(entry, model: .shared)
            },
            notify: { AppNoticeCenter.shared.show($0) },
            resources: { comic in
                guard let id = comic.sourceID, let plugin = SourcePluginStore.shared.plugin(id: id),
                      plugin.enabled else { throw OfflineComicStore.StoreError.invalidIssue }
                return try await SourcePluginRuntime.shared.pageResources(for: plugin, comic: comic)
            },
            mirrors: { await MirrorStore.shared.mirrors(forLink: $0) }
        )
    }

    private static func resumeStreaming(_ entry: OfflineComicStore.Entry, model: AppModel) {
        let comic = entry.comic
        guard let url = comic.pageURL, model.currentComicKey == comic.readingKey else { return }
        let pages = entry.resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }
        model.openRemote(Comic(url: url, series: comic.series ?? comic.title,
            isArchive: false, coverURL: comic.coverURL, pageCount: pages.count,
            progress: nil, chapterCount: 0, metaTitle: comic.title, tooltip: nil,
            remotePages: pages, onlineIdentity: comic.onlineIdentity), startIndex: model.index)
    }

    static func archiveEditor(model: AppModel, library: LibraryModel) -> ReaderArchiveEditor {
        let sessions = ArchiveSessionManager.shared
        return ReaderArchiveEditor(
            paths: { await sessions.entryPaths(for: $0, in: $1) },
            preserveCover: { await ArchiveCover.preserveThumbnail(for: $0) },
            closeSession: { archive in
                model.flushCurrentState()
                let state = CentralStore.loadState(forKey: CentralStore.key(for: archive)) ?? ComicState()
                await sessions.remove(archive)
                return state
            },
            trim: { try await ArchiveChapterEditor.trim(archive: $0, removing: $1) },
            copyCover: { ArchiveCover.copyPreservedThumbnail(from: $0, to: $1) },
            save: { state, key in
                try ComicStateFiles().save(state, forKey: key)
            },
            rescan: { library.rescan() },
            open: { model.open(urls: [$0], startIndex: $1) }
        )
    }

    let model: AppModel
    let router: AppRouter
    let library: LibraryModel
    let collections: CollectionStore
    let downloads: DownloadManager
    let catalogs: CatalogAggregator
    let thumbnails: ThumbnailCache

    init(
        model: AppModel,
        router: AppRouter,
        library: LibraryModel,
        collections: CollectionStore,
        downloads: DownloadManager,
        catalogs: CatalogAggregator,
        thumbnails: ThumbnailCache = .shared
    ) {
        self.model = model
        self.router = router
        self.library = library
        self.collections = collections
        self.downloads = downloads
        self.catalogs = catalogs
        self.thumbnails = thumbnails
    }
}

private struct ThumbnailCacheKey: EnvironmentKey {
    static let defaultValue = ThumbnailCache.shared
}

extension EnvironmentValues {
    var thumbnails: ThumbnailCache {
        get { self[ThumbnailCacheKey.self] }
        set { self[ThumbnailCacheKey.self] = newValue }
    }
}

extension View {
    @MainActor func appEnvironment(_ app: AppDependencies) -> some View {
        environment(app.model).environment(app.router).environment(app.library)
            .environment(app.collections).environment(app.downloads)
            .environment(app.catalogs)
            .environment(\.thumbnails, app.thumbnails)
    }
}

extension DownloadManager {
    convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, services: AppDependencies.downloadServices())
    }
}
