# UI performance measurements — 2026-11-16

## Outcome

Home navigation was measurably slow in the running Debug app. The main-thread sample spent its
entire three-second observation inside Home shelf derivation, including reading remote progress
and repeatedly constructing protected page URL aliases. The history contained 30 issues with
1,931 page references.

A targeted fix caches page/request bindings per saved issue, derives the Home shelves once per
view evaluation instead of twice, and uses a lazy horizontal shelf stack. Progress and offline
availability are resolved fresh. Cache entries invalidate when an issue changes, is removed, or
history reloads; eviction follows the existing 60-issue retention limit.

## Measurements

Same MacBook Air, macOS 26.3, Debug configuration, local debug bridge, and existing library.
The before app had been running for approximately an hour. The after app was restarted, then
warmed. The final fullscreen repeat matched the original 1470 × 923 main-window geometry and
ran without Instruments recording. The primary table uses this matched-geometry repeat. Earlier
after runs used a 1470 × 871 maximized window and are reported separately below.

| Measurement | Before | After |
| --- | --- | --- |
| Home command acknowledgement, two visits | 8.32 s / 9.87 s | 1.33 s / 1.32 s |
| App CPU during the corresponding Home samples, one core = 100% | 95.5% / 87.7% | 8.7% / 8.5% |
| Synthetic Home model derivation, median of 10 calls | 162.99 ms | 11.35 ms |
| Synthetic first derivation | 166.24 ms | 94.58 ms |

The model fixture uses 30 issues × 65 pages = 1,950 protected page references, temporary reading
states, and no network fetches. Its warm-only median fell from 162.33 ms to 11.27 ms. The model
benchmark isolates derivation work; it does not measure rendering or end-to-end input latency.

Earlier maximized-window after runs measured Home acknowledgement at 1.41 s / 1.50 s and
sampled CPU at 15.7% / 8.2%. A second warm run reproduced 1.47 s / 1.50 s and CPU samples
of 9.1% / 7.9%. Warm Library acknowledgements were 1.11 s / 1.04 s; Collections was 0.51 s.
This repeat overlapped a separate Instruments capture and is corroborating evidence, not the
primary before/after comparison.

## Remaining delays

- **Cold Library outlier:** the first Library visit after restarting took 14.86 s. The next took
  1.17 s. The pre-fix process was already warm, so this does not establish a cold-start regression
  or its cause. It remains unresolved.
- **Section-transition hitches:** a 15.8-second Animation Hitches trace recorded six hitches,
  ranging from 116.7 ms to 1,083.3 ms. It also reported ten potential hangs/brief unresponsiveness
  intervals above its 33 ms threshold. Home is faster but section transitions are not hitch-free.
- **Repeated title work:** in the 700 ms main-thread stall during Library entry, 497 of 688
  sampled stacks included `filteredLocalComics` and `localSortComics`; 493 included `Comic.title`,
  and 299 included `TitleCleaner.clean`. Across the trace, title derivation also appears in Home
  smart-list sorting. Precomputing title keys, avoiding duplicate full-library sorts, and moving
  derived library data out of view evaluation are the next measured optimization targets.
- Ordinary Home/reader return still requests recursive library scans. This was already identified
  in `UI_PERFORMANCE_AUDIT.md`; the present fix does not change scanning or external-change policy.

## Method and limits

`tools/profile_ui.py` dispatches Cmd+K, Cmd+L, and Cmd+1 to the selected app process and waits for
its main-thread debug bridge to report the target route. Each section then settles for one second;
eight bridge round trips and process CPU-time deltas are sampled. The bridge polls every 200 ms,
and AppleScript event dispatch adds overhead. These times are **command-to-bridge acknowledgements**,
not first-frame or all-thumbnails-ready timings. The script changes browsing sections, not comics
or reading progress.

Three-second `sample` captures were collected before and after. The after Home sample predominantly
waits in the main run loop instead of continuously rebuilding remote reading history. Instruments
Animation Hitches was also captured for section navigation, with its heavier overhead kept separate
from the primary UI comparison. A separate trace was retained while synthetic scroll events were sent, without validated scroll
position/frame-rate results. There is no before scrolling trace, so no scrolling FPS improvement
is claimed. An initial fullscreen-transition attempt timed out waiting for input acknowledgement
and produced no completed dataset; the subsequent completed repeat is the one in the table.

This comparison measures the version present at the start of this task versus the targeted fix.
It does not establish which earlier feature change introduced the slowdown. Release builds,
network comics, chapter loading, and reader page-turn latency were not benchmarked in this pass.

## Verification and reproduction

The Debug app builds, and all 39 targeted tests pass: Home performance/cache freshness, smart
collections, protected resources, preview qualification, reading-state persistence, navigation
memory, reader origins, settings, and filesystem organization. Cache regression coverage checks
that progress changes remain visible and changed page resources, reload, and removal are honored.

```sh
python3 tools/profile_ui.py --label current --output /tmp/comic-ui-current.json

xcodebuild -project ComicViewer.xcodeproj -scheme ComicViewer -configuration Debug \
  -derivedDataPath build/FeatureImprovements test \
  -only-testing:ComicViewerTests/HomePerformanceTests
```

The app must be launched with `--debug-bridge`; AppleScript needs Accessibility access. Raw samples,
trace bundles, and before/after JSON are retained locally in the ignored directory
`.local-backups/ui-performance-2026-11-16/`. They are not included in the public source tree.

## Home snapshots and cover sizing — follow-up, 2026-11-16

This follow-up addresses the repeated sorting and navigation scans listed above. Home derives a
versioned snapshot off the main actor and reuses it until library contents, reading state, remote
history, offline files, or shelf dismissals change. Title cleanup is cached and sorting prepares
keys once. Folder listings are cached, normal navigation avoids recursive scans, and FSEvents
watchers run even when automatic archive conversion is disabled. Cmd+R still performs a scan.
Returning from the reader updates the issue's saved progress before displaying its origin.

Library scans no longer pre-extract covers for every archive. Visible cards request downsampled
cover variants: 300 pixels on the longest edge at 1×, 600 at 2×, for a 200 × 300 point card.
Local memory and in-flight keys include size, preventing small variants from serving later large
requests. New local/remote disk JPEGs use quality 0.78, with original comic files unchanged.
Decoded local and remote caches have separate 96 MiB and 64 MiB budgets, in addition to entry
limits. These bounds exclude view-held images, in-flight work, reader images, and other app memory.
Remote cache compression does not reduce the initial source download's transfer size.

A fresh single-process Debug run used the same 265-comic library and 1470 × 871 point window as
the follow-up baseline. The script and acknowledgement method are unchanged:

| Section | Before, ms | After, ms |
| --- | ---: | ---: |
| Home, two visits | 1494.9 / 1446.0 | 352.9 / 347.1 |
| Library, two visits | 1054.6 / 1187.2 | 312.4 / 359.1 |
| Collections, one visit | 762.1 | 439.6 |

Mean Home acknowledgement improved about 4.2×; Library about 3.3×. These are a small number of
warm section visits, not a statistical latency distribution. Input dispatch and the bridge's
200 ms polling are included; this does not establish first-frame, fully loaded cover, scrolling
FPS, cold-launch, or network performance. Sampled Home CPU was 1.2% / 1.5% of one core after the
change, versus 9.1% / 1.5% before; idle CPU was already low on the second baseline visit.

The final app reported seven Home shelves and 265 comics. Snapshot builds stayed at two across
all measured section switches, the last build took 183.4 ms in the background, and no new scan
was active. Native accessibility checks found all seven shelf headings plus Library and a
200 × 335 point first card with its comic title. No debug error events were recorded. AppKit
snapshots omit SwiftUI scroll contents on this system, so screenshot-based visual confirmation
is unavailable; this limitation initially looked like a blank-view regression. Experimental
capture/layout diagnostics were removed. Screen-recording access was unavailable, so no compositor
capture or new frame-time/hitch claim is made.

The 3,000-comic fixture built its snapshot in 640.7 ms off the main actor; 100 unchanged snapshot
requests took 0.053 ms combined. This isolates model work, not the UI. Sixty-four targeted Swift
tests passed during implementation; fourteen affected cache/snapshot/navigation tests passed again
after the final model and layout adjustments. Five debug MCP protocol tests pass, the final
cover-view changes build successfully, and `git diff --check` passes. Coverage includes preview
exclusion, legacy progress, completion, snapshot invalidation/cancellation, external file discovery
without automatic conversion, thumbnail variant identity/eviction/invalidation, and navigation.

Raw `before.json`, final `after-verified.json`, native heading checks, and pre-change source backups
are retained under ignored `.local-backups/ui-performance-home-fast/`. The earlier `after.json`
is exploratory and excluded from this comparison. The updated Debug app is running with the
opt-in debug bridge.

## Thumbnail and organization follow-up

The chapter overlay now uses the existing shared portrait crop. An experimental GeometryReader
wrapper around every cover was removed: it was unnecessary for correct cropping, and an exploratory
run with it acknowledged Home in 682.9 / 636.0 ms. The final code passes the landscape-image pixel
crop test using the original lightweight CoverTile. The first final Home acknowledgement was
362.9 ms, with Library 369.3 ms and Collections 481.7 ms. A later Local keyboard event was missed
by the automation, so that final run is incomplete; only its three completed acknowledgements are
retained, and there is no new two-visit comparison or frame-time claim. Raw exploratory data and
`ui-final-partial.json` are under ignored `.local-backups/library-polish/`.

The running app reports 265 comics, seven shelves, and 45 grouped Recently Added entries. Snapshot
builds remain at two across navigation, with no active scan or debug errors. Forty-four targeted
Swift tests pass, including rename/root-bookmark persistence, copied/replaced files, state
conflicts, grouping, navigation, reader state, and a pixel-level landscape-to-portrait crop check.
Eleven crop/group/relocation tests pass again after removing the layout wrapper. Native card bounds
remain 200 × 335 points including the caption. Existing AppKit screenshot limitations still apply.

## Prepared directory data, native cover reuse, and archive startup — 2026-11-17

This phase keeps the existing Swift/SwiftUI app. Local folder views now use an immutable,
revision-bound directory index prepared off the main thread when a scan finishes. Unfiltered
folder navigation reads that prepared listing rather than repeatedly regrouping the library.
Filtered listings retain the existing fallback. Targeted reading-progress changes update the
prepared entry without rescanning the disk.

Local grids and Home's horizontal cover shelves now use native NSCollectionView item reuse
with fixed cover geometry and attributes calculated only for nearby rows. Existing SwiftUI
cards supply actions, context menus, organization gestures, and image loading. Item identity
resets reused card state, and a revision check refreshes retained offscreen cells before display.
Home shelves are themselves vertically lazy. This reduces the number of active cover views;
it does not replace the app's renderer or change the cover-image quality settings from the
previous phase.

Local image-folder discovery and fallback archive directory scans now run off the main thread.
Streamed ZIP/CBZ startup requests the cover, resume page, next page, and ComicInfo metadata;
chapter images load on demand through the shared archive session. Neighbor prefetch decodes
ready pages while subsequent archive entries are extracted. Cancelled prefetch stops scheduling
work, and an oversized visible page no longer evicts itself while older cached pages remain.
Generation checks protect archive jobs against stale completion callbacks.

An initial 60-chapter archive fixture extracted **3 images**, preserved all 60 chapter records,
and successfully loaded a later chapter thumbnail on demand (Debug planning run: 21.33 ms).
This is selective-extraction evidence, not a measured real-library reader-opening latency.

### Model and native-layout evidence

The 9,600-comic/120-series Debug fixture measured 120 uncached legacy directory queries at
3,989.05 ms, one prepared index build at 267.97 ms, and 1,200 indexed queries at 3.01 ms.
The legacy path also has a listing cache: this comparison isolates cold folder derivation, not
warm cached lookup speed, whole-app speed, or time to the first displayed frame.

The native layout fixture has 10,000 items and requests fewer than 30 nearby attributes, including
a distant scroll position. A live Debug session with 265 comics initially created 14 cover hosting
views on Home. Library navigation and three down/up scroll cycles reached 70 hosting views and
123 configurations, demonstrating reuse; this is not a proven steady-state allocation ceiling.
Native accessibility geometry retained 200 × 335 point visible cards. AppKit window snapshots
omit SwiftUI scroll contents on this host, so they cannot establish compositor-level visual QA.

### Release baseline and comparison limits

The optimized baseline at 1470 × 871 points, 265 comics, recorded these menu-command
acknowledgements while Animation Hitches was recording:

| Section | Visits (ms) | Sample CPU, one core = 100% | RSS (MiB) |
| --- | --- | --- | --- |
| Collections | 475.5 | 3.4% | 120.0 |
| Library | 387.0 / 345.6 | 1.7% / 1.8% | 134.7 / 96.7 |
| Home | 393.5 / 365.2 | 3.2% / 1.2% | 129.5 / 84.0 |

The 35-second baseline trace contained 62 hitch records (maximum 166.66 ms, total 1,816.61 ms)
and 9 potential-hang records (maximum 118.68 ms; 33 ms detection threshold). These records are
baseline observations, not a symbolicated explanation or proof that a custom renderer is needed.

A comparable after trace is **not available**. The updated Release app remained responsive to
MCP, but its library scan and directory watcher waited inside macOS directory-open calls.
Accessibility automation also began returning “not allowed assistive access.” An earlier startup
sample caught Foundation fetching extended attributes merely to retrieve an inode; identity
tracking now uses lstat while retaining the original volume UUID, creation date, and saved identity
format. Compatibility tests cover files, folders, symlinks, and relocation. This advanced startup
past that call, but did not resolve the later OS directory-read wait. No permission settings were
changed. Measuring an empty, still-scanning library would misrepresent section performance.

Raw traces and JSON are private under `.local-backups/performance-native/`; build/test logs
are under `/tmp/comic-perf-*`. The bridge measurements include AppleScript dispatch and a
200 ms polling interval, so they must not be described as frame latency. Repeat the same Release
workload after macOS directory and Accessibility access are available before claiming live UI
speedup or fewer rendering hitches.

Final Debug verification passed 66 focused tests across two runs, plus 5 Python bridge tests.
The final model repeat, while a Release build compiled concurrently, measured 4,417.61 ms for
120 cold legacy queries, 302.28 ms for index construction, and 3.24 ms for 1,200 indexed queries.
The archive planning repeat was 143.00 ms. These repeats illustrate load-sensitive absolute
numbers; the validated behavior is reduced work and preserved results. Existing XCTest timing
wrappers were excluded from the last run after Apple's source-symbolication code waited in a
filesystem open; their archive functional counterparts passed.

The optimized Release fixture also passed (6 focused tests): 120 cold legacy queries took
**3,412.09 ms**, index construction **293.23 ms**, and 1,200 indexed lookups **2.91 ms**.
This run used `ENABLE_TESTABILITY=YES` with compiler optimization and the opt-in diagnostic
flag. It measures prepared model lookup work, not live section-switch or rendering latency.

The final mixed-selection/cancellation reader check passed all 4 reader tests with generated,
valid PNG fixtures and an assertion that the selected page actually decoded. The final optimized
app rebuild succeeded; `git diff --check` was clean.

### Follow-up trace: idle sample, not an active-use comparison

A later 35-second Animation Hitches recording attached to the running optimized app (PID 42079).
The user confirmed they did not interact during this recording. It is therefore an **idle sample**,
not a section-switching or scrolling benchmark. The trace contains 63 hitch records (maximum
66.664 ms; summed duration 1,799.928 ms) and 13 potential-hang records (maximum 60.692 ms).
Do not compare these counts with the earlier automated navigation workload or interpret them as
a speedup/regression. The recording alone does not identify their cause. Raw files are named
`after-manual-hitches.trace`, `after-manual-hitches.xml`, and `after-manual-hangs.xml` in the private
performance directory. This app launch has no active MCP bridge, and Accessibility automation
is still denied. An active manual run is pending the user's readiness.

### Active-use follow-up: Instruments data export failed

After the user said they were ready, a second 35-second Animation Hitches capture attached to
PID 42079 while they were instructed to switch Home → Library → Collections → Home and scroll.
Recording completed and saved `after-active-hitches.trace`. Both hitch and potential-hang exports
failed with `Fatal error reported in run 1` / `Unexpected internal error`. The trace's read-only
RunIssues database records a fatal issue for `Data stream: Time Mapping`. The app remained
running; this is an Instruments recording/export failure, not evidence of an app crash or stall.
No hitch counts, frame durations, or speedup percentage can be reported from this capture.
The user's observation of smoother navigation remains subjective evidence. No app code,
permissions, library data, or reading progress was changed by this follow-up.

## Sources settings scrolling — 2026-11-17

The Sources pane now uses an AppKit scrolling form (NSScrollView, NSStackView, text fields,
switches, and buttons). Wheel/clip changes stay within that native view tree. SwiftUI still owns
the Settings sidebar, sheets, source stores, input bindings, and existing add/install/update/remove
operations. Source/plugin rows update only when their data changes; input validation and status
messages update without replacing the text editor or unchanged rows.

The final optimized build was tested with the existing five-plugin/one-feed configuration in the
920 × 692 point Settings window. A 9.036-second replay sent 460 pixel-scroll events while an
8-second `sample` recording ran. App CPU time was **0.79 seconds**, averaging **8.74% of one
CPU core**. `get_state.keyWindow` confirmed “Comic Viewer Settings” immediately before and after
the replay. This measures process CPU during a scripted workload; it is not an FPS measurement.

Earlier exploratory recordings consumed approximately 7 seconds of process CPU during a
nine-second replay and showed heavy SwiftUI layout/accessibility work. They did not record the
key window before/after, so do not use them for a precise improvement percentage. A cosmetic
panel/button-style experiment showed no meaningful Release improvement and was discarded.
A nested SwiftUI-hosted scroll prototype also encountered layout feedback and was discarded.
The final implementation hosts native controls directly, with no nested SwiftUI document view.

Seven focused tests pass, including a 40-plugin fixture, full-width sizing, retained scroll position,
text-editor preservation, validation, native action dispatch, and existing source-plugin store tests.
Live UI checks verified URL typing/clearing (Add enables/disables correctly), plugin development
sheet open/close, complete labels, and aligned action buttons. No real source was added, removed,
or enabled/disabled during these checks. The optimized build passed and MCP remains enabled.

Private artifacts: `.local-backups/settings-scroll/native-final-scroll.json` and
`native-final-sample.txt`. Build/test logs: `/tmp/comic-settings-native-final-release3.log` and
`/tmp/comic-settings-native-final-tests6.log`. The diagnostic bridge now exposes `keyWindow`
to make subsequent targeted measurements verifiable.


## All settings panes — 2026-11-17

Extended the Sources approach to Reader, Appearance, Library, Storage, Backup, Downloads,
Torrents, and Sharing, and to the source-plugin configuration sheet. Regular panes share a
native NSScrollView/NSStackView form with native fields, checkboxes, popups, segmented controls,
buttons, progress indicators, and a native tracker editor. Scrolling stays in AppKit; existing
stores, bindings, action methods, and import/delete confirmations remain in place.

Unchanged rows and editors are reused across status updates. Dynamic row changes preserve the
scroll offset. Document width follows the viewport explicitly, and native clip views clip their
contents. Storage uses reusable NSOutlineView cells and preserves expanded series on updates.

Validation: Debug and optimized Release builds passed. Across focused runs, 21 distinct tests
passed: four native-form/Storage/integration tests (including all nine panes), two existing native
Sources tests, five Reader settings tests, five source-plugin store tests, and five reading-state
backup tests. Bindings, secure text entry, disabled actions, refreshed callbacks, editor selection,
scroll offsets, and expansion persistence are covered. Opt-in test snapshots exercise all nine
panes with isolated settings-selection defaults. No additional FPS or before/after CPU claim is
made for this extension; the earlier Sources measurement above remains specific to Sources.

Logs: `/tmp/comic-all-settings-tests.log`, `/tmp/comic-all-settings-tests2.log`,
`/tmp/comic-all-settings-visual.log`, and `/tmp/comic-all-settings-release.log`.

## Repeated cover, offline badge, and catalog search work — 2026-12-08

This pass removes three remaining sources of repeated work while retaining the existing UI:

- Archive cover hits check the known cache filenames directly instead of enumerating the whole
  covers directory. Refresh/cleanup uses the same bounded lookup and still preserves saved artwork.
- Offline entries and their folders are indexed when a validated manifest is loaded or a download
  commits. Badges and cover rendering use that snapshot, and request only the cover URL instead of
  building URLs for every page. Opening an offline comic still validates its files. Foreground
  and Online availability refreshes validate off the main actor, discard obsolete results, and
  leave the revision unchanged when nothing changed.
- Browse and unified search share an actor-isolated prepared index. It normalizes titles/series
  and prepares the query-independent tie-break order once per catalog revision. Searches collect
  relevance buckets without repeatedly sorting or counting title characters. The cache retains at
  most three catalog scopes. Cancellation stops obsolete index construction and filtering.
- Cancelled cover tasks no longer publish stale images or start another retry after leaving a card.

### Function benchmarks

Debug configuration, temporary fixtures, no network. These measure function workloads, not
frame rate, scrolling smoothness, or first-frame latency. The cover-cache row is a before/after
run of the actual cache implementation. The other rows compare the previous algorithm with the
prepared implementation in the final test build; assertions are outside those timed loops.

| Workload | Previous path | Prepared path |
| --- | ---: | ---: |
| 100 cover-cache hits with 3,000 unrelated cache files | 863.76 ms | 16.54 ms |
| 200 offline badge lookups, 10 issues × 65 pages | 333.59 ms | 0.32 ms |
| 20 offline cover URL lookups for a 65-page issue | 58.73 ms | 0.20 ms |
| Five ranked searches over 20,000 titles | 1,380.77 ms | 314.86 ms warm |

The search index took 173.48 ms to build. Including that build, the five-query workload took
488.34 ms. The test compares the complete ordered results against the previous ranking algorithm,
and separately checks description/metadata versus title/series matching, must-read filtering,
punctuation normalization, revision invalidation, cancellation, and bounded retention.
The offline benchmark excludes XCTest assertion overhead; the separately logged assertion-based
loops must not be substituted for those raw lookup values.

### Live navigation check and limits

The same Debug app/library (605 comics, 1470 × 871 main window) was exercised through native
Home, Library, and Collections menu commands. Baseline acknowledgements were 369–432 ms;
the first after replay was 347–481 ms. An additional warm replay was 331–553 ms. These timings
include AppleScript dispatch and the debug bridge's 200 ms polling interval. They do not establish
an end-to-end navigation speedup or regression.

Process CPU had intermittent bursts in the after replays, including 35.5% and 37.8% of one core
in individual approximately-three-second intervals. A later 22-second active navigation sample
found the main thread predominantly waiting in the event loop, with remaining SwiftUI/AppKit
layout/rendering work. That sampled replay mostly measured 2.1–3.4% CPU, with a 7.3% Home interval;
sampling adds overhead, so it is not a matched timing comparison. An idle three-second sample
also found the main thread waiting; process CPU was 0.3% at its start. No frame-rate or whole-app
CPU reduction is claimed. Remaining intermittent rendering bursts need a dedicated hitch trace
before further rendering changes are justified.

### Verification and artifacts

66 distinct focused tests passed across the performance and regression runs. Coverage includes
archive preservation/refresh, offline validation and availability refresh, Home snapshot freshness,
search ordering/cache behavior, downloads, navigation/scroll restoration, image cache bounds,
and native cover recycling. `git diff --check` passed. The updated Debug app was relaunched with
MCP enabled and reported no reader/download errors.

Local artifacts: `/tmp/comic-ui-hotpaths-before.log`, `/tmp/comic-ui-hotpaths-after.log`,
`/tmp/comic-ui-regressions.log`, `/tmp/comic-ui-before-dec08.json`,
`/tmp/comic-ui-after-dec08.json`, `/tmp/comic-ui-after-warm-dec08.json`,
`/tmp/comic-ui-after-active-sample-dec08.json`, `/tmp/comic-ui-after-sample.txt`, and
`/tmp/comic-ui-navigation-sample.txt`.

## GetComics initial catalog load — December 8, 2026

The configured GetComics source is a local JSON manifest, not the installed web plugin:
82,026,870 bytes and 72,467 entries. Its source URL, comic IDs, entries and mirror URLs remain
unchanged. The separate older slim index was not substituted for the current manifest.

- Local manifests load directly with memory-mapped reads where supported.
- Sources start fetching after their own snapshot hydration, before unrelated plugin caches finish.
- The random landing samples the original array immediately. Full sorting and A–Z preparation run
  off the main actor, then populate the same display cache used when a letter is selected. The
  alphabet rail becomes available when preparation finishes; random choices remain stable.
- Local manifests larger than the 20 MB snapshot limit skip redundant normalized snapshot encoding.
  Small local manifests and remote/plugin sources retain snapshot recovery.

Measured with the Debug app's `--catalog-benchmark <manifest>` command, with the file in the OS
cache. These are function timings, excluding image downloads, rendering and unrelated startup:

| Work | Before | After |
| --- | ---: | ---: |
| Parse all entries | 1,644.92 ms | 1,663.97 ms |
| Full title sort and A–Z index | 861.62 ms, before initial sample | 933.15 ms, background preparation |
| Select 200 random entries | 1.13 ms | 7.57 ms |
| Read + parse + work required before random entries | 2,508.00 ms | 1,671.86 ms |
| Large local snapshot save | 851.69 ms encoding, then discarded | 30.69 ms including actor scheduling |

The normalized JSON is 102,034,598 bytes, exceeding the existing 20 MB snapshot limit.
The benchmark still explicitly encodes it for diagnosis; ordinary catalog loading now skips that
work. Catalog parsing itself has not sped up. No end-to-end first-frame or image-loading speedup
is claimed from these measurements.

22 focused catalog tests pass, covering schema compatibility, local refresh without stale content,
stable original identities and relative mirrors, small-file snapshot recovery, large-file snapshot
avoidance, background sort/letter-index equivalence, stable random selection, and incremental merges.
The updated app was relaunched with MCP enabled. Window capture verified GetComics' random
200-of-72,467 view, rendered covers and the prepared alphabet rail; the error feed was empty.
Artifacts: `/tmp/getcomics-before-benchmark.log`, `/tmp/getcomics-after-benchmark.log`,
`/tmp/getcomics-final-tests.log`.

### Follow-up: progressive first screen

Large local JSON sources now publish an 18-card startup shelf, expand it to 200, and finish
decoding the full manifest off the main actor. Cards already shown retain their order and IDs
through each stage. Selecting an explicit reshuffle after loading still samples the full catalog.
The alphabet index waits for the complete catalog; a query typed during startup searches available
entries and automatically reruns against the full set. Loading/incomplete status is in the toolbar,
so a disappearing loading header does not shift the first screen's covers.

A small startup file (maximum 2 MB) is validated against the original source URL, byte size,
modification date and file number. It contains normalized entries with their real identities and
mirrors, not placeholder cards. A changed source or corrupt startup file falls back to progressive
parsing. The cold path frames JSON strings/nesting safely, retains metadata even when it follows
the comics array, and decodes prefixes of 256 then 4,096 entries. Early cold-load choices come from
those available prefixes; the next startup shelf is sampled from the whole completed catalog.
It warms only that next shelf's first 18 thumbnail requests, serially at utility priority, after a
one-second delay. It does not wait for these image requests before publishing catalog completion.

Final Debug benchmark, actual 72,467-entry manifest:

| Ready data | No startup shelf | Valid startup shelf |
| --- | ---: | ---: |
| First 18 cards | 602.69 ms | 5.41 ms |
| All 200 shelf cards | 688.80 ms | 42.90 ms |
| Complete catalog | 2,290.16 ms | 1,633.48 ms |

Both measurements had the manifest in the OS file cache. These are data publication timings,
not rendered-frame or downloaded-image timings. First-ever loading spends extra background work
on framing/prefix decoding, trading total completion time for a much earlier first screen.
Cached startup explicitly leaves 32 ms between the 18-card and 200-card publications so the
initial visible image tasks can start first. Visible thumbnails still depend on disk/network hits.

33 focused tests pass, including escaped strings/nesting, metadata after the array, duplicate IDs,
source-file replacement, corrupt bootstrap recovery, cancellation after the first screen, late
parse failure without saving partial data, stable cards/download links, and a query whose matches
only arrive with the full catalog. Artifacts: `/tmp/getcomics-stream-benchmark-final.log` and
`/tmp/getcomics-stream-tests.log`. The benchmark also checks every preview entry for exact equality
with its fully parsed counterpart.

## macOS optimization pass — January 2027

Measured with the Release configuration, testability and DEBUG diagnostics enabled on
the same Mac. Both runs used three XCTest iterations. Values are medians of iteration
results. The Home figure excludes the first derivation in each iteration. Times are in ms.

| Workload | Baseline | Updated |
| --- | ---: | ---: |
| Reader median turn, nine turns with 1200 × 1800 PNGs | 2.373 | 2.151 |
| Home warm model derivation, 1,950 page references | 4.66 | 4.74 |
| 1,200 prepared directory lookups, 9,600 comics | 4.957 | 5.022 |
| Five warm searches, 20,000 catalog entries | 14.443 | 14.951 |
| 200 prepared offline lookups | 0.081 | 0.072 |
| 500 continuous layout updates, 2,000 pages | 0.030 | 0.030 |

All 132 baseline and 141 updated test executions passed. The additional cases cover
cache policy and thumbnail sizing. The chapter navigation, save ordering and queue
tests also run in the full Debug suite. The last download and seed persistence changes
were tested separately in Debug after the optimized benchmark build.

These are component measurements. Catalog search, directory lookup and Home medians
were slightly higher on the updated run. Timing noise, concurrent machine work and
the small sample count limit conclusions. No whole-app frame rate or input-to-paint
improvement is established.

A separate optimized Swift microbenchmark used the previous and updated ReaderNavigation
implementations with 4,000 synthetic URLs, 400 markers, no embedded metadata, and 500
chapter-entry reads per trial. Both produced the same checksum. The seven-trial median
went from 18.90 ms to 0.041 ms. Building and updating the index is outside that timed
loop. Keeping the derived arrays trades some retained memory for cheaper repeated access.

### Reproduction

Use the same commands for both revisions, with a separate disposable build directory
outside the repository. The diagnostic flags are for local testing only.

```bash
derived=$(mktemp -d)
xcodebuild -project ComicViewer.xcodeproj -scheme ComicViewer -configuration Release \
  -derivedDataPath "$derived" -destination 'platform=macOS' CODE_SIGN_IDENTITY=- \
  ENABLE_TESTABILITY=YES 'OTHER_SWIFT_FLAGS=$(inherited) -DDEBUG' \
  -parallel-testing-enabled NO -test-iterations 3 \
  -only-testing:ComicViewerTests/ImageCacheTests \
  -only-testing:ComicViewerTests/HomePerformanceTests \
  -only-testing:ComicViewerTests/ContinuousReaderLayoutTests \
  -only-testing:ComicViewerTests/PreparedCatalogSearchTests \
  -only-testing:ComicViewerTests/UIHotPathPerformanceTests \
  -only-testing:ComicViewerTests/PreparedDirectoryIndexTests \
  -only-testing:ComicViewerTests/PreparedHomeSnapshotTests test
python3 tools/profile_reader.py "$derived/Build/Products/Release/ComicViewer.app"
```

The profiling helper runs a visible test instance with temporary home paths and a
generated archive of 20 solid-color 1600 × 2400 PNG pages. It opens, reads and closes
the issue five times, then waits five seconds. The fixture exercises reader lifecycle
and page release. It does not exercise a populated cover cache, real network traffic,
or system-wide pressure. Cache-pressure tests directly invoke the policy during XCTest.


| Run | Highest sampled RSS (MiB) | Median RSS after close (MiB) | Settled RSS (MiB) | Settled heap (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Baseline | 166.3 | 107.4 | 92.7 | 14.7 |
| Updated | 180.5 | 103.6 | 121.9 | 13.9 |
| Updated repeat | 140.2 | 60.3 | 38.2 | 14.8 |

The decoded page cache and weakly tracked presented pages reached zero at every
close across 15 cycles. The first updated run had a higher final resident size
despite a lower settled heap. Resident size varies with process and OS activity.
Some profiling overlapped other test or build processes. These samples do not
demonstrate lower whole-app memory use or rule out leaks elsewhere.

### Final verification

The macOS Debug suite ran 464 tests with 462 passing and two foreground keyboard
checks skipped. Both passed on focused reruns. The chapter test needed a second
retry when its window lost focus during the first attempt. All five Python bridge
tests passed. No iOS target changed or ran in this pass.
