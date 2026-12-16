# ComicViewer modularization roadmap

Proposal for the macOS and iOS apps at commit `9e65f06`. The first goal is to make a change to saving, filtering or opening a comic predictable across screens. Keep the current app targets, file formats and visible design during the work.

## What the measurements suggest

| Static observation | Implication |
|---|---|
| The Mac has 32,083 Swift lines in 97 files and iOS has 1,695 in 8. The two test targets have 8,130 Swift lines combined. | Start on the Mac. The test line count says little about which user journeys are protected. |
| Collections, ContentView and LibraryView together account for 6,586 lines, about 19.5% of app Swift. | Split along responsibilities. A large file containing several independent views can wait behind a smaller file with competing save paths. |
| Of 1,450 named functions with bodies, the median spans seven lines and five span at least 100. The reader key handler alone spans 206 lines. | Inspect long functions for decisions that belong to different features. Length alone is a poor reason to split a function. |
| 2,934 of 270,035 tokens occur in exact repeats of at least 80 tokens, about 1.1%. | Widespread copying is a low priority. Inconsistent implementations of the same rule deserve more attention. |
| A text search found `LibraryModel.shared` across 21 production files. | Start where a component accepts a library instance and then bypasses it. Avoid a project-wide dependency injection framework. |

The analysis used SwiftParser and SwiftSyntax on tracked Swift files under `Sources` and `iOS`. Function spans include signatures and bodies, including nested closures. Computed properties and anonymous closures are excluded as standalone functions. The repeat scan compared case-sensitive sequences of token text, ignoring comments and spacing, retaining names and literals, and counting covered positions on both sides once. It misses short, renamed and semantically similar blocks. These figures are static indicators. They do not measure test coverage, runtime latency or lines that can be deleted.

## Implementation order

Estimates are rough engineering days for one developer including targeted regression work. Each phase can ship independently. Use separate commits for file moves and behavior changes. Keep the checked-in Xcode project in sync with [project.yml](../project.yml) through XcodeGen.

| Order | Outcome | Impact | Effort |
|---|---|---|---|
| 1 | Collection edits survive relaunch or show a recoverable error | High | 2–4 days |
| 2 | Library and Smart Collections agree on reading status | High | 1–2 days |
| 3 | Library and Search each compute one current result set | High | 3–5 days |
| 4 | Opening a comic and returning to its origin follow one path | High | 3–5 days |
| 5 | Reader shortcuts and menus share commands | Medium to high | 2–4 days |
| 6 | Selected duplicate work is removed and cross-platform contracts are checked | Medium | 1–3 days, as needed |

### 1. Start with collection persistence

[Collections.swift](../Sources/Collections.swift#L337) contains the data model, disk watcher, store, management UI, reading lists, cover selection, download UI and opening logic. The store uses two different save strategies. At lines 394–417 and 448–536, several edits mutate memory and ignore disk errors. Pinning already writes before publishing. Migration can retire the legacy file after a failed individual write.

1. **First pull request** — Extend the [failed pin write scenario](../Tests/SmartCollectionsTests.swift#L257) to rename. Use a temporary directory. Make the destination unwritable, verify an error reaches the caller, restore it, retry and reopen the store. Apply the same write-before-publish rule to rename and pin using one throwing helper.
2. **Second pull request** — Move JSON reads, atomic writes and deletes into a small file-backed component. Keep observation and edit ordering in `CollectionStore`. Update create, add, remove, reorder, reading lists and undo. Register undo only after successful persistence. Write a batch of additions once per collection. Keep edits available for retry and guard against watcher reloads replacing good state after transient read errors.
3. **Third pull request** — Make migration resumable. Retain the old file until every destination is verified. Preserve newer edits if migration restarts. Keep multi-file relocation and its rollback as a separate operation. Move the independent picker, reading-list and download views into their owning feature folders.

**Exit check** — A simulated failure never produces a false success. Reload, retry, undo and redo preserve item order. An interrupted migration loses no entries and introduces no duplicates.

### 2. Give reading status one definition

For page 5 with an unknown total, [Library](../Sources/LibraryView.swift#L403) matches Unread only. A [saved Smart Collection](../Sources/SmartCollections.swift#L34) matches both Unread and In Progress. Page 1 of a one-page issue can also match both Unread and Completed. These differences follow directly from the predicates.

Introduce a pure `ReadingStatus` derived from optional `ComicProgress`. The precedence is completed when a known total has been reached, then in progress after page one even with an unknown total, otherwise unread. Keep the [Continue Reading threshold](../Sources/SmartCollections.swift#L755), recent activity qualification, shelf limits and dismissals as separate presentation rules. This rule is implemented in `Sources/ReadingStatus.swift` and now drives Library filters, saved and built-in Smart Collections, Home snapshot shelves, series completion counts and the completed badge. Tests cover missing progress, first page, one-page issues, unknown totals, completion and overshoot, and verify Home snapshots and both Smart Collection paths. HomeRecommendationTests passes 9 tests; the full suite passed 379 tests with 2 skipped and 0 failures.

**Exit check** — A single table of examples covers missing progress, the first page, a one-page issue, unknown totals, completion, overshoot and reset. Apply it to Library, built-in and saved collections, the Home snapshot and badges. Keep zero-based server indices distinct from one-based display pages.

### 3. Make each result set authoritative

**Local Library** — The [keyboard handler](../Sources/LibraryView.swift#L245), grid and count separately derive their lists. Filters call `fileExists` and some sorts read dates. First ignore unrelated keys before doing work. Then derive ordered IDs, index by ID and count together. Prepare availability and dates outside the render path. Invalidate when content, availability, progress, sort, filter or query changes. Use the grid's actual column count for arrow navigation. Open a series by its exact group key so a title mentioned in another comic's synopsis cannot enter the group.

**Unified Search** — [OnlineSearchView](../Sources/OnlineSearchView.swift#L241) caches by query and catalog revision while local results live in the view. Library changes refresh the identity index alone. A repeated query can therefore reuse a remote cache entry while local results are stale or missing. Keep the existing [catalog index](../Sources/RemoteCatalog.swift#L167). Give local results their own query and library revision. Derive displayed IDs and count from the same source and hide-owned filters. Cancel superseded work and check revisions before publishing, following [Home's existing pattern](../Sources/LibraryModel.swift#L38).

**Exit check** — Repeating a query after adding a book, switching sources, leaving and returning, and receiving a late catalog batch shows current results and an accurate count. Holding an arrow key triggers zero additional full sorts or file probes for unchanged data. Compare input-to-paint time on the same small and large fixtures before and after. Preserve the existing 18-cover preview followed by 200.

### 4. Separate opening from navigation

[AppRouter](../Sources/RootView.swift#L175) accepts a library, but reading lists, external opens and reader exits still access the global library. Use the supplied library throughout, including [ReadingListSupport](../Sources/Collections.swift#L38). Move [PluginComicOpener](../Sources/SourcePluginDevelopmentView.swift#L6) out of the development screen. Reuse [CollectionOpening](../Sources/Collections.swift#L2256) for legacy saved references. Let one opening workflow resolve downloads, bundles, offline issues, online catalogs or external pages. Keep route history, return context and scroll restoration in the router. Preserve existing reader session and archive ownership.

**Exit check** — Exercise Library, Search, Browse, Collections and a reading list with an isolated library. A completed single download opens directly, a bundle restores its chooser, and a cancelled open cannot navigate later. Back restores the original query, scope, scroll position and selected issue. Start from [ReaderNavigationTests](../Tests/ReaderNavigationTests.swift#L329) and [CatalogTests](../Tests/CatalogTests.swift#L63).

### 5. Simplify reader input

The [key handler](../Sources/ContentView.swift#L1592) combines event eligibility, overlay priority, numeric input, panning and reading commands. Map key events to commands and reuse the existing [menu actions](../Sources/ContentView.swift#L285) for execution and enabled state. Keep text editing, modal windows, chapter grids and pending numbers ahead of normal navigation. Extract the native continuous reader and viewport calculations separately. Keep page loading, cancellation and saving in the existing reader session and state store.

**Exit check** — Keyboard and menu actions agree in paged and continuous modes. Verify right-to-left navigation, zoomed panning, Escape, numeric jumps, rotation overrides and retry. A new shortcut should require one command definition and its input mapping.

### 6. Consolidate selectively

When touching these areas, share torrent registration after file or magnet parsing in [TorrentManager](../Sources/TorrentManager.swift#L169) and response validation for pairing and GET in [ServerClient](../iOS/ServerClient.swift#L46). Preserve source-specific fields and error handling. Check the [Mac JSON responses](../Sources/Server/ComicServerAPI.swift#L14) against [iOS decoding](../iOS/Models.swift#L5) with common fixtures, including missing optional fields and progress round trips.

**Exit check** — Both clients accept the same fixtures. Revisit a shared Swift package only if both targets actually consume the same stable data types or rules and the added build boundary pays for itself.

## Where to stop

Start with feature folders inside the existing targets. Keep views responsible for interaction and rendering, stores responsible for committed state, and pure rules independent of SwiftUI, filesystem access and global services. Pass concrete dependencies where possible. Add an interface when a second implementation or a controlled failure case needs it.

After phase 3, review the number of places touched by a reading-rule change, the failure and retry scenarios, and the measured work per interaction. Continue with the remaining phases in small changes. Avoid a blanket rewrite, arbitrary file-size limits or a separate package for every feature. A new folder alone does not enforce a dependency boundary.

## Phase 1 progress — December 16, 2026

- Collection creation writes its complete initial item list before publishing the collection. Multi-item drops into new collections are committed as one file write.
- Rename, pin, special-role changes and custom-cover changes use persist-before-publish behavior.
- Add, remove, reorder, reading-list edits, undo restoration and library reconciliation write a copy before replacing the observable collection. Multi-item drops now use one commit and return failure if persistence fails, rather than reporting success after partial additions. A failed write keeps the prior in-memory value and records an error for the app-wide alert.
- Delete removes the collection from the visible list only after the file is removed. Failed removal retains the collection and shows the error.
- Legacy migration retains its source file until every per-collection file is written and decoded successfully. A retry can finish into the configured directory.
- Already-valid destinations are preserved during a migration retry, so an edit made after a partial migration cannot be replaced by the older legacy copy.
- Regression cases cover failed writes and retry for rename, pinning, create, delete, and legacy migration.
- Validation passed. The macOS build succeeds and the full test suite ran 376 tests with 2 skipped and 0 failures.
- The collection store has moved to `Sources/CollectionStore.swift`. Reading-list creation, detail, card, and editor views have moved to `Sources/ReadingListViews.swift`. XcodeGen regenerated the project file.
- After those file moves, the focused collection and Home suites passed 27 tests with 0 failures.
- Cover rendering, custom artwork storage, and local and remote cover selection have moved to `Sources/CollectionCoverViews.swift`. The same 27 focused tests pass after this extraction.
- Collection and reading-list models, their persistence-independent helpers, and sort types have moved to `Sources/CollectionModels.swift`. The 27 focused tests pass after this extraction as well.
- Shared download status rendering has moved to `Sources/DownloadOverlay.swift`; FSEvents watching now lives in `Sources/DirectoryWatcher.swift`; and saved collection link resolution has moved to `Sources/CollectionOpening.swift` (also used by the server API).
- Disk access now lives in `Sources/CollectionPersistence.swift`; the observable store owns publication and error state, while the persistence component owns load, atomic write, delete, migration verification, and rollback for multi-file relocation.
- Collection write and read errors now present from `RootView`, so failures triggered by context menus and other screens are visible. Collections keeps its separate source-opening error and recovery flow.
- New reading lists persist their list type in the initial file creation, avoiding a second save that could leave a failed list as an ordinary collection.
- A malformed collection file now leaves the last known good in-memory collection set intact and identifies the damaged file. Successful retry clears that read error. Failed migration remains visible even when existing per-file collections still load.
- Focused Home and Library Organization suites pass 31 tests after these changes. The final full macOS suite passes 380 tests, 2 skipped, 0 failures.

`Collections.swift` is down from about 1,650 lines to 811 lines, with the store, disk persistence, models, sorting, reading-list screens, cover management, download status, filesystem watcher, and saved-link resolution separated. Batch drag/drop reports commit failure, reading-list setup is one write, multi-file relocation rolls back written files on failure, and Undo/Redo preserves order across reload. Focused persistence and organization suites pass 31 tests, and the full macOS suite passes 380 tests with 2 skipped and 0 failures. **Phase 1 exit criteria are met.** Phase 2 (one reading-status definition across Library and Smart Collections) is next in the roadmap.

## Phase 3 progress — December 16, 2026

- Local Library now derives one revisioned result set for filtering, sort order, IDs, lookup, keyboard indexes and visible count. Search is debounced, work runs away from the main actor, and obsolete builds stop on cancellation. Availability and date checks occur in result derivation rather than repeated grid or arrow-key work. Folder issue selection now uses the exact group key.
- Unified Search uses its injected LibraryModel and has independent library/query and catalog/query revisions. Local results refresh when the library changes; in-flight local work is cancelled and late results are rejected. The “in library” identity index is prepared away from rendering. The header count uses the same list as the visible cards.
- Focused LibraryResultSetTests and OnlineSearchTests pass (5 tests). Coverage includes filtering/order consistency, availability, cancellation, identity keys, metadata matching, and remote exclusion. The full macOS suite passes 386 tests with 0 failures and 0 skips.

## Phase 4 progress — December 16, 2026

- Moved `PluginComicOpener` out of the plugin development UI into its own app-level file. It is an opening workflow shared by Browse, Search and Collections, not part of plugin authoring tools.
- Replaced `LibraryModel.shared` inside `AppRouter` with its injected `navigationLibrary` for reading-list page/chapter resolution, external-file lookup, reader refresh, and navigation refresh. This makes isolated-router behavior honor the instance passed to its initializer.
- Downloaded-item matching now goes through the router's injected library. ReadingListSupport accepts an explicit LibraryModel, and Collections, reading-list chapter editing, and download bundle screens pass their environment instance. Added a regression proving saved-path lookup returns the supplied model's comic metadata. Focused navigation, collection-opening and injected-library tests pass 15/15. Existing route restoration, bundle return, adjacent-issue origin, and cancelled-open tests remain green. The full macOS suite passes 385 tests, 2 skipped, 0 failures.

## Phase 5 progress — December 16, 2026

- Extracted a pure `ReaderShortcut` resolver from `ContentView.handleKey`. It maps physical navigation/function keys, layout-aware printable shortcuts, shift rotation, and reading-direction-aware chapter arrows to explicit commands. The reader view executes resolved commands through `executeReaderCommand`; keyboard and context-menu actions for navigation, chapters, rotation, zoom, captions, and chapter-grid access now call the same executor. Number entry and chapter-grid-specific interception retain their existing priority.
- Added mapping tests for RTL/LTR chapter arrows, page navigation, space, menu shortcut keys, shift rotation and unknown keys. Focused shortcut tests pass 2/2. Full macOS suite passes 387 tests, 2 skipped, 0 failures.

### Phase 5 continuous reader extraction

- Moved the native virtualized reader and its AppKit document, scroll view, and recycled page hosts from `ContentView.swift` into `ContinuousComicReader.swift`.
- Extracted the page layout calculations into `ContinuousReaderPageMetrics`: aspect-ratio sizing, binary-search page lookup, visible-page overscan, anchor restoration, and bounded pending jumps.
- Focused layout and reader-navigation tests pass 11/11. The full macOS suite passes 392 tests, 2 skipped, 0 failures. Keyboard and menu navigation now share command execution; number entry and continuous-page loading/cancellation remain owned by the existing reader session.

## Phase 6 progress — December 16, 2026

- Added `Shared/SharingModels.swift`, compiled directly into both app targets, and removed the duplicate iOS Codable declarations. This remains a source-level boundary; no package or dependency was added.
- Shared JSON fixtures cover library, pages, collections and pairing responses, including absent optional fields and zero-based progress. Both Mac and iOS tests decode these fixtures and round-trip progress unchanged. iOS simulator suite passes 5 tests with 1 environment skip.
- The Mac's live TLS integration test now decodes actual ping, pairing, library and collection endpoint responses with the same shared models, proving server output matches the client contract. Mac torrent-file and magnet imports now use one post-parse registration path.
- `ServerClient` now applies one HTTP status/error validation policy to pairing, JSON GET, progress POST and image responses while preserving image size limits. The full Mac suite passes 389 tests, 2 skipped, 0 failures. No shared Swift package is justified by these contract types alone.

## Roadmap completion — December 16, 2026

All six implementation phases are complete and pushed to `main`. The delivered work keeps the current app targets and file formats, adds no dependencies, and favors focused source boundaries over a package rewrite.

- Phase 1: collection persistence (`125a008`, `0a92521`, `a0c3543`)
- Phase 2: unified reading status (`ff09f0c`)
- Phase 3: authoritative Library and Search result sets (`7f66ec1`)
- Phase 4: injected-library navigation and opening (`402ab9e`)
- Phase 5: shared reader commands and continuous reader extraction (`51dfb10`, `ed81c49`, `5d63c91`)
- Phase 6: shared mobile API contracts and response handling (`c0cae66`)

Final verification: macOS suite 392 passed, 2 skipped, 0 failures; iOS simulator suite 5 passed, 1 environment-dependent skip, 0 failures. The phase 3 work moves filtering, sorting and availability checks off the render path and cancels stale requests. The project has no input-to-paint benchmark harness, so those structural changes are verified with result-set, cancellation and responsiveness-oriented tests rather than a before/after UI latency number.
