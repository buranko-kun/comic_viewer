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
