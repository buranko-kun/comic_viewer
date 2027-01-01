# Architecture Guide

This document records the current architectural direction for Comic Viewer. It is intentionally incremental: preserve working behavior and extract boundaries when they reduce coupling or improve testability.

## Current shape

- Two application targets: macOS (`Sources`) and iOS (`iOS`).
- `Shared/` contains API contracts, fixtures, and the reading activity and position rules compiled into both apps.
- The macOS app uses feature folders within one application target. XcodeGen discovers sources recursively except for explicitly excluded optional integrations.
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
- **Integrations:** source plugins, plus optional Notion and torrent adapters.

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

## Cross-platform reading

The Mac reader and iOS reader supply visible-page samples to `Shared/ReadingActivity.swift`. A sample adds at most one second. Reading qualifies at 30 seconds or at 10 seconds across at least three distinct pages. The desktop sync endpoint applies the same threshold to incoming totals. Both platforms use zero-based positions for resume and sync. Keep the local library's one-based display conversion at the boundary.

## Task ownership

- The continuous reader coordinator cancels page tasks and releases hosted views and notification observers when dismantled. Decodes shared by other readers can finish independently.
- The download delegate uses a lock to hand off its staged file or clean up a failure exactly once. After handoff the transfer service owns cleanup.
- The iOS progress writer sends sequence-numbered updates. Acknowledgements must match both the connection generation and the pending sequence. A disconnected writer leaves its row available for retry.

## Audit and profiling

Run `node tools/audit-architecture.mjs` from the checkout with Node 22 and Git. The [Phase 20 review](audits/architecture-phase-20.md) records the inventory, native profiling procedure and remaining work.

## Guardrails

- Preserve existing persisted formats and migration behavior.
- Avoid changing reader behavior, archive semantics, or catalog ordering as a side effect of structural work.
- Make one bounded architectural change per pull request.
- Run the relevant test scheme before merging; do not describe a change as verified if CI has not run.

## Reader memory and concurrent saves

The local reader replaces its decoded cache on open and cancellation.
It keeps up to three pages within 64 MiB, allowing one oversized page alone.
Continuous hosts handle adjacent pages instead of starting a second prefetch.
The remote decoded page store has a separate 128 MiB budget.
This budget excludes mounted views, in-flight decodes and remote images.
ReaderProfileTests reports sampled process RSS, cache cost and native drawing
for 20 and 100 generated pages. To profile a local comic on a Mac, set
COMIC_VIEWER_PROFILE_CBZ in the Xcode Test action to an absolute CBZ path
and run testSustainedCBZReading. The test reads up to 100 pages of a temporary
copy. Use a book with at least two pages and leave the path out of shared schemes.

The server injects one SharingLibrary into both route sets. Its online catalog
belongs to that server. Reader, format, cover, chapter, reset and server updates
use ComicStateFiles.transaction for synchronous changes to a single state file.
The locks coordinate participating writers in one process. Desktop annotation
saves preserve newer versioned phone progress until local navigation resumes.

## Standalone app memory

Run `python3 tools/profile-app-memory.py /path/to/ComicViewer.app/Contents/MacOS/ComicViewer`
on a Mac with a Debug build and a clean test account. The script launches the
application twice. Each run reads the same generated 20-page PNG archive five
times. The model run stays on the library screen and the visible run goes
through normal reader navigation. Both record RSS, malloc bytes in use,
estimated decoded cache costs, and weakly tracked DisplayImage lifetimes.
These counters overlap. Do not add them together or equate a live Swift value
with a framework-owned bitmap. Samples are snapshots, not allocation peaks.
The workflow checks that the reader drops its pages, key and local cache on
close and that presented page values are gone after settling.

## Library ownership after phases 21–23

LibraryModel publishes roots, comics, scan status and home snapshots. Each
instance owns a LibraryDirectoryBrowser, LibraryRootMonitor, LibraryCovers
and LibraryArchiveConversion. A change to folders, comics or directory
children invalidates the browser's prepared index and physical listings.
Search results never populate the physical listing cache. Folder watchers
coalesce changes independently of the archive conversion preference.

LibraryChapterResolver and LibraryReadingShelves use the model's reading
state. LibraryView coordinates filtering, keyboard focus and grid selection.
LibraryChapterGrid owns chapter loading and editing. LibraryToolbar receives
the folder counts already computed for the grid. LibraryHomeShelves and
LibraryDialogs keep shelf preferences and dialog presentation separate.
Each LibraryView owns its dialog state. Recycled menus receive the originating
library and router explicitly.

Collections and plugin settings resolve plugins through the injected
catalog aggregator. Storage scans and metadata refreshes receive the library
from the settings environment. Run node tools/audit-architecture.mjs to
track explicit global store references across the macOS application.

## Memory, navigation and background work

The macOS environment supplies a single injectable thumbnail cache to Home, Library,
the chapter browser and the reader. The root observes macOS memory pressure and
the active reader generation. The latter matters because each book owns a new page cache.

| Mode | Local covers | Remote covers | Reader neighbors |
| --- | ---: | ---: | --- |
| Browsing, normal pressure | 96 MiB | 64 MiB | Session-dependent |
| Reading, normal pressure | 24 MiB | 16 MiB | Normal prefetch |
| Warning | 8 MiB | 8 MiB | Suppressed |
| Critical | 0 MiB | 0 MiB | Suppressed |

These limits cover decoded cache entries. Views can still own visible images. Decoding,
archive work, other stores and system frameworks contribute additional memory. Returning
to normal raises the limits and allows demand-driven refill. The active reader retains
its requested page when other entries are evicted.

Local opens prepare page keys, saved state and bookmarks away from the main actor.
Only the current generation may publish the result. The reader builds its chapter entries
and timeline markers when the source or annotations change. Section commands persist the
final navigation snapshot once after grouped changes.

Routine reader saves run on a worker with a value snapshot. The transaction rereads the
latest state under the existing file lock so that phone progress and cover changes survive.
A revision prevents an older completion from clearing a newer pending save. Close, reset,
relocation and explicit flush synchronize with an outstanding transaction. These boundaries
can still block on slow storage. In torrent-enabled builds, seed file changes run in order on a separate serial queue
and drain at application termination.

### Development storage

Use a stable external DerivedData directory per build configuration. Reuse it across
feature work. Put screenshots and hand-written notes outside cache directories. After a
profiling session, verify exported measurements before deciding whether to keep the raw trace.
Keep the most recent verified rollback app. Review older snapshots individually before removal.

Run `python3 tools/build_storage.py` to report project-local storage. With Xcode and builds
closed, `--clean-caches` removes only recognized untracked Xcode cache directories under
`build/` with a parent info.plist. It leaves products, checkouts, review images, backups and
user data alone. No cleanup runs on launch or on a schedule.

## Optional service boundaries

The default XcodeGen spec excludes Notion and torrent implementations and their
test files. The generation helper adds each selection to the app and test targets
with `ENABLE_NOTION` or `ENABLE_TORRENTS`. These flags guard the feature entry
points, including lifecycle, reading events, menus, settings and diagnostics.
The companion and OPDS server use the shared Keychain interaction policy.
Application test-host detection is independent of either optional integration.
