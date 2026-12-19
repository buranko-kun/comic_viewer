# Architecture Guide

This document records the current architectural direction for Comic Viewer. It is intentionally incremental: preserve working behavior and extract boundaries when they reduce coupling or improve testability.

## Current shape

- Two application targets: macOS (`Sources`) and iOS (`iOS`).
- Shared API contracts and fixtures live under `Shared/`.
- The macOS app uses feature folders within one application target. XcodeGen discovers sources recursively.
- `Sources/App` owns app composition and navigation. `Features` groups Reader, Library, Browse, Collections, Downloads and Settings.
- `Core` holds models, persistence and performance instrumentation. `Services` handles images, networking and archives.
- `Integrations` contains Notion, plugins and torrents. `Server`, `SharedUI` and `Diagnostics` contain sharing, reusable controls and command-line checks.
- Observable application models coordinate state; SwiftUI views still own some substantial workflows.
- Several process-wide stores remain accessible through `.shared`.

## Composition root

Both macOS scenes use `appEnvironment` to supply the model, router, library, collections, downloads and catalogs from `AppDependencies`. Views read individual stores with typed SwiftUI environment properties. AppKit's recycled cells host independent SwiftUI trees, so the grid forwards the stores its cards need.

The catalog aggregator owns references to its source and plugin stores. Download views use the queue's destination and offline store. `DownloadManager.Services` supplies cross-feature effects such as library rescans and restoring a streamed issue after removing its offline copy. Tests can substitute these effects without touching the live reader.

This is a first step, not a claim that singleton coupling has been eliminated. Existing `.shared` access remains in legacy call sites so this change does not silently create duplicate stores or alter runtime behavior.

### Dependency rules

1. Construct and connect application-wide dependencies at the composition boundary.
2. Prefer passing dependencies through initializers over looking them up from feature code.
3. Keep `.shared` access at compatibility boundaries while migrating callers incrementally. Do not introduce a second instance of a file-backed store merely to avoid a singleton.
4. A feature should depend on the narrowest collaborator it needs, not on the entire application.
5. Dependencies should point inward: UI -> feature coordination -> domain/service logic -> persistence or transport. Lower-level code must not import or call UI.
6. Avoid circular feature dependencies. Move genuinely shared rules into a small domain type rather than having features call one another.

## Feature boundaries

The intended conceptual areas are:

- **Library:** discovery, folder hierarchy, local metadata and library browsing state.
- **Reader:** page presentation, reading session, navigation commands and archive editing operations.
- **Collections:** user collections, reading lists and collection persistence.
- **Online:** catalog aggregation, source browsing and search.
- **Downloads:** download queue and offline availability.
- **Sharing:** desktop server, API contracts and mobile client.
- **Integrations:** Notion and source-plugin adapters.

These are responsibility boundaries first. They do not need to become Swift packages or separate Xcode targets immediately.

## View responsibilities

SwiftUI views should own presentation and transient interaction state. Extract a workflow when a view coordinates multiple services, performs file mutation, implements retry/cancellation policy, or contains logic that can be tested without rendering UI.

Do not split files solely to reduce line counts, and do not add a ViewModel for every small view.

## Routing and reading

`AppRouter` owns screen transitions and return destinations. `ReaderCoordinator` handles reader operations, including opening comics and synchronizing progress with the library. `ReadingListCoordinator` prepares chapter ranges, tracks list progress and invalidates pending opens when the user leaves. The router checks the prepared entry before changing screens.

## Persistence and transport

`ComicStateFiles` owns per-comic file naming, JSON encoding and atomic writes. The reader handles debouncing and legacy sidecars, the library handles reset policy, and the server validates incoming progress versions. `NavigationStore` keeps saved routes and collection queries separate from comic state.

`DownloadManager` owns the queue, mirror selection and retries across mirrors. `CompletedDownloadStore` persists destinations and checks whether their volumes are available. `FileDownloadService` stages and validates files on its own actor. Keep the same offline store and remote history when constructing the reader and library so an issue resolves consistently across both.

- Keep file format, migration, and atomic-write details behind persistence collaborators.
- Keep HTTP and authentication details behind API clients.
- Keep simple presentation preferences lightweight (`@AppStorage` is appropriate).
- Do not introduce a generic repository protocol unless there are multiple implementations or a meaningful test seam.

## Concurrency

- Keep UI-observed mutable state on the main actor.
- Move expensive pure computation and filesystem traversal off the main actor.
- Give long-running tasks a clear owner and cancellation lifecycle.
- Use revision/generation checks when publishing results that may have become stale.
- Avoid detached tasks for work that needs actor-isolated mutable state.

## Testing and CI

- Test pure domain logic without constructing the application.
- Test feature coordinators with injected collaborators.
- Keep filesystem tests on temporary directories.
- Run both macOS and iOS test schemes in CI.
- Treat manual performance observations separately from automated correctness tests.

## Incremental refactoring order

1. Establish and use the app composition root.
2. Replace hidden global lookups in core workflows with explicit collaborators, starting with `LibraryModel` and reader/archive operations.
3. Separate Notion transport, credentials, synchronization and presentation.
4. Extract reader archive-editing workflows from `ContentView`.
5. Organize source files by feature once ownership is clear.
6. Consider local Swift packages only where a real compilation or dependency boundary exists.

## Guardrails

- Preserve existing persisted formats and migration behavior.
- Avoid changing reader behavior, archive semantics, or catalog ordering as a side effect of structural work.
- Make one bounded architectural change per pull request.
- Run the relevant test scheme before merging; do not describe a change as verified if CI has not run.
