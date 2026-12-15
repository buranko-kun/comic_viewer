# ComicViewer UI Performance Audit

**Baseline:** `main` at `1fcf4110d316a360ff806f5e3ed529a764363061` (2026-10-07; verified against `buranko-kun/comic_viewer` remote branch). Source references below use this commit, not the modified working tree.

## Executive summary

The leading source-level explanation for the UI feeling slower than necessary is repeated work on navigation and rendering, rather than a demonstrated slow view framework or a measured CPU hotspot. Returning to Home and returning from a reader opened from Home or a folder starts a recursive library rescan. Folder contents are regrouped by walking the full in-memory library, and several sort modes do filesystem or saved-state lookups from sort comparators that run while SwiftUI evaluates view data. Home smart shelves also derive and render potentially library-sized item arrays in eager horizontal stacks.

The three highest-priority opportunities are:

1. **Stop rescanning unchanged library roots on ordinary Back/Home navigation.** Preserve the required progress refresh after reading with a targeted state update or a dirty/refresh policy, and retain explicit refresh and external-change correctness.
2. **Move repeated folder grouping and sorting out of render-time computed properties.** Key cached/indexed results by library revision, path, filter, and sort; invalidate only when those inputs change.
3. **Remove synchronous metadata reads from sort comparators.** Read each key once per item (or reuse metadata already stored on `Comic`/reading state), then sort those values. This is especially important for Recently Added, Last Read, and collection sort modes.

These are **code-confirmed inefficiencies**, not measured bottlenecks. No Instruments trace, frame-time capture, or latency sample was collected. The ComicViewer MCP bridge reported that it is offline and requires a Debug build launched with `--debug-bridge`; therefore there is no live-screen or runtime performance evidence in this audit. GitHub semantic search returned no excerpts for the attempted queries, so source call chains were inspected directly from the verified commit with Git.

The checkout had extensive pre-existing working-tree edits. They were excluded from the audit; no application source was changed. The only new artifact from this audit is this report.

## Architecture overview

### Navigation and state

- `ComicViewerApp` injects shared `AppModel`, `AppRouter`, and `LibraryModel` instances into the SwiftUI environment (`Sources/ComicViewerApp.swift:5-41`).
- `AppRouter` is a main-actor `@Observable` singleton holding the primary route, folder path, selected issue/collection, and reader origin (`Sources/RootView.swift:5-41`). `escapeBack()` mutates that shared navigation state and applies a 300 ms slide animation (`Sources/RootView.swift:181-249`).
- `RootView.routedContent` switches between separate Home/Library, Online, Collections, and Reader view trees. `.id(router.route)` intentionally gives each primary route a new identity (`Sources/RootView.swift:287-315`). A route change therefore discards the old route subtree and its local `@State`; longer-lived state is kept in shared models such as `BrowseState`, `OnlineSearchState`, `LibraryModel`, and `CollectionStore`.
- Settings is a native SwiftUI `Settings` scene opened with `SettingsLink` (`Sources/ComicViewerApp.swift:23-42`, `Sources/RootView.swift:529-537`).

### Data flow

```text
Sidebar / keyboard actions
          │
          ▼
 AppRouter (@MainActor, @Observable) ── route identity ──► RootView section subtree
          │                                                     │
          ├── Home/Library ──► LibraryModel.comics              ├── filtering/grouping/sorting
          │                     ▲                               └── lazy cover grid + shelves
          │                     │
          │             detached recursive scan
          │
          ├── Online ──► CatalogAggregator (@MainActor) ──► BrowseState / cached display window
          │                        ▲
          │                 async sources/plugins and snapshot cache
          └── Collections ──► CollectionStore (@MainActor) ──► collection grid/shelves
                                     ▲
                              directory watcher + JSON files

UI covers ──► ThumbnailCache actor (memory LRU → disk JPEG → detached decode)
```

### Existing performance infrastructure

- `ReaderPerformance` already wraps `os_signpost` and unified logging under subsystem `org.example.comicviewer`, category `Performance` (`Sources/ReaderPerformance.swift:4-38`). The source comment scopes current instrumentation to reader work. Extend this utility with UI-specific intervals rather than introduce a separate logger.
- Thumbnail work has an app-wide actor cache, an 800-entry memory tier, an on-disk JPEG tier, detached decoding, in-flight request coalescing, and bounded preload (`Sources/ThumbnailCache.swift:5-49,68-85`). This is useful for navigation reuse, though actual hit rate and memory pressure are unknown.
- Online search and Browse have explicit background filtering/ranking and state tokens; Browse debounces text input and persists its search results/scroll window across route recreation (`Sources/BrowseView.swift:87-111,135-184,193-217,582-696`; `Sources/OnlineSearchView.swift:5-18,183-245`). This is evidence of deliberate mitigation, not proof that Online is fast.
- The test tree contains model, storage, archive, plugin, navigation, and image-cache tests, but no UI responsiveness benchmark or navigation latency test is present in `Tests/` at this baseline.

## Findings

### PERF-001 — Ordinary return navigation starts a complete library rescan

- **Severity:** High
- **Confidence:** Confirmed (code path); duration is unmeasured
- **Location:** `Sources/RootView.swift:131-143,181-214,223-236`; `Sources/LibraryModel.swift:303-318,345-395`
- **Trigger:** Press Home, back out of Online to Home, or return from the reader when its origin is Home/a library folder (and, on one return path, Collections).
- **Evidence:** `showLibrary()` always calls `LibraryModel.shared.rescan()`. `showHome()` calls `showLibrary()`. The reader Back branches for `.library` and `.collections` call `rescan()`, while `.home` calls `showLibrary()`. `scan()` prevents overlapping scans but otherwise starts a fresh detached recursive walk. The walk enumerates every directory, checks item types/archive status, and rebuilds all `Comic` values. Completion replaces the entire observable `comics` array, reconciles collections, and starts prewarming covers for every comic.
- **Impact:** The walk is detached, so it should not synchronously block the main actor, but it consumes filesystem/CPU resources during a navigation that should be immediate. Completion replaces broad shared state and can invalidate library views and derived smart lists. Repeated Home/back actions can also incur repeated background work once a prior scan completes.
- **Recommended fix:** Separate “refresh reading progress after returning from Reader” from “rediscover the whole filesystem.” Update the just-read comic’s progress in shared library state; trigger a full scan only on explicit refresh, root-folder changes, or a reliable dirty/external-file-change signal. Keep a conservative fallback scan path.
- **Expected benefit:** Less background I/O and fewer broad library invalidations on ordinary navigation; likely more consistent Home/Library return responsiveness.
- **Complexity:** Medium
- **Regression risk:** Medium — progress badges, external file additions/removals, hidden-path handling, and collection reconciliation must remain correct.
- **Validation:** Signpost route action and scan separately; compare Home/Back latency with a warm unchanged library before and after. Verify one-item progress update, manual refresh, newly added/removed files, hidden items, and collection reconciliation.

### PERF-002 — Folder grouping rescans and sorts the in-memory library during view evaluation

- **Severity:** High
- **Confidence:** Confirmed (repeated algorithm); impact magnitude depends on library size/depth
- **Location:** `Sources/LibraryModel.swift:30-92`; `Sources/LibraryView.swift:348-382,558-575`
- **Trigger:** Open a folder/series, go back a level, or cause a state update while Home/Library content is visible.
- **Evidence:** `entries(at:matching:)` loops over every candidate comic for each base, computes relative path components, buckets children, sorts comic groups and direct comics, and sorts folder groups. For a drilled folder it first calls `resolveSingleChain`, which repeatedly calls `listing` and scans/sorts the same candidate array at each pass-through level, then `entries` calls `listing` again. `folderGrid` computes entries for its content, while `folderToolbar` independently calls `entries` again for counts on nested levels. If Local filtering is active, its result is separately filtered and sorted before these scans.
- **Impact:** Work scales with total library size and nesting depth even when the user opens one small series. Since these computed values feed SwiftUI body construction, unrelated observable updates can repeat this CPU work on the UI executor.
- **Recommended fix:** Build a path index once per library revision (or incrementally on scan changes), then query immediate children without traversing every comic. Cache resolved pass-through paths and share one entries result between grid and toolbar. Include candidate filter identity in cache keys where filtered Local views need different counts.
- **Expected benefit:** Faster folder drill/back operations and fewer repeated main-thread transformations; scales better as library grows.
- **Complexity:** Medium/High
- **Regression risk:** Medium — nested/flattened series behavior, direct issues, duplicate paths, and Local filter counts need exact preservation.
- **Validation:** Add deterministic timing/signposts around `entries`, group by candidate count/depth, and check the existing folder hierarchy fixtures and manual libraries containing one-child nesting, direct issues, and multiple roots.

### PERF-003 — Library and Home sorting performs repeated synchronous metadata reads

- **Severity:** High for metadata-based sorts; Medium overall
- **Confidence:** Confirmed (I/O is in comparator); actual stalls are unmeasured
- **Location:** `Sources/LibraryView.swift:261-290,304-345`; `Sources/SmartCollections.swift:50-103`; `Sources/CentralStore.swift:43-54`
- **Trigger:** View/update with Recently Added or Last Read sorting selected; opening Home shelves with Recently Added smart items; any state update that re-evaluates those computed arrays.
- **Evidence:** `filteredLocalComics` filters and sorts on access. In `localSortComics`, the Last Read comparator calls `CentralStore.lastReadDate` for both compared comics; that calls `loadState`, which synchronously reads and JSON-decodes the per-comic state file (`CentralStore.swift:43-54`). Recently Added calls `URL.resourceValues` for both sides of each comparison. These lookups therefore repeat O(n log n) times rather than once per comic. The Recently Added smart collection likewise reads creation dates inside its sorting comparator. `homeSmartCollections` invokes `homeShelves`, which derives each enabled case’s comics whenever accessed (`LibraryView.swift:41-43`; `SmartCollections.swift:50-93`).
- **Impact:** Synchronous filesystem/state-store work can run on the UI executor during filtering/sorting. Comparator calls may multiply disk metadata and persistence reads across a large library and delay clicks/scrolling.
- **Recommended fix:** Precompute a stable sort key once per item before sorting, ideally during library indexing or in a revision-keyed derived model. Keep metadata reads off the UI executor and reuse persisted reading-state values. Recompute only after scan/progress changes or explicit sort/filter changes.
- **Expected benefit:** Removes repeated disk/state lookups from comparator hot loops and makes sorting cost more predictable.
- **Complexity:** Low/Medium for decorated sort keys; Medium for durable metadata indexing
- **Regression risk:** Low/Medium — date semantics, missing dates, localized title tie-breaks, and updated reading timestamps must match current behavior.
- **Validation:** Instrument key extraction and sorting separately; assert one metadata lookup per item per invalidation, then compare order for missing/equal dates and large synthetic libraries.

### PERF-004 — Collection sorting can synchronously load saved state inside sort comparisons

- **Severity:** High for Most Progress / Recently Read on large collections; otherwise Medium
- **Confidence:** Confirmed (source path); collection scale and latency unmeasured
- **Location:** `Sources/Collections.swift:119-143,561-593,751-763,767-826,829-850`; `Sources/CentralStore.swift:43-54`
- **Trigger:** Open a collection using Recently Read or Most Progress ordering, revisit that collection, or update collection/search state while it is open.
- **Evidence:** `orderedItems` sorts on demand. Recently Read calls `readDate(for:)` from the comparator; Most Progress calls `progress(for:)`, which calls `CentralStore.loadState` for both compared items. The result is used by both shelf and grid content, after filtering items, and is not memoized by collection/state revision. The collection outer list also filters during body construction.
- **Impact:** Repeated file-backed state decoding can occur in O(n log n) comparator calls while creating the visible collection view. The grid itself is lazy, but sorting happens before its cells are emitted, so laziness does not avoid this work.
- **Recommended fix:** Resolve each item’s reading date/progress once into keyed tuples, sort those tuples, and cache by collection ID, item-order setting, and reading-state revision. Keep metadata retrieval away from synchronous view evaluation.
- **Expected benefit:** Makes opening and updating large sorted collections independent of comparator-driven disk reads.
- **Complexity:** Low/Medium
- **Regression risk:** Medium — remote entries, deleted files, reset reading, and live progress updates must invalidate the derived ordering correctly.
- **Validation:** Instrument collection item filtering, key lookup, and sort separately. Test ordering and invalidation after reading, reset, download/reconcile, and collection edits.

### PERF-005 — Home shelves use eager horizontal stacks with potentially unbounded smart-list contents

- **Severity:** Medium
- **Confidence:** Confirmed (data flow and container choice); rendered cost unmeasured
- **Location:** `Sources/SmartCollections.swift:50-93`; `Sources/LibraryView.swift:41-43,384-409`
- **Trigger:** Show Home with large Unread, Completed, With Chapters, or Recently Added smart collections; update library state while Home is visible.
- **Evidence:** `homeShelves` asks every `SmartCollectionKind` for its full contents. Several cases filter and sort all local comics, while Continue Reading/Recently Read are capped. `homeHeader` iterates every returned item, and each shelf renders them in an `HStack`, not a lazy horizontal container. Each cover card can start a thumbnail `.task` (`LibraryView.swift:384-409,760-791`; smart mosaic covers also load in `SmartCollections.swift:185-206,209-230`). `folderGrid` additionally obtains `homeSmartCollections` to build its header, after `content` has already checked `homeSmartCollections.isEmpty` (`LibraryView.swift:206-220,348-360`), so the full derivation can be repeated in the same view evaluation path.
- **Impact:** Large smart lists may instantiate many offscreen card views and trigger more cover requests than are initially visible. Re-deriving/sorting all smart lists also adds work to Home rendering and observable updates.
- **Recommended fix:** Keep the existing shelf presentation but cap each Home shelf to a deliberate preview count and provide the existing “open smart collection” destination for the full list. Memoize shelf membership by library/reading-state revision. Use lazy horizontal rendering if it preserves current card behavior, and avoid deriving shelves twice in the same render path.
- **Expected benefit:** Lower Home initial view construction and thumbnail demand for large libraries while keeping full smart collections accessible.
- **Complexity:** Low/Medium
- **Regression risk:** Low/Medium — do not hide items from the full smart collection destination; preserve ordering and the Home entry affordance.
- **Validation:** Measure Home first-content and first-interaction with large unread/with-chapters libraries; compare card instantiation and thumbnail request counts, and verify opening each full smart list returns every item.

### PERF-006 — Route identity deliberately recreates primary section subtrees

- **Severity:** Medium
- **Confidence:** Confirmed (identity behavior); user-visible impact is a hypothesis until measured
- **Location:** `Sources/RootView.swift:287-315,317-344`; `Sources/LibraryView.swift:7-43`; `Sources/Collections.swift:532-558`; `Sources/BrowseView.swift:582-696`
- **Trigger:** Switch among primary sections and return to a previously visited section.
- **Evidence:** `.id(router.route)` changes identity for every primary route. SwiftUI removes/recreates the route subtree. Section-local `@State` such as collection search/open task, local filters/sort, and some UI presentation state is consequently not retained. Browse explicitly compensates by storing scroll/search state in `BrowseState`; other state retention is mixed. Shared thumbnail/catalog caches do survive route changes.
- **Impact:** Recreated sections redo their view setup and any derived body work; scroll position and transient settings can reset. This also means the “under 100 ms” return expectation should be measured per section rather than assumed from cached model data.
- **Recommended fix:** First profile route transitions. If subtree creation is material, retain section state in route-scoped models and use navigation visibility/lifecycle handling to keep expensive data/state stable. Do not simply remove `.id` without checking transitions, key monitors, task cancellation, and reader teardown.
- **Expected benefit:** Potentially fewer repeated section initializations and better return-to-section continuity.
- **Complexity:** Medium/High
- **Regression risk:** High — stale background tasks, duplicate keyboard monitors, reader lifecycle, modal state, and scroll restoration can regress.
- **Validation:** Profile repeated Library ↔ Collections ↔ Online transitions with warm data; check body/update counts, allocations, task cancellation, scroll anchors, and absence of duplicate monitors.

### PERF-007 — Collection directory changes synchronously reload and decode every collection on the main actor

- **Severity:** Medium
- **Confidence:** Confirmed (actor and I/O path); event frequency and latency unmeasured
- **Location:** `Sources/Collections.swift:163-183,199-214,303-320`
- **Trigger:** CollectionStore initialization or any watched collection-directory file change.
- **Evidence:** `CollectionStore` is `@MainActor @Observable`. Its initializer migrates/loads JSON and creates a watcher. The watcher stream is attached to `DispatchQueue.main`, and its handler calls `reloadFromDisk()` via `MainActor.assumeIsolated`. That method enumerates the directory, synchronously reads and JSON-decodes every collection file, sorts all collections, and publishes when changed.
- **Impact:** Disk access and JSON decoding can occupy the UI executor during startup or collection edits/external changes. Multiple rapid file events may repeat complete reloads (the watcher uses a 0.3-second latency, but coalescing/real event cadence should be verified).
- **Recommended fix:** Debounce/coalesce watcher notifications, decode snapshots off-main, then publish one immutable result on MainActor. Avoid moving collection mutation semantics until profiling confirms this is material.
- **Expected benefit:** Avoids UI-thread file decoding on collection change and bounds redundant reloads.
- **Complexity:** Medium
- **Regression risk:** Medium — preserve live external edits, atomic writes, migration, ordering, and watcher-loop suppression.
- **Validation:** Add timing around reload/decode and watcher event counts; test rapid multi-file updates and external edit visibility while scrolling/opening Collections.

### PERF-008 — Catalog batches rebuild and publish aggregate arrays on the main actor

- **Severity:** Medium
- **Confidence:** Confirmed (per-batch operations); impact depends on catalog size/batch cadence
- **Location:** `Sources/CatalogAggregator.swift:31-79,118-175,232-250`; `Sources/BrowseView.swift:87-111,135-184`
- **Trigger:** First Online visit, a catalog refresh, or a plugin/source returning multiple continuation batches.
- **Evidence:** `CatalogAggregator` is `@MainActor @Observable`. `start` receives each result and calls `publish()` per batch. `publish()` concatenates every active source’s comics/folders into new arrays and increments the observed `revision`. Browse’s display token includes that revision, and the revision change drives body updates and search filter tasks. Catalog snapshot disk decoding is isolated to the `CatalogSnapshotCache` actor, but flattening/publishing and observable updates are on the main actor. Search itself is explicitly detached; this finding concerns publication and refresh invalidation, not search ranking.
- **Impact:** As accumulated catalog data grows, each new batch repeats aggregation over all prior results and invalidates Online consumers. This can cause UI work while a long catalog is still loading.
- **Recommended fix:** Preserve incremental visibility but publish changed-source deltas or maintain a stable aggregate/index per source, and avoid invalidating search/display when only loading status changes. Batch UI notifications at a measured cadence rather than every response if the existing progressive behavior allows it.
- **Expected benefit:** Less repeated main-actor array construction and fewer full Online updates during catalog loading.
- **Complexity:** Medium/High
- **Regression risk:** Medium/High — source boundaries, continuation pagination, cached catalog behavior, ordering, and search freshness must remain unchanged.
- **Validation:** Signpost batch receive, merge, publish, and resulting UI update. Use synthetic catalogs with increasing batch counts; verify each entry appears once, cached/source selection works, and searches track the latest revision.

### PERF-009 — Launch splash adds a fixed delay before the main interface is visible

- **Severity:** Low/Medium
- **Confidence:** Confirmed (presentation timing); launch readiness is unmeasured
- **Location:** `Sources/RootView.swift:283-285,317-343`; `Sources/ComicViewerApp.swift:23-41`
- **Trigger:** Launch the app.
- **Evidence:** `showSplash` starts true and is cleared only after a fixed 1.2-second sleep followed by a 0.45-second opacity transition. The comment says this covers window sizing and initial scan, but dismissal is not linked to scan readiness or first usable content. The library scan itself runs detached (`LibraryModel.swift:303-318`).
- **Impact:** It can make a ready interface remain covered for a fixed interval, or fade while a slow scan is still incomplete. This affects perceived launch readiness, not section-switch time.
- **Recommended fix:** Measure first interactive frame and scan completion separately. Replace the fixed wait with an explicit readiness/first-frame condition or remove the splash when the normal empty/loading UI is adequate; retain a minimum presentation only if it prevents a visible flash.
- **Expected benefit:** Earlier interaction when data is already available and more honest progressive loading when it is not.
- **Complexity:** Low/Medium
- **Regression risk:** Low — initial layout, window maximization, and empty-library presentation should be visually checked.
- **Validation:** Record launch-to-first-interaction and launch-to-library-ready on cold/warm starts; test empty roots and slow scans.

## Prioritized optimization plan

### Phase 1 — Quick wins

1. Instrument navigation, library scan, folder grouping, and library/collection sort key extraction using `ReaderPerformance` signposts.
2. Decorate Recently Added, Last Read, and collection sorts with one precomputed key per item rather than doing I/O from comparators. Keep comparator tie-breaking identical.
3. Compute Home smart shelves once per relevant library/reading-state revision and cap only their Home preview; full lists remain complete.
4. Make splash visibility follow measured readiness rather than a fixed delay, if launch timing confirms a perceptible wait.

### Phase 2 — Structural improvements

1. Replace ordinary Home/Reader return rescans with targeted progress updates plus explicit/dirty full scans.
2. Introduce a revisioned folder index and share the grouping result between content and toolbar.
3. Debounce collection watcher reloads and decode disk snapshots off-main.
4. Reduce route subtree churn only if profiling shows material creation/allocation cost; preserve route-local state, scroll positions, task cancellation, and keyboard monitors.

### Phase 3 — Advanced optimizations

1. Incrementally aggregate online catalogs by source and publish deltas while keeping the progressive loading UX.
2. Consider persistent library metadata/index storage only if scan and folder-index profiling show repeat filesystem enumeration remains a dominant cost. Preserve the filesystem as source of truth and rebuild/invalidate safely.
3. Tune thumbnail memory/disk cache capacities and preload policy only with hit-rate, memory, and decode measurements. Current code already has shared memory/disk caching and detached decoding; changing it without evidence risks memory pressure or cover regressions.

## Performance measurement plan

The targets in the request (<100 ms for warm section/Settings/cached collection opens; <50 ms initial action response; smooth frame pacing) are targets only. No measured results are available from this audit.

### Instrumentation to add or extend

Use `ReaderPerformance.begin/end` and its existing signpost log (`org.example.comicviewer`, `Performance`) for:

- `ui.route.transition`: begin in each navigation action before route mutation; end on the first rendered frame of the destination (add a small destination `onAppear`/layout hook that closes the matching interval). Record route names and warm/cold status as signpost metadata, without personal paths or comic titles.
- `library.scan`: separate root traversal, filtering hidden paths, main-actor publication/reconciliation, and cover prewarm. Capture comic count and root count as numeric metadata.
- `library.entries`: record candidate count, number of bases, folder depth, and elapsed time; distinguish chain resolution from final listing.
- `library.derive/sort`: separate filter, metadata-key collection, sort, and smart-shelf derivation. Record item count and sort/filter identifiers.
- `collections.reload`: separate directory enumeration, file read/decode, sort, and publish; record collection/item counts.
- `catalog.publish`: record source count, total aggregated comic count, and batch index; pair with Browse invalidation/search start and completion.
- `ui.firstInteractionReady`: mark first frame when the destination accepts input, separately from data-ready and thumbnail-ready events.

### Reproducible Instruments sessions

1. Build the exact audited `main` commit in a clean worktree and launch a Debug configuration with the debug bridge enabled. Do not use the current dirty checkout as the baseline.
2. **SwiftUI instrument + Points of Interest:** Record Home → Library → Online → Collections → back through each, including opening/closing a collection and nested library folder. Repeat warm navigation 10 times. Inspect body/update causes, view identity churn, and frame hitches.
3. **Time Profiler + Hangs:** Repeat with a representative large library and each metadata-backed sort selected. Focus on Main Thread stacks around `LibraryModel.entries`, `LibraryView.localSortComics`, `SmartCollectionKind.comics`, `CollectionStore.reloadFromDisk`, and collection `readDate`/`progress` keys.
4. **Points of Interest + Network/File activity:** Visit Online with warm snapshots, then refresh a multi-batch catalog. Separate source/network wait from `CatalogAggregator.publish` and UI invalidation. Do not attribute plugin/network delay to UI rendering.
5. **Allocations:** Repeatedly switch sections, open/back out of large collections, and scroll Home shelves. Look for accumulating view/model/image memory or churn; inspect cache memory separately.
6. **Launch:** Cold and warm launch; measure process start → first visible frame, first interactive frame, library scan completion, and first covers ready. Test empty library and slow filesystem separately.

Use the same machine, build configuration, library/catalog snapshot, window size, and cache state for before/after comparisons. Report median and tail latency (p95) for repeated interactions and frame-hitch counts; do not infer improvements from a single run. UI automation or controlled manual repetitions can drive the scenarios; no benchmarks or tests were run as part of this read-only audit.

## Regression risks

Any future optimization must preserve:

- **Comic reading and resume:** Reader route teardown, page/chapter resume positions, adjacent-issue navigation, and reader-origin Back behavior.
- **Library organization and file operations:** Folder hierarchy and pass-through behavior, external file visibility, hidden paths, delete/reset/recache behavior, library roots, and manual refresh.
- **Collections:** User order, smart-list membership, reading progress, download reconciliation, external edits, and complete contents of opened lists.
- **Archive handling:** Do not move archive extraction, archive-cover extraction, or full-resolution reader loading onto the UI executor or alter their cache semantics as a UI optimization.
- **Online plugins/networking:** Preserve independent source failures, cached snapshots, pagination/continuations, source selection, search freshness, and worker responsiveness while progressive batches load.
- **LAN/OPDS and iOS companion:** Maintain server data/state contracts; the audit found no basis for changing those components. Include them in regression checks if shared stores or navigation lifecycle are modified.
- **Navigation history and scroll preservation:** Preserve Browse search/scroll anchors and the intended prior-level/back behavior in Library, Collections, and Online.

## Recommended first implementation

**Precompute sort keys for local-library Recently Added and Last Read sorting.** This is the narrowest high-value change with direct source evidence: current comparators make synchronous metadata/state lookups repeatedly for each comparison (`Sources/LibraryView.swift:322-336`). It does not require changing navigation, archive handling, collection formats, plugins, or the iOS companion.

Implementation plan (not implemented in this audit):

1. Add a pure helper that maps each candidate `Comic` once to its sort key: creation date for Recently Added, saved last-read date for Last Read, and the existing title/path tie-break fields.
2. Sort the decorated values without performing file or state reads in the comparator, then map back to comics. Keep fallback dates and ordering semantics identical.
3. Add signposts around key extraction and sorting using `ReaderPerformance`; this makes the optimization falsifiable and distinguishes filesystem cost from comparison cost.
4. Capture a baseline and after trace for both sorts using the same large library. Verify ordering for missing/equal dates and confirm reading a comic refreshes Last Read results without requiring a full rescan.

This is a recommended first step, not a claim that it is the measured dominant bottleneck. If Time Profiler instead shows route recreation, scan work, or another operation dominates, reprioritize using the captured evidence.
