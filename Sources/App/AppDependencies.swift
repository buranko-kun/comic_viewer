import Foundation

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
        collections: .shared
    )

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
                try JSONEncoder().encode(state).write(to: CentralStore.stateURL(for: key), options: .atomic)
            },
            rescan: { library.rescan() },
            open: { model.open(urls: [$0], startIndex: $1) }
        )
    }

    let model: AppModel
    let router: AppRouter
    let library: LibraryModel
    let collections: CollectionStore

    init(
        model: AppModel,
        router: AppRouter,
        library: LibraryModel,
        collections: CollectionStore
    ) {
        self.model = model
        self.router = router
        self.library = library
        self.collections = collections
    }
}
