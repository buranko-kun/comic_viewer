# ComicViewer development memory

## 2026-12-02 — ComicsCodes plugin
- Added private ignored `plugins/comicscodes/plugin.js` v1.0.0, ID `comicscodes`; no app-core
  edits. Browse root/publishers/index pages, checklist navigation, TablePress issue/volume
  mirrors and one-shots. Browser/static-session worker with bounded fetch retries and cache.
- Syntax check and 12 Node/BeautifulSoup saved-HTML regression checks pass. Observed inputs:
  root41, X-Men33 issue/volume rows, one-shot1, first index500. December2 homepage HTTP200
  still exposes41 listing cards. README records limits and native verification commands.
- Native WebKit tests remain unverified: initial sandbox build-cache errors, subsequent
  escalated runs interrupted by daemon recovery; existing sandboxed AppKit runner aborted.
  No installed-registry changes, app restart, archive download, commit or publication.
- Host mirrors are landing pages (MediaFire preferred, MEGA key preserved); plugin does not
  resolve/decrypt hosts or provide online reader pages. Browser fallback may be needed.

Updated: 2026-10-09. This file records shared project context. Machine-specific notes belong
in the ignored `PROJECT_NOTES.md`; library files, browser sessions, catalogues, caches,
reading history, and credentials are not repository artifacts.

## Working conventions

- Keep the app core independent of individual websites. Source-specific scraping belongs in
  installable JavaScript plugins; generic runtime capabilities connect plugins to the UI.
- Preserve source archives during reading and cover generation. Page deletion is an explicitly
  requested storage operation; routine scans must retain covers preserved before trimming.
- Build the current source before launching. Rebuilding does not erase Application Support
  caches; plugin script/version changes can invalidate their associated cached data.
- Record completed work, verification, and unresolved limitations here after substantial updates.

## Plugin reader viewport — 2026-10-08

- Hidden source-plugin workers use a 1024-by-768 viewport. Zero-sized WebKit views can leave
  lazy-loaded readers with empty page placeholders even when anonymous browser reading works.
- The live plugin CLI supports `--pages --probe-images` to resolve page resources and fetch/decode
  each image through the app's resource transport without printing signed image URLs.
- First-page cover sources may implement optional `parseCover`; existing sources fall back to
  `parsePages`. Cover-only discovery preserves the same resource/referrer/cookie context.
- Deferred image resources carry a one-based `pageNumber` and resolve through optional
  `parsePage` when read/prefetched/downloaded, so opening need not scan an entire book.
  Requests retain Codable context and distinct bound identities; actual links are cached for
  five minutes. Same-document workers are reused; readers precede queued cover work.
- Build succeeded; all 32 selected plugin-runtime/resource/offline-store regression tests passed, including
  cover dispatch, deferred page identity/cache/validation, and reader queue priority. Private sources decoded complete 50-, 186-,
  and 275-page documents; additional documents passed first/final-page probes. Site-specific
  source code and machine-specific setup remain in ignored local storage.
- The current local prototype and its complete title audit, setup, performance measurements,
  and live-test limits are recorded in `PROJECT_NOTES.md` under the 2026-10-09 reading-source
  handoff. Consult that entry before changing private source installation or launching an app.

## Existing product decisions

- A collapsible left sidebar provides Home, Library, Online, and Collections navigation.
  Search stays centered in the content area; headings, counts, controls, and cover grids align.
- Home shows smart collections; Collections shows user-created collections. Collection display
  can use a grid or shelves, with consistent thumbnail dimensions and configurable ordering.
- Library browsing follows folders, grouping separate issue archives into series and subseries.
- Read-page deletion removes every page before the current page, including material before
  the first marked chapter. Saved covers survive this operation during ordinary browsing.
- Reading reset clears progress and removes Continue Reading / Recently Read entries.
  Chapter markers stay unless the user explicitly chooses to reset them too.
- Manual catalogue thumbnails open information; the title in that popup opens the website.
  Readable plugin thumbnails open the series or reader. Local thumbnails open local comics.

## Current implementation

### Online catalogues and plugin runtime

- Online has a catalogue selector instead of combining sources into a confusing root with
  next-page folders. Manual catalogue display names come from configuration, not hardcoded app logic.
- A locally installed source presents a flat catalogue with app sorting controls. Background continuation
  batches publish early, preserve ordering, resume incomplete snapshots, and retain completed
  catalogue snapshots until explicit refresh. Requests adapt after source rejection.
- `RemoteCatalog.continuationURL` and catalogue merging support progressive plugin results.
  The aggregator guards against repeated continuation URLs and stale generations, saves
  partial results on failure, and yields between batches for reader and cover operations.
- Generic `cached-catalog` and `first-page-covers` capabilities keep website behavior out of
  the app core. Capable plugins discover each issue's first page rather than repeating the series cover.
- Issue cover resources and parsed page lists have a 14-day cache. Synchronous remembered
  cover lookup prevents recycled grid cards briefly reverting to the series cover on scroll.
- Plugin test startup runs asynchronously after AppKit finishes launching, through the app
  delegate. It does not create NSApplication from the SwiftUI App initializer. Fixture progress
  is printed immediately, and offline fixtures follow continuation batches.
- CI includes JavaScript regressions and offline WebKit fixtures, using the same derived
  build directory as the macOS tests.

### Online browsing, search, and reading history

- Saved plugin series retain their remote action and open issue listings inside the app.
  Legacy favourites resolve against cached catalogue entries when available.
- Back navigation restores the parent's search, results, sorting, window, and scroll anchor.
  Opening a series from Home or Collections preserves the previous Online session and returns
  to the originating section.
- Search history persists. First click focuses typing; a second click while focused shows
  history. Typing shows matching catalogue titles; outside clicks dismiss the dropdown.
  Native click handling makes history rows outside toolbar bounds selectable.
- Streamed issues participate in observable Continue Reading and Recently Read smart lists,
  survive relaunch, and disappear from those lists after reading reset. Local and remote
  entries are deduplicated, and remote entries reopen in the reader.
- Connection errors show a concise heading such as Error 403 with technical detail below.
  Opening the source browser and closing it retries the original operation automatically.
  Navigation cancels obsolete recovery actions. Verification challenges remain user-completed.

### Reader and local library

- Previous/next navigation connects neighbouring local issues in the same folder. Going
  backward from an issue's first page opens the previous issue's last page; forward from the
  last page opens the next issue. A negative explicit start index supports opening at the end.
- F toggles app fullscreen from every section. Escape closes overlays or navigates backward
  while preserving the window's fullscreen state. Clickable navigation controls use hand cursors;
  collapsed sidebar controls have styled delayed tooltips with labels and shortcuts.
- The native window title displays the comic title during reading, rather than a page filename.
- Reader shortcuts: 1 = first comic page, 2 = first current chapter page,
  9 = last current chapter page, 0 = last comic page. Command-C copies the displayed page
  image to the clipboard; text editing keeps its normal copy behavior.
- WebP is supported by scanners, archive covers, the reader, and open-file content types.
  Local folders can be deleted with their contents through the library context menu.
- Reset Reading now refreshes local covers and discards their old memory/disk thumbnails.
  The folder context menu resets every contained issue, including nested folders.
  Background refreshes use bounded concurrency and refresh visible cover views on completion.
- Archive cover refresh extracts into an isolated staging cache, validates the image, updates
  both normal and previously preserved covers, and retains the old cover if extraction fails.
  Cleanup compares filenames consistently across macOS /var and /private/var aliases.
  Routine scans still reuse preserved covers; explicit reset adopts the current first page.

## Verification

- Current debug app builds successfully.
- Private local plugin regression suite: 9 tests passed before repository separation.
- Cover refresh plus smart collections: 16 targeted XCTest tests pass, including saved-cover
  replacement after first-page removal, failed extraction fallback, thumbnail invalidation,
  and streamed reading reset with and without chapter removal.
- Earlier targeted checks passed for catalogue/runtime recovery (27), reader shortcuts (7),
  folder deletion (4), and reading history/state/navigation (13).
- Final full macOS XCTest suite: 124 tests pass with zero failures. The back-navigation
  regression test now exercises the current external-navigation API rather than setting the
  obsolete return-to-search flag directly.
- Private local plugin WebKit fixture suite: all 6 cases passed before repository separation, including catalogue continuation,
  warm cache, chapter ordering, lazy image discovery, and challenge-page failure reporting.

## Scope and remaining limits

- Website availability, rate limiting, and verification requirements are external; offline
  fixtures do not guarantee live access. Initial remote catalogue discovery still proceeds in batches.
- Issue covers fall back to the series image if discovery fails. Reset cover regeneration applies
  to local comics; streamed reading reset clears history without forcing remote image downloads.
- Cover generation never changes comic contents. One-off local archive cleanup and catalogue
  configuration changes are recorded only in private notes and are not uploaded.
- The public repository starts from the current cleaned version on a single main branch.
  New commits use generic contributor attribution. No downloadable release is created.


## Repository separation — 2026-10-07

- Website-specific integrations and scraper scripts are private local files, excluded by
  `/plugins/` and `/scripts/` in `.gitignore`. Installed plugin copies, settings, sessions,
  and caches remain in local Application Support storage and are not changed by Git cleanup.
- The public repository retains the generic plugin runtime, example templates, and synthetic
  example-domain fixtures. CI must not depend on private integrations.
- Shared comments, tests, and documentation use generic source names. Private source details
  and backup locations belong in the ignored project notes.
- Earlier branch and tag histories are replaced with a single initial commit of the cleaned
  version at the owner's request. Private local backups preserve the old history. Unmerged
  old pull requests are archived; GitHub does not permit archiving merged pull requests.
  Merged PR references and cached commit URLs may remain; resetting branch history does not
  guarantee erasure
  from GitHub storage or third-party clones.

- Separation validation: 124 macOS tests, 4 generic JavaScript regressions, and 3 generic
  WebKit fixture cases pass. The private local plugin's 9 regressions also still pass.
  All 37 private integration files and their backup copies are byte-for-byte unchanged.
- The tracked tree contains no private integration paths or known source-specific/personal
  text matches. Keep private integrations, credentials, and local notes excluded from Git.
  Existing clones of the previous history should not merge or push their old branches back.

## Native visual polish — 2026-10-07

- Shared native SwiftUI surfaces give the sidebar, search popups, and download/torrent
  panels subtle charcoal gradients, static grain, and soft edge borders. No external
  shader package or service is required.
- Cover tiles share a whole-cover brightness highlight, edge highlight, and shadow across
  library, online, and collection views. Hover adds 0.08 brightness with a short fade;
  cover sizes and grid spacing are preserved.
- Loading covers use a small centered native spinner. The shimmer was removed after
  comparing local previews. Reduce Motion disables cover/sidebar hover animations;
  Reduce Transparency uses opaque panel surfaces.
- Debug build and the existing navigation layout test pass. Expanded and collapsed
  sidebar screenshots were reviewed; the search field remains centered.

## Offline plugin issues — 2026-10-07

- Readable plugin issues can be downloaded through the generic page-resource API. Website
  integrations remain private; this feature adds no website-specific code to the public app.
- Full original page images are stored under Application Support/ComicViewer/Offline in
  app-owned per-issue directories. Three page transfers per issue run concurrently, using
  the existing protected-image transport. Cookies are never stored in offline manifests.
- Downloads shows queue state, page counts, percentage progress, completion, cancellation,
  and failures. Source-browser recovery retries the download when its sheet closes.
- Completed copies appear in Home's Offline smart collection and persist in Downloads
  after relaunch. Cards expose an Offline badge and a quick remove action. Removal deletes
  the saved pages and manifest, and invalidates their thumbnails; reading history is kept.
- The reader prefers complete local copies without invoking the plugin or the network.
  Original page identities preserve reading position and chapters across online/offline use.
- Copies are published only after all images validate. Failure/cancellation removes staging
  files; missing pages cause a copy to be treated as unavailable rather than ready.
- Validation: all 128 macOS tests and 9 local plugin regression tests pass. Offline tests
  cover protected transfers, ordering, persistence, reader position/chapters, cancellation,
  and deletion. A full live source download has not yet been verified.

## Source verification illustration — 2026-10-07

- HTTP 403 errors show a small static robot with a lock, using native SwiftUI shapes
  and the app's charcoal/red palette. It appears in the catalog error view, source
  failure banner, and failed download rows. The source-browser recovery action stays
  available. This is a generic placeholder with no external image or service dependency.

## Download progress — 2026-10-11

- Archive downloads use delegate-backed URLSession download tasks. The async convenience
  API did not deliver intermediate download callbacks; a slow HTTP regression test now
  verifies percentages before completion, cancellation, and no saved cancelled file.
- Info popups and Downloads share a determinate red fill with the percentage inside.
  The Downloads bar has a fixed visible width. Unknown totals use a small spinner instead
  of a looping linear bar; plugin offline progress continues to count completed pages.
- All three DownloadRecoveryTests pass, including file validation and source errors.

## Timeline styles — 2026-10-12

- Settings → Reader → Progress offers Classic and Minimal timeline styles, persisted
  with reader.timelineStyle. Minimal is the initial choice when no preference is saved.
- Minimal uses an edge-to-edge one-point neutral track/fill without a position handle;
  chapter/issue markers are one-point dots contained within the line. Classic retains
  the original eight-point red track and round white handle.
- Both styles apply to chapter, issue, and series scopes and retain the drag target,
  thumbnail previews, and generous interaction area. Eight existing reader settings
  and page-scrubber tests pass; the macOS app builds successfully.

## Local MCP inspection — 2026-10-12

- Debug builds include an opt-in AppDebugBridge in AppDelegate.swift. Release builds
  exclude it. When launching a development build for UI work, quit the old instance
  and launch the current app with `--args --debug-bridge` to keep inspection available.
- tools/comic-viewer-mcp.py exposes get_state, get_recent_errors, and capture_window
  over stdio MCP. It uses private same-user file IPC in /tmp/comicviewer-debug-<uid>,
  with per-launch session IDs and no network port. No cookies/settings/payloads are
  exported; diagnostics redact authenticated links. No navigation or destructive tools.
- AppKit snapshots capture the app window's content on demand without desktop recording.
  Reader screenshots and live state were verified. Snapshots can omit external compositor
  content in embedded browser views. Error history samples reader, download, and plugin
  reports every 200 ms and keeps up to 100 events in memory.
- The server is registered locally in Codex as comic-viewer. A new Codex session or MCP
  reconnect is needed to expose its tools. Direct inspection is also available using
  `python3 tools/comic-viewer-mcp.py --call get_state` (and the other tool names).
- Five Python tests cover stdio handshake/tool discovery, error/image responses, private
  IPC, request/response cleanup, and timeouts. Debug build and live inspection pass.
  Setup and limitations are documented in DEBUG_MCP.md.

## Chapter card progress — 2026-10-12

- Library chapter cards and the reader's chapter picker show a thin proportional bar,
  pages read within the chapter, total pages for untouched chapters, and a Completed label.
- ChapterReadingProgress uses the half-open range from each chapter start to the next
  start (or comic page count). The displayed page counts as read, matching issue progress.
  Completed earlier chapters and current chapter progress follow the saved reading position;
  this does not introduce a separate history of individually read pages.
- The library reads the latest saved state rather than relying on a stale Comic value.
  Reset reading removes chapter progress while preserving the markers when requested.
- Five page-scrubber/progress tests pass, covering chapter boundaries, final chapter length,
  unread/reset states, and empty ranges. Debug build succeeds.

## Torrent backend feasibility — 2026-10-13

- experiments/libtorrent is an isolated Swift/C++ probe using a small C ABI and
  libtorrent 2.1.2. It does not change the production torrent manager or Xcode target.
- The generated 8 MiB loopback transfer passes: progress callbacks, partial pause,
  on-disk resume metadata restored in a fresh session, and byte-identical completion.
- The probe links local Homebrew dylibs. A distributable build still needs packaged
  dependencies, signing, and verification against supported macOS versions.
- Current app downloads use SwiftTorrent; the custom seed server supports HTTP(S)
  tracker announces. Download jobs do not restore after app restart, and seed pause
  is not implemented through the download-handle pause path.
- Next migration work and test limits are documented in the experiment README;
  public networking, other-client interoperability, and app relaunch are untested.

## Card alignment and reader return navigation — 2026-10-13

- Online info popover download progress fills the text column instead of a fixed width.
- CoverBox progress overlays attach to visible tile bounds so cropped images cannot
  hide them. Chapter bars use the same red fill and three-point track as comic cards,
  including completed chapters. Chapter titles include their total length as `(22p)`;
  separate read-page/completed captions are removed in both chapter grids.
- Escape from a local reader returns to the current comic's chapters when present,
  including markers added during reading and direct openings from shelves/collections.
  The next Escape returns to its series or originating section. Comics without chapters
  retain their existing return destination. Fullscreen state remains unchanged.
- Settings → Library → Card text offers Left/Center/Right caption alignment across
  local, online, search, collection, shelf, and chapter cards. The preference is stored
  in cards.textAlignment and defaults to Left. A chapter page-count toggle defaults
  on (cards.showChapterPageCount); the inline `(22p)` suffix uses secondary gray.
- Card badges anchor to CoverTile bounds rather than cropped image bounds. Shared
  metrics use 26-point badge sizes and 8-point corner insets across online, search,
  collection grids and shelves. Must-read stars sit top-left, reading badges top-right,
  and download/queued/progress controls bottom-right; offline strips follow the card clip.
- Catalog cards without mirrors or reading/catalog actions use a red broken-link circle
  in the download control's bottom-right position. The orange text pill is removed;
  the missing-link border is red, with a tooltip and accessible description retained.

## Page-turn performance — 2026-10-14

- ReaderNavigation cached page keys, present keys, and resolved chapter boundaries.
  Previously each chapter/timeline query walked every page and repeatedly resolved
  file URL paths. The cache rebuilds on configure, state load/reset, marker toggle,
  and deletion; renamed chapter labels remain live. Normal page changes reuse it.
- An isolated Debug benchmark with 417 generated page URLs and three chapter markers
  measured navigation plus repeated chapter/timeline queries at ~275 ms mean before
  and ~0.03 ms after. This measures navigation work, not total key-to-screen latency.
- Twelve real extracted local pages decoded at 2940 pixels averaged ~70 ms after;
  a separate warmed three-page ImageCache load averaged ~0.01 ms. Image decoding and
  cache behavior were not changed by this fix. The real-page fixture had 80 extracted
  images available; the 417-page navigation case uses generated identities.
- reader_page_ready logs elapsed time from reload request to image availability,
  including task scheduling, extraction/network and decode/cache work, but excluding
  SwiftUI composition and physical display presentation.
- Thirteen navigation, reader-session and image-cache tests pass, including chapter
  index invalidation after deletion/reset and remapping to a reordered page set.

## Ordered chapter reading lists — 2026-10-14

- Collections optionally contain readingOrder entries: story title/year, local comic
  path, stable start-page key, optional exclusive end-page key, completion and per-entry
  resume position. Existing collection JSON remains compatible. Reading order ignores
  the global collection item sort. Unlinked entries remain visible in place.
- Collections → New → Reading list creates a list; its detail supports adding/editing,
  choosing a comic/chapter, custom end boundaries, moving entries and marking completion.
  Library comic/chapter context menus expose Add to Reading List. Shelf mode presents
  an explicit reading-list opener rather than unrelated volume navigation.
- Reader arrows cross story boundaries in list order, including different files. Up Next
  follows the list; unlinked next entries stop with an explanation instead of being skipped.
  Escape returns to the list. Separate entry positions persist on exit, entry changes,
  section changes, and normal app termination; sudden crashes can lose unsaved list position.
- Stable page suffixes survive new extraction folders; missing/ambiguous page keys fail
  rather than opening the wrong chapter. Source files and chapters are not rewritten.
- Seventeen reading-list/navigation tests pass, including cross-file steps, progress
  round-trip, pending entries, range validation, resume clamping and legacy decoding.
- Personal list manifests and matching scripts live only in ignored .local-backups and
  the user's Application Support collections directory. Preserve entry IDs and progress
  when extending an existing list; do not embed a user's stories/paths in public source.
- Reading-list rows with no linked comic (Needs chapter) use a lighter gray background
  than linked rows, while retaining their text label as an additional visual distinction.
- ReadingListEntry has an optional series label, shown in the row subtitle, entry editor,
  and Up Next. It remains backward compatible with entries lacking a series. Personal
  imports match by series plus story title to keep identically named stories distinct.
- Reading-list tables use a centered maximum width of 1000 points, narrower centered
  index/year/series columns, and a Pages column. Counts use the reader's story bounds,
  including custom end markers; unknown/unlinked entries show a dash. Background
  inspections group by source and list archive entries without extracting page images.
- Reading lists now use the standard GridStyle comic-card grid instead of the table.
  Cards retain custom order with numbered badges, show series/year and gray page totals,
  honor caption alignment/page-count preferences, and provide edit and context-menu actions.
  Missing chapters use lighter cover placeholders. Saved entry progress is a red cover bar.
- Chapter images are cached as compact JPEGs keyed by archive fingerprint and page key;
  targeted 7-Zip extraction falls back to targeted unar extraction, without extracting the
  entire volume. A serial utility queue prevents competing cover extraction processes.
  Repeated scrolling reuses the same chapter-specific disk and thumbnail caches.
- Nineteen reading-list/navigation tests pass, including selected-page thumbnail content
  and compact-cache reuse. Targeted thumbnail generation also passes on an actual CBR.
- Reading-list card captions are minimal: chapter name plus optional gray page total.
  Ordinal badges, year/series subtitles and status captions are removed; the pencil edit
  button, standard card metrics, red progress bar and lighter unlinked placeholder remain.
  Year/series data stays available in the entry editor and does not affect custom ordering.

## Automatic streamable ZIP conversion — 2026-10-18

- Settings → Library → Faster loading has a persisted, default-off automatic conversion
  switch. Newly discovered local archives enter the same serial background queue as manual
  conversion; existing archives remain available through the manual maintenance button.
- Discovery snapshots establish an initial baseline and are recorded while disabled, so
  enabling does not unexpectedly rewrite the whole library. Pending automatic jobs survive
  relaunch. Disabling clears waiting automatic jobs; an active conversion can finish.
- Enabled library roots are monitored with debounced FSEvents. New files must stop changing
  before conversion. Rescan requests received during a scan schedule a follow-up scan.
- Conversion retains paths, image bytes, and chapter/reading state. The shared archive
  fingerprint is checked before replacing a source to avoid overwriting a changing copy.
- Verification: all 13 ArchiveTests pass, including discovery persistence, disabled-state
  baselining, duplicate avoidance, lossless conversion, ZIP no-op, and failure preservation.

## Timeline hover previews — 2026-10-21

- Page timelines show the thumbnail and page number at the pointer on hover, without
  changing the reading position. Click/drag still selects a page, and dragging keeps
  the preview. Leaving the track dismisses it; page-source changes and view dismissal
  cancel obsolete thumbnail requests and clear the preview.
- Verification: debug build succeeded and all five PageScrubberTests passed.

## App-wide cursor behavior — 2026-10-21

- The timeline shows the pointing-hand cursor on hover.
- Cursor autohide now belongs to the persistent app root, not only the reader. While ComicViewer
  is active, movement reveals the pointer and restarts a three-second idle timer across sections;
  losing app focus reveals it. The root tracks visible windows and also tracks windows delivering
  pointer events, covering launch timing and newly focused panels.
- Debug build succeeds; the app was restarted with the change.

## Continuous timeline hit area — 2026-10-22

- Page and series timelines each use one continuous hover target for cursor changes. This
  avoids overlapping cursor/preview hover handlers switching between hand and arrow.
- Series timeline segments have no one-pixel gaps or divider slits, and both scrubbers
  provide a transparent full-track hit shape for clicking and dragging.
- Debug build succeeds and the app was restarted.

## UI performance phase 1 — 2026-11-16

- `LibraryComicSort` in `Sources/LibraryView.swift` handles local-library Recently Added and
  Last Read sorts with decorate-sort-undecorate. Date metadata is extracted once per candidate;
  the comparator only compares prepared dates, localized titles, paths, and original indices.
  Descending date order, missing-date fallback, title/path tie-breaks, and stable identical-key
  ordering are retained.
- `CentralStore.lastReadDate(forKey:stateDirectory:)` allows isolated reading-state lookup tests;
  the app's regular overload preserves its state-directory setup behavior. Sorts resolve fresh
  metadata on every derivation, so a new reading timestamp affects the next Last Read order.
- `ReaderPerformance` now records separate signpost intervals/metrics for key extraction,
  prepared sorting, and total derivation, tagged with sort mode and item count. No comic titles
  or filesystem paths are logged.
- `Tests/LibrarySortTests.swift` covers descending Recently Added dates, missing creation dates,
  missing Last Read state, identical dates, title/path tie-breaking, repeatability, one metadata
  lookup per comic per derivation, and reordered results after a reading-state timestamp update.
- Verification: focused Debug build and all 3 `LibrarySortTests` pass. The Debug app launched
  with `--debug-bridge`, and ComicViewer MCP reconnected. No before/after performance trace was
  captured; no timing improvement is claimed.
- Metadata-key extraction remains synchronous in the SwiftUI view derivation (one lookup per
  comic). Moving it off-main needs asynchronous derived-state and stale-result handling and was
  deferred to keep this phase small. `SmartCollections.swift` already precomputes Recently Added
  dates once per comic in the current working tree and was not changed.
- The checkout contains extensive unrelated pre-existing modifications. They were preserved;
  nothing was committed or pushed.

## Library organization, navigation, and preferences — 2026-11-16

- Local folder grids retain actual filesystem levels, including empty folders. Directory listings
  are captured during the existing background scan; SwiftUI layout does not enumerate directories.
- Library cards support long-press arrangement with persisted custom order. Ordinary comic-on-comic
  drops create a real folder; folder drops move files. Context menus provide rename, move, and
  subfolder creation. File moves reject collisions/cycles, stage reading-state migration, and
  remap collection and reading-list references. Existing destinations are never overwritten.
- Collection cards accept portable local/online item drags, support long-press item reordering,
  and create collections from item drops. Dropping onto the Collections sidebar creates a collection.
- Refresh buttons and Cmd+R use the focused window/sheet's refresh action, including Settings,
  Downloads, Torrents, Online, and reader page reload. Reader refresh preserves page position.
- Escape retains reader origin rather than diverting to newly discovered chapters. Issue continuation
  retains origin too. Local/collection context, per-collection searches, navigation history, and local
  filters/sort are retained; router snapshots and vertical offsets persist across relaunch. Online's
  existing in-session catalog stack, scroll anchors, and selection are preserved on section switches.
- Keypad 4/6: previous/next chapter; keypad 7/9: current chapter start/end. Shortcut help is updated.
- Settings uses a sidebar and native grouped Reader/Appearance forms. Appearance has an optional
  clock at top left/center/right, also shown in the reader. Clock defaults off.
- New previews retain resume state but do not update Recently Read. Reading qualifies at 30 active
  seconds, or 10 active seconds across at least three sampled pages. Prior history remains readable;
  quick previews of an existing read preserve its prior timestamp. Inactive/loading time is excluded.
- Verification: Debug build and 55 focused tests pass (organization, qualification, state persistence,
  navigation/history/continuation, reader, smart collections, sorting, catalogs, and settings).
  Native Settings snapshot inspection exposed a translucent sidebar contrast issue; its background
  was made opaque and its controls matched to the app palette. Unrelated existing edits are retained.

## Measured UI performance pass — 2026-11-16

- Sampled the running Debug app and compared Home/Library/Collections navigation before/after a
  targeted optimization. Home took 8.32/9.87 s to acknowledge commands, with 95.5/87.7% one-core CPU
  in the following sampled intervals. Main-thread samples concentrated in Home remote-history
  derivation, repeatedly rebuilding 1,931 page bindings across 30 saved issues.
- RemoteReadingHistory now caches only stable page/resource bindings, outside Observation, with
  issue-change/reload/removal invalidation and the existing 60-entry retention bound. Saved reading
  position and offline availability remain fresh. LibraryView derives shelves once per evaluation
  and uses LazyHStack for horizontal shelves.
- Synthetic 30-issue/1,950-page benchmark: median 162.99 ms before, 11.35 ms after; initial cold
  derivation 166.24 → 94.58 ms. Home UI acknowledgement 1.41/1.50 s after, sampled CPU 15.7/8.2%.
  A second warm run reproduced 1.47/1.50 s Home and 1.11/1.04 s Library acknowledgements.
- Remaining: one first-Library-after-restart outlier was 14.86 s. Navigation Instruments trace
  still records six hitches up to 1.083 s. Sampling the 700 ms Library stall attributes most app
  stacks to local sorting and repeated Comic.title/TitleCleaner work. Do not claim hitch-free UI,
  a cold-start fix, reader/scrolling FPS improvements, or causation by the previous feature patch.
- Added tools/profile_ui.py and HomePerformanceTests (cache freshness + repeatable model workload).
  All 39 targeted tests pass. Updated Debug app is running. UI_PERFORMANCE_RESULTS.md contains
  scope, methods, caveats, reproduction commands, and remaining work. Raw personal runtime traces
  and JSON remain only in ignored .local-backups/ui-performance-2026-11-16/.

- Final uninstrumented fullscreen repeat matched the original 1470×923 window: Home command
  acknowledgements 1.331/1.322 s, sampled CPU 8.7/8.5%. UI_PERFORMANCE_RESULTS.md uses this
  matched-geometry repeat as the primary after comparison; earlier maximized-window runs are
  separately identified. All raw runs are retained.

## Buffered chapter/issue number shortcuts — 2026-11-16

- Reader number-row and keypad digits now build a 1-based number, committing one second after
  the final digit (1 then 0 selects chapter 10). Enter/keypad Enter confirms, Backspace edits,
  and Escape cancels a pending number before leaving the reader. Auto-repeat digits are ignored;
  invalid/zero/overflow/out-of-range input leaves the reading position intact with a message.
- Bare Q/W/O/P replace the old 1/2/9/0 actions respectively: comic start, chapter start, chapter
  end, comic end. Those letters were unused. Command/Option/Control chords are passed through;
  Shift+arrows retains chapter stepping. Old keypad 4/6/7/9 navigation is superseded by number input.
- With no current chapters, numbers select immediate local sibling comics in natural filename
  order, opening at page zero. NumberedIssueNavigator checks the entire sibling set for manual
  chapters and embedded ComicInfo bookmarks before allowing this fallback. It runs on a separate
  actor, extracts only ComicInfo.xml when needed, and caches archive checks by archive/sidecar
  fingerprints (bounded to 256), with fresh saved-chapter checks on every request. No recursive
  scan or image extraction occurs. Existing origin/collection context is retained on issue jumps.
- Pending work cancels when the comic changes, reader disappears, app deactivates, or another
  navigation command arrives. Delayed jumps recheck generation, route, window, modal/text focus,
  and overlay state; cancelled inspections cannot open a file later.
- README and in-app shortcut help updated. Debug build and 29 focused tests pass, covering number
  buffering/editing/overflow, chapter order, natural issue order, range checking, any-sibling chapter
  exclusion, archive/sidecar cache invalidation, cancellation, and existing reader/navigation behavior.
- Added two isolated NSWindow key-event integration tests. The final interactive run skipped both
  because the host could not acquire an active foreground macOS session; do not claim full live UI
  verification. A prior isolated issue-switching event test passed, but the final reported result
  remains 29 passing logic/navigation tests and two UI checks unavailable in the current session.
- Pre-existing working-tree edits, including the mobile Xcode scheme, are preserved. No project
  regeneration, commit, or push was performed for this change.

## Shortcut grouping adjustment — 2026-11-16

- Q/W now select chapter start/end; O/P select comic start/end. This supersedes the previous
  Q/W/O/P assignment. Reader handling, shortcut help, README, and existing UI checks updated.

## Home snapshot and cover performance — 2026-11-16

- Home now uses a versioned, cancellable background snapshot; unchanged route returns are O(1)
  cache lookups. ReadingStateRevision, remote/offline revisions, dismissals, and library contents
  invalidate it. Reader return refreshes one issue instead of recursively scanning the library.
- Cached title cleanup/precompiled regexes, decorated title sorting, cached folder listings, and
  deduplicated scroll-memory writes reduce view work. Root FSEvents watchers now run with automatic
  conversion disabled; navigation only falls back to scanning if discovery has not run or watchers
  are unavailable. Explicit refresh still scans. All-library cover prewarming/extraction removed.
- Standard cards request 300px longest edge at 1× and 600px at 2×, including Home and Smart Collection
  items. Local thumbnail memory/in-flight identities include size. New disk JPEGs use quality 0.78.
  Decoded cache budgets: local96MiB/800entries, remote64MiB/320entries; total RSS is not bounded by
  these limits. Offscreen cards release their view-held images. Original comics remain intact.
- Fresh same-window (1470×871), same265comic Debug comparison: Home acknowledgements1494.9/1446.0ms
  ->352.9/347.1ms (~4.2× mean); Library1054.6/1187.2->312.4/359.1ms; Collections762.1->439.6ms.
  Bridge/input overhead is included; no new FPS, hitch-free, cold-start, or all-covers-ready claim.
  Snapshot builds stayed2 across switches; latest backgroundbuild183.4ms. Seven shelves and cards
  verified via native accessibility positions/titles; zero debug error events. CurrentPID24430.
- AppKit capture omits SwiftUI scroll-view contents on this system. Apparent blank screenshots
  prompted layout experiments; native AX confirms headings/cards. Layer-render/geometry debug
  experiments were removed. Screen-recording permission unavailable; do not claim visual/compositor QA.
- 64 targeted Swift tests pass;14 affected tests rerun pass;5 Python MCP tests pass.3000comic fixture
  backgroundbuild640.7ms,100unchangedrequests0.053ms combined. Final Debug build succeeds and running.
  UI_PERFORMANCE_RESULTS.md documents scope and limits; raw data/backups under ignored
  .local-backups/ui-performance-home-fast/. No commit, push, or project regeneration.

## Thumbnail cropping, Recently Added grouping, and rename persistence — 2026-11-16

- Reader chapter thumbnails use the shared 2:3 CoverTile with scaledToFill, replacing padded
  aspect-fit images. Existing library cards already use this crop; an experimental GeometryReader
  wrapper was removed after timing checks showed extra layout overhead. A pixel test renders a red/green/blue landscape fixture into a portrait tile and verifies
  only the central stripe remains at the top, bottom, and sides (no stretching or letterboxing).
- RecentlyAddedEntry groups sibling local comics by containing folder, including configured library
  roots; multiple files produce a folder/count card, single files remain direct entries. Group order
  follows the newest member, with a natural-title representative cover. Home snapshot and smart
  collection agree, searches match member titles, and collection sorting applies to group titles or
  member reading/progress data. Opening a group navigates to the real library folder. The Recently
  Added collection reuses the versioned background Home snapshot, avoiding new filesystem work in
  view evaluation. Other smart-list semantics and reader shortcuts are preserved.
- LibraryLocationIndex persists volume UUID/inode/birth time per location and bookmark data for roots
  in Application Support/library-locations.json. Scans detect path changes before publication; root
  bookmarks follow Finder renames after restart. Copies are distinct; hard-link ambiguities are not
  guessed. External cross-volume copy/delete is not identifiable by this mechanism; in-app Move
  migrates data explicitly. Tracking begins at the first scan; historical losses aren't inferred.
- LibraryStateRelocation stages path-hashed state JSON without discarding unknown fields, preserving
  legacy modification timestamps, named chapters, absolute page references, progress, qualification,
  and rotation. Target conflicts preserve both records and report failure. Old state backups are
  removed after collection/reference updates and successful index persistence. Archive sidecars
  follow archive renames. Moves refresh roots/watchers, hidden paths, dismissals, manual order,
  navigation snapshots/history/scroll keys, and an active reader's persistence destination.
- macOS /var vs /private/var aliases require CentralStore.key for hashed state targets and stable
  canonical index keys. Path-prefix boundary tests prevent similarly named folders being remapped.
  Renaming an original and putting a replacement at its old path is covered; progress is re-read
  after committing migrations so it cannot appear on the replacement.
- Final verification:44 targeted Swift tests pass;11 crop/group/relocation tests rerun pass after
  removing the layout wrapper; git diff --check passes. Updated Debug app PID28038 is running with
  --debug-bridge. Live265comic library reports45RecentlyAdded entries/seven shelves, two snapshot
  builds unchanged across navigation, no active scan, and no debug errors. Native card200×335pt.
- Final timing run completed Collections481.7ms/Library369.3ms/Home362.9ms, then missed a Local key
  event and timed out. Only these completed samples are retained in ignored
  .local-backups/library-polish/ui-final-partial.json. Earlier completed exploratory run with the
  extra GeometryReader measured Home682.9/636ms and motivated its removal. No new full-repeat or
  frame-time claim. UI_PERFORMANCE_RESULTS.md documents the limitation. No project regeneration,
  commit, push, or changes to the pre-existing mobile scheme were made for this task.

## Saved collection actions and complete collection audit — 2026-11-17

- Manifest Destiny in Skybound was a legacy online item with plugin-prefixed ID/page but no
  RemoteComic payload. Collection opening previously searched only loaded root/stack cards then
  silently opened the website. CollectionOpening now resolves the saved source URL through the
  installed plugin without loading all roots; it distinguishes series catalogs, readable issues,
  and ordinary website links. Missing/disabled plugins and source failures stay in-app. Generic
  unique exact-host recovery handles older slug-only source favorites. No site-specific source
  implementation was added. Shared PluginComicOpener.showCatalog preserves Collections return.
- Audited22collections/178cards (21local/157online), plus130reading-list entries. Found/repaired
  two missing action payloads: Manifest Destiny and Batman Creature Of The Night (2017). Preserved
  originalIDs, titles, flags, memberships. Full22JSONbackup and before/after audits are in ignored
  .local-backups/collection-opening/, with COLLECTIONS_AUDIT.md and repairs.json.
- All9readable-source cards now have action/source metadata;148GetComics website/download cards
  are intentionally different. Three local references point to2missing locations: Punisher Circle
  of Blood archive, and Daredevil by Frank Miller and Klaus Janson folder (in2collections). No
  matches under configured root; no guessed relinks/deletions/downloads. All87linked reading-list
  entries exist;43entries unlinked. Three shared download pages represent distinct volumes, kept.
- Audited shared save paths (menus/bulk/drag). CollectionStore.add upgrades existing legacy action
  payloads. Stable source-page matching repairs old slug membership without duplicating modern
  cards; distinct authoritative IDs/shared download-page volumes remain separate. User title and
  mustRead are retained; checkmarks/toggle use the same identity rule. Missing local opens report
  a clear error and cancel prior pending online opens.
- Live verification: Manifest Destiny opens48issues inside app; issue1 actually rendered reader
  page1/131. Batman Creature Of The Night opens4issues inside app. Returned to Skybound collection;
  cleared temporary root search input. Current updated appPID31656, debugbridge active.
- Startup testing caught FSEventStreamCreate blocked in open() on main while watching Downloads.
  DirectoryWatcher stream creation/start/callbacks/stop now share a utility State queue; handlers
  dispatch to main. State lifetime survives queued teardown. isStarting prevents redundant scans
  while a watcher is being created. External discovery/rename/navigation tests pass.
- 45targeted Swift tests pass in /tmp/comic-collections-audit-verified.log; git diff --check passes.
  Added read-only tools/audit_collections.py (no network/mutations) and private audit report. Scope
  is stored actions/URL structure/file existence, not uptime of every mirror or chapter bounds.
  No commit, push, project regeneration, or installed-plugin edits.

## 2026-11-17 — Native cover reuse, prepared directory indexes, reader work

- User authorized Swift performance work (no Rust): prepared section data, recycled cover cells,
  archive/decode/prefetch, large-library indexing, trace-led rendering improvements. No agents.
- Sources/BrowseKit.swift now has RecyclingCoverGrid/Cell/CoverRecyclingLayout. Used for local
  Library/folders and lazy Home horizontal shelves. Keep collection class registration AFTER
  collectionViewLayout assignment (before caused NSNib startup crash). Cell identity resets old
  SwiftUI state, revision checked on willDisplay to prevent stale retained offscreen content.
  Existing SwiftUI card buttons/menus/drop/longpress stay. 200x340 host, actual AX card200x335.
- LibraryDirectoryIndex prepared detached on scan, O(1) unfiltered per-directory lookups,
  targeted progress update; filtered legacy fallback retained. Deterministic group tie-breaks.
  URL folder trailing slash normalized to match existing groups. Debug fixture9600comics120series:
  initial3989ms/120coldlegacy vs268msbuild+3.01ms/1200indexed; finalrepeat4418/302/3.24 under load.
- SourceOpener local scans cancellable detached with generation guards; FileScanner sorts cached
  names/paths. ArchiveOpener fallback scan detached; streamed initial cover/resume/next/ComicInfo,
  does NOT eagerly extract each chapter image. Session ensurePage allows late chapter thumbnails.
  60chapter validPNG fixture extracts3images, keeps60chapter metadata, chapter59thumbnail works.
- ReaderPageSource decodes each archive neighbor once available; utility prefetch max3, respects
  cancellation. ImageCache oversize page eviction fixed (old entries evicted before visible page).
  ArchiveStreamer generations stop stale cleanup clearing newer jobs.
- LibraryLocationIndex.identity inode uses lstat (FileManager attributesOfItem fetched xattrs
  and stalled). Preserve original volumeUUID and URLcreationDate text so saved identities match.
  Regression verifies legacyidentity files/folders/symlinks plus prior relocation tests.
- AppDelegate diagnostics also opt-in PERFORMANCE_DIAGNOSTICS; ordinary Release excludes bridge.
  tools/profile_ui.py --native-menu, partial JSON with complete:false. DEBUG_MCP docs updated.
- Final Debug runs /tmp/comic-perf-regressions.log40tests and final-tests2.log26tests pass; Python5.
  Earlier core39 passed. Last run skips XCTest measure wrappers because Apple source symbolicator
  waited in fopen, not archive code (sample /tmp/comic-perf-test-wait.txt). Functional cases pass.
- Baseline Release .local-backups/performance-native/baseline-ui.json/35sbaseline-hitches.trace:
  265comics1470x871. Home393.5/365.2msack,CPU3.2/1.2%; Library387/345.6,CPU1.7/1.8;
  Collections475.5,CPU3.4.62hitches max166.66ms,total1816.61ms;9potentialhangs max118.68.
  NOTfirstframe timings (AppleScript+200mspolling). Rawtime-samples notsymbolicated, no custom
  renderer justified. Current Release scan waiting in macOSdirectoryopen, watcher too; mainUI/MCP
  responsive but0library. Accessibility now errorsnotallowedassistiveaccess; do notbypass/change
  permissions. Inodefix moved stall pastxattrs intoNSFileManagercontentsOfDirectory. No valid
  aftertrace; cannot claim liveUI/hitch improvement. User asked asynchronously about macOSdialog.
- Earlier Debug live full265:Home14hostsinitial, Library+3scrollcycles70hosts123configs (reuse,
  notprovenallocationceiling). AppKitcapturesomit SwiftUIscrollcontents;AXgeometrycorroborated.
  Need finish Releasebenchmark test /tmp/comic-perf-release-benchmarks2.log (ENABLE_TESTABILITY=YES)
  and record results; production Releasebuild without testability alreadypassed afterfinalcellfix.
- Comprehensive report appended UI_PERFORMANCE_RESULTS.md; no commits/push/project regeneration.
- Release benchmark completed6tests pass: /tmp/comic-perf-release-benchmarks2.log.
  9600comics legacy120=3412.09ms,indexbuild293.23ms,indexed1200=2.91ms (optimized,testabilityYES).
- Final code review fixed mixed-selection resume: one supported image among unsupported files
  still gets folderstate key; ReaderSession cancellation test now covers that regression.
  Final Debugrerun /tmp/comic-perf-mixed-selection.log; final Releasebuild same diagnostic/testable
  settings /tmp/comic-perf-release-final-build.log. Check completion before reporting.
- Completed final reader rerun4tests pass /tmp/comic-perf-reader-final.log; generated valid PNG
  fixtures replace CRC-warning base64 and async-opening regression asserts actual decoded page.
  Final optimized diagnostic build **BUILD SUCCEEDED** /tmp/comic-perf-release-final-build.log.
  66uniquefocusedDebugtests+6Releasebenchmarktests+5Pythonprotocoltests validated thisphase.
  No matching liveaftertrace; retain limitation in finalreport. Final source diff --check clean.

## Performance follow-up: idle recording
- User reports app now much faster/snappier/smooth; agreed to measure. Current optimized app
  PID42079, MCPoffline (launchedwithout--debug-bridge), Accessibilityosascriptdenied.
- Recorded35secAnimationHitches .local-backups/performance-native/after-manual-hitches.trace
  andexportedhitches/hangsXML. User explicitlyconfirmed "did nothing" duringrecording.
  Treat ONLY as idle sample:63hitchrecords max66.664ms sum1799.928ms;13potentialhangrecords
  max60.692ms sum569.473ms. Do NOTcompare to activebaseline or claimliveimprovement.
- Askedasync readiness for35secactiveHome→Library→Collections→Home anddown/upscroll; options
  Ready—startrecording / Later. Waitforanswerbeforestartingnewtrace. Noapp/sourcechanges.

## Active-use recording after user said ready
- User said ready; instructed35secHome→Library→Collections→Home then down/upscroll.
- Captured PID42079 via AnimationHitches35sec, saved successfully to private
  performance-native/after-active-hitches.trace (758MB). Both hitches/potential-hangs XML exports
  failed exit10: Fatal error reported in run1 / Unexpected internal error.
- Readonly sqlite RunIssues.storedata ZISSUE: type2 subtype0 message Data stream: Time Mapping.
  App stillrunning. Do NOTreporthitch/frame/speedupnumbers from invalidtrace. TOCexport final
  diagnostic stillpending session70808,pid43470. Noappcode/permission/librarychanges.
- TOC export completed (after-active-toc.xml); it contains table metadata but does not recover
  valid hitch durations. Both actual data queries failed. No numerical active-use result available.

## 2026-11-17 — Catalog sorting and shuffle controls

- User approved explicit shuffle toggle, sort disables shuffle, right-click Shuffle again,
  oldest/newest publication date order, and per-catalog saved choices. Modified BrowseView and
  BrowseKit only for app code; preserve other uncommitted work.
- BrowseState owns RandomShelf plus UserDefaults-backed online.browse.<sourceKey> settings.
  chooseSort disables shuffle even if choosing current title sort; toggle off restores sort,
  on reshuffles; reshuffle separate context menu. Letter jump disables/saves shuffle without
  triggering a later reset that would override the chosen letter. orderingRevision resets grid
  window independently of cached display token, so toggling random doesn't re-sort the catalog.
- Sort menu uses explicit buttons (rather than Picker setter/onChange, which misses selecting
  the already chosen option). yearDesc raw name retained; new yearAsc; labels Date: newest/oldest.
- Date parser decorates once per item before sort, publication metadata then title/filename
  fallbacks including year-month/day, named months, parenthesized years. Ignore collection/upload
  identifier. Prefer filename date to bare title year (book1941 actual1979), partial year entries
  follow dated entries within year in either direction, completely unknown dates always last.
- Shuffle rail is real plain Button with accessible state/help and Shuffle again context menu.
  On click toggles rather than always reshuffling. Existing windowed rendering retained.
- 19 focused tests pass /tmp/comic-catalog-ordering-final-tests.log (5 new ordering,11 CatalogTests,
  3 NavigationMemory). Final optimized build pending /tmp/comic-catalog-ordering-release2.log.
- Current app PID45374, diagnostic bridge active. Live AX works now. Heavy Metal selected and
  Date oldest chosen: count full489 instead of Random200, but first live build exposed date
  fallbacks now fixed in pending final build. Need relaunch same Releasewith--debug-bridge,
  select Heavy Metal, verify ordered dates and shufflebutton/context menu, leave Date oldest.
- Earlier backup .local-backups/catalog-ordering holds BrowseView/BrowseKit before task.
  README documented controls; no commits/project regeneration/plugin edits/permission changes.
- Final optimized build succeeded /tmp/comic-catalog-ordering-release2.log; final19tests passed.
  App relaunched gracefully with --debug-bridge, now PID46333. Heavy Metal restored its saved
  oldest-first choice across restart and source switching. Native AX and MCP screenshot confirm
  full489 issues, April1977 first then May/June/July/August; shuffle inactive.
- Live toggle shows Random200of489/on and489/off; native realbutton hasAXPress+AXShowMenu.
  Actual right-click menu contains Shuffle again; clicking changes visible random issues (read
  AFTER next UI turn; an immediate read in same AppleScript is stale). Re-selecting same Date
  oldest while shuffled disables it. No errors in MCP events. GetComics preference restored to
  default title+shuffle during test cleanup. Final left HeavyMetal chronological with MCP active.

## 2026-11-17 — Remove Heavy Metal utility folders
- User asked why three top folders exist and to remove them. They are source-generated navigation
  shortcuts (download-only + two upload roots), not local filesystem folders.
- Updated existing local ignored plugin plugins/archiveorg-comics/heavy-metal-ia-2.0.0.js,
  version2.0.1, merged root catalogs:[]. Kept legacy download-only handler, all issue IDs, metadata,
  mirrors, covers, pages, and both uploads unchanged. Stable filename/sourceURL retained for updates.
  No site-specific changes in app code. Backup .local-backups/heavy-metal-folder-cleanup/.
- Updated plugin README + existing regression assertion; six Node tests pass in
  /tmp/comic-heavy-metal-folder-tests.log (preserved combined scan coverage and400+page sources).
- Installed THROUGH app Settings→Sources→HeavyMetal Update plugin (local sourceURL reload).
  Registry confirms v2.0.1 scriptHash798a2e5139a821c3b94f37c72657e0c2e378efc5c4923f54c1c4db7fa1d3e06d.
  Same appPID46333/MCP active; no restart/build/signing/permissions changes.
- Closed Settings. Live AX + MCP screenshot confirm 489 issues, no three folder labels/cards,
  oldest-first April1977 at top. Existing downloads/history remain; no comic opened for testing.

## 2026-11-17 — Sources settings scrolling (active work)
- User reports low frame rate scrolling Sources. Original optimized appPID46333 initial9sec
  globalCGEvent scroll replay +8secsample used7.03CPU seconds,458events. Raw sampler/backup in
  .local-backups/settings-scroll/. Main thread heavy SwiftUI layout/accessibility graph work.
- A SwiftUI-hosted-content-in-native-scroll prototype had layout feedback with real controls;
  abandoned completely (do not restore SettingsScrollView tests/helper). Plain button/static
  GroupBox styles alone showed no Release improvement (7.13s/9s), also abandoned.
- FINAL approach: NativeSourcesSettingsPane in Sources/SettingsView.swift, NSScrollView plus
  native NSStackView/NSTextField/NSSwitch/NSButton, keeping all former callbacks in SettingsView.
  Arrays compared to rebuild only actual source/plugin row changes. URL/note updates retain
  controls/editor. Native SourcesScrollView manually sizes document with fixed viewport-derived
  width constraint; avoid deriving viewport width from document intrinsic size (shrunk to268px).
- Native width fixes tested40plugin fixture, editor persistence, validation, performClick dispatch,
  scroll offset retention. Seven tests passed /tmp/comic-settings-native-final-tests5.log.
  Last row distribution/hugging adjustment rerun pending tests6; final optimized build pending
  /tmp/comic-settings-native-final-release3.log. Keep no untested prototypes in final source.
- AppDelegate read-only diagnostic keyWindow field added; DEBUG_MCP docs explain scope. Important:
  macOS/Codex/user can change foreground between tool calls. Earlier global replay CPU numbers
  without keyWindow-before/after are exploratory, not a rigorous speedup ratio. Final measurement
  must activate+AXRaiseSettings, select Sources, verify keyWindow=ComicViewerSettings, then run
 9sec scroll within ONE awaited exec_command(yield_time_ms:10000), with sampler parallel ifwanted.
  Do not query/capture during timed replay. Record before/after keyWindow for validity.
- Current user app DebugPID52336, MCP active. Latest screenshot after fixed width shows complete
  native Sources fields/rows (both panels full width), but last alignment change pendingbuild.
  Sources was selected by live AX; user may change panes while we work. Do NOT assume selected
  pane or foreground from prior calls. SourceURLinput and developer sheet worked in first QA;
  repeat native field editing/Done after final build. No actual adds/deletes/toggles/downloads.
- Native test helper NSWindow fixed700x300 viewport requires explicit size bounds; tests ensure
  doc width>650+same clip width, docheight>1000, editor retained, callbacks fire. See CatalogTests.
- Existing user plugins/config/history preserved. HeavyMetal localplugin2.0.1 cleanup stillintact.
- COMPLETED Sources settings fix. Finalnative source viewport width controlled by explicitdoc
  width constraint, updated on viewportframe/layout; overlay scroller. Row distribution fill and
  low horizontal hugging on text stacks align actions at right and retain complete metadata.
- Seven tests pass /tmp/comic-settings-native-final-tests6.log. Release build passed
  /tmp/comic-settings-native-final-release3.log. All transient native-host/cheap-style experiments
  removed. Final appPID53021 Releasewith--debug-bridge, SourcesSettings open, header/rowsverified
  through MCP screenshot (activate+AXRaise+capture in SAME exec for correct keywindow).
- Validated final 9.036sec replay460events +8secsample:0.79CPU seconds=8.74%onecore.
  keyWindow Settings beforeANDafter, measuredentire9sec in oneawaited20secexec command to avoid
  foregroundswitches at toolyieldboundaries. Raw native-final-scroll.json/native-final-sample.txt.
  Earlier7secCPU readings lackedkeyWindowvalidation: exploratory, NO rigorous speedup ratio/FPS.
- Live actualnative input via keyboard toexample.invalid: Add enabled, cmdA/deleteclears disables;
  no Add clicked. DeveloperToolsHeavyMetalnativebuttonopenssheet andDonecloses. No sources/plugins
  added/removed/toggled/updated in thisperformancephase. Userpreferences/history/downloads kept.
- AppDelegate only new diagnostic keyWindow field, DEBUG_MCP docupdated. UI_PERFORMANCE_RESULTS
  has finalresults/limits. Final SourcePaneleftSourcesopenforuser with URLfieldempty (focusring).

## 2026-11-17 — Home horizontal shelves scrolling
- User reported Home Continue Reading/etc would not scroll sideways. Reproduced via MCP Home
  capture and targeted AXScrollRightByPage: first card stayed x86 and no horizontal scroll range.
- Custom CoverRecyclingLayout failed in nested SwiftUI Home. Explicit custom document-frame
  sizing worked in a standalone fixture but did NOT fix actual nested Home; discarded it.
- FINAL: horizontal RecyclingCoverGrid uses NSCollectionViewFlowLayout.scrollDirection.horizontal,
  item200x340, spacing20, sideinset30. Vertical grids retain unchanged custom constant-time layout.
  Same recyclable cells, cover cache, actions, and vertical-wheel forwarding. No settings/plugin edits.
- Added nested ScrollView/LazyVStack regression in Tests/ImageCacheTests.NativeCoverRecyclingTests:
  real scrollToItems reaches lastcard29, horizontal wheel shifts firstcard, resizing keeps extent.
  Existing10kvertical-visible-rows test passes too. /tmp/comic-home-horizontal-nested-tests.log2tests.
  Initial failing XCTest baseline stalled in Apple symbolication; stopped originaltest run.
- Final Release build passed /tmp/comic-home-horizontal-final-release.log; source diffcheck clean.
  Final appPID57001 Releasewith--debug-bridge; library265,shelves7,RecentlyAdded45. Same appdata.
- Live FINAL Release AX ScrollRight sets ContinueReading horizontal fraction0.728971962617 and
  RecentlyRead0.463978849967. Earlier customlayoutneveradvanced. Physical wheel over covers
  verified in Debug:horizontal0.249221183801;verticalgestureadvancesouterHome0.058957711879.
  Restored both shelves left andouterHome top afterward. No comic opened whiletesting.
- User was fullscreen before relaunch; attemptedCtrlCmdF didnotactivate. Used actual View menu
  Enter Full Screen at end to restore. Check resulting fullscreenheight923 ifneeded. MCPactive.
- Private backup Sources/BrowseKit.swift in .local-backups/home-horizontal-scroll/; final diff is
  standardhorizontalflowlayoutselection+markscrollneedsLayoutafterdatareload, notcustomframes.


## 2026-11-17 — Native scrolling throughout Settings
- User requested the proven Sources scrolling fix for every settings pane. Converted Reader,
  Appearance, Library, Backup, Downloads, Sharing and TorrentSettingsTab to NativeSettingsForm
  (appended in SettingsView.swift, no project changes). Sources stays on its existing native pane.
- Shared form uses native controls and an explicit viewport-width document; no SwiftUI hosted
  scroll document. Cache rows by ID/type, refresh bindings/actions, preserve editor and offset.
  SourcePluginSettingsView uses the same native form; existing Apply/Cancel/reset/validation kept.
- StorageView now uses native form + reusable NativeStorageOutline cells. Existing sort semantics,
  reveal action, scan and destructive confirmation preserved. Group expansion survives updates.
- Debug/Release builds pass. 21 distinct focused tests across logs comic-all-settings-tests{,2}.log:
  nativeform4 incl all9panes, sources2, Reader5, pluginstore5, readingbackup5. Native form tests
  in Tests/CatalogTests.swift. Snapshots opt-in when /tmp/comic-settings-snapshots directory exists.
- User was actively navigating app during live QA; captures switched screens between calls.
  Used isolated SettingsView test windows with .defaultAppStorage(suite) for all9-pane layout QA.
  Test-host snapshots default to light appearance (actual app supplies preferredColorScheme.dark).
  Do not treat those as production theme regressions. No new FPS/CPU comparison claimed.
- Storage initial scan can see0comics if launched straight into Browse before Library scans;
  later live state returned265 after navigation. Existing behavior, no library data removed.
- Final Release log /tmp/comic-all-settings-release.log; before-task backups in
  .local-backups/all-native-settings/. Extensive preexisting dirty worktree preserved.


## 2026-11-20 — Adjustment list (Notion choice pending)
- User listed Notion connection, improved must-read icon, metadata, hover animation, remove
  Recently Added counts, hide-empty-folder preference, and no links between standalone comics
  at the end. Implemented the six UI/library items. Notion integration is NOT implemented.
- Read-only Notion search/fetch found existing Comics Tracker database with Title, Writer,
  Artist, Series, Issues, Publisher(select), Status(Not started/In progress/Done), Date Finished,
  and reading-path relations. No records/schema changed. Asked async which tracking workflow
  and metadata experience user wants; no reply yet. Do not claim app has direct Notion auth.
- Library Details context menu now opens existing on-demand ComicDetailPopover in a dismissible
  sheet; manual ComicVine lookup is accessible. Creator metadata rows now distinguish pencils,
  inks/colors/letters/editor plus teams/language. API key remains existing Settings/Library field.
- Settings/Library hide-empty-folders defaults false. LibraryModel.entries filters count0 groups
  after cached/prepared listing; LibraryView grid revision includes preference; no filesystem writes.
- Must-read corner/detail now orange bookmark.fill (was yellow star). Download corner uses
  one bounce on hover entry, no idle looping and respects accessibilityReduceMotion.
- Recently Added removes visible smart-card count and folder count badge numbers; folder glyph
  and accessibility count retained. Grouping behavior unchanged.
- LibraryIssueNavigation.isSeriesFolder rejects configured library roots and folders named
  Comics (case-insensitive). ContentView uses it for Up Next, adjacent page-boundary transitions,
  and series timeline. Explicit reading-list navigation and number-based issue jumps remain.
- Private backups: .local-backups/adjustments-2026-11-20/. Debug build and focused regression
  tests pass: logs /tmp/comic-adjustments-tests{,2}.log and comic-adjustments-final-tests.log.
  Final optimized build: /tmp/comic-adjustments-final-release.log. Existing worktree preserved.
- User actively reading The Demon via MCP during work; keep that session running instead of
  relaunching during reading. New optimized executable is prepared for next launch.

## 2026-11-20 — Notion Comics Tracker integration
- User confirmed existing Comics Tracker for status/finish dates. Built desktop native Settings/
  Notion pane and Sources/NotionTracker.swift. Added only new file/test references to existing
  pbxproj; extensive earlier dirty changes preserved (backup .local-backups/notion-tracker/).
- Client actor uses version2025-09-03 API: GET databases discovers single datasource, GET schema
  validates title+Status(In progress/Done)+Date Finished(date). POST datasource/query exact title,
  POST page create with datasourceparent or PATCH existing onlyStatus/DateFinished. Done never
  downgraded; existing dates preserved. Ambiguous matches, moved/deleted pages, or another local
  comic already claiming samepage fail before update. No schema/credit/relation changes.
- Native secure field stores token in Keychain service org.example.comicviewer.notion account
  tracker; JSON/defaults contain NO secret. No actual secret has been supplied or stored yet.
  Existing chosen database URL prefilled via defaults notion.database; no private IDs hardcoded.
- ReaderStateStore stores its source key and calls capture ONLY on successful saves when this
  reading session qualifies (not merely legacyqualified=true). Capture emits max Inprogress/Done,
  skips acknowledged/pending same states before library lookups, keeps pendingDone over later
  backwards navigation. Numeric/reader navigation behavior otherwise unchanged.
- Queue+links/ack statuses durable in ApplicationSupport/ComicViewer/notion-tracker.json; scope
  by datasource, use filesystem identity for moved local files. HTTP paced0.36sec,429 bounded
  retry,errors retained for60sec retry. Network on actor. No earlier history bulk import.
- AppDelegate calls .start(), guarded in XCTest host; qualified ReaderStateStore callbacks also
  disabled under XCTest so existing tests cannot sync fixtures to a real configured account.
- Tests/NotionTrackerTests.swift13 tests with injected HTTP/vault; readerstore4 + nativeforms4
  incl10settingspanes =>21 pass in /tmp/comic-notion-verified-tests.log. No live Notion API write
  has been done; authenticated end-to-end verification requires user-entered secret in app.
- Final optimized build /tmp/comic-notion-release.log. README has setup/behavior. Current profile
  portal docs URL app.notion.com/developers/connections; older button URL profile/integrations
  still serves Notion SPA. Official auth docs /guides/connections-and-tokens/internal-connections.
- Final Release passed; launched PID82232 with --debug-bridge. Actual Settings/Notion screenshot
  /tmp/comic-notion-settings.png verified all10sidebarpanes fit, chosen database prefilled, secret
  blank, connect disabled until supplied, automatic/pending sync disabled before connection.
  Left this panel open. No live credentials or Notion records changed.

## 2026-11-21 — Notion activity feedback inside Settings
- User requested visible feedback/list for comics ready for Notion, so they needn't check Notion.
- NotionTracker now publishes activities (Ready to sync / Syncing / Synced / Needs retry) with
  title, reading status, result timestamp, per-comic error, and pageID. Sync receipts persist
  after queue removal. Current pending updates stay above synced results. NativeNotionActivityList
  is a reusable NSTableView (60pt rows, Comic/Notion sync columns, status symbols/colors).
- Settings/Notion puts connection status, auto toggle, queue count/Sync button/status, and comic
  list first. Connection configuration moved below. Native scrolling preserved. Developer portal
  button now points to app.notion.com/developers/connections, and helper text matches new UI.
- Disk.activity added with tolerant decodeIfPresent for all dictionary fields; preserves existing
  connection, queue, page links and acknowledgements. Interrupted Syncing entries become Ready
  on launch. Old linked comics seed Synced receipts using cached titles or filename; no invented
  timestamps. Receipts trimmed to500; all pending updates preserved. No new Notion writes for
  this UI/migration, and no changes to reading qualification/autosync semantics.
- Real saved connection is now CONNECTED and automatic enabled; TWO comics already synced by
  previous runtime (pending0, links2). User's prior retry succeeded. Don't claim still blocked.
  Credential remained in Keychain; do not retrieve or expose it. User pasted secret in chat
  earlier; never repeat it. Private pre-upgrade data copy in .local-backups/notion-feedback/.
- 25 tests pass /tmp/comic-notion-feedback-final-tests.log (Notion17, readerstore4, nativeforms4).
  Tests cover legacy connection/queue/history migration, restart normalization, failures/success,
  durable receipts, and1000-row native virtualization plus retained scroll offset. Final Release
  /tmp/comic-notion-feedback-release.log. New code added to existing files, no project changes.
- App MCP reported offline after tests/user quit, so launch final Release and open Notion pane
  for real-data visual QA. No synthetic comics added to the user's tracker during verification.
- Live Release QA showed two real synced rows (Animal Man by Grant Morrison Omnibus and
  03 - Action Comics Weekly0606), automatic on, connection retained. Screenshot initially
  /tmp/comic-notion-feedback.png. Short-list height now fits number of rows (cap280pt), and
  NativeSettingsForm updates its custom-row height constraint without replacing native list.
  Added resize/preservation test: total26 distinct relevant tests pass. Final size suite
  /tmp/comic-notion-feedback-size-tests.log; delivery build comic-notion-feedback-delivery-release.log.
- Delivery Release passed; final app PID87333 --debug-bridge, Settings/Notion left open.
  /tmp/comic-notion-feedback-final.png confirms compact two-row real-data list, connected/auto-on,
  both existing comics Synced/In progress, no empty placeholder rows. Relaunch initially raced
  the quitting process; verified none running then launched again successfully. No fake data.

## 2026-11-21 — Notion metadata enrichment
- User reported title/status only; requested source metadata for blank fields. Added metadata
  model/cache to existing NotionTracker.swift (tolerant missing metadata decode), rich-text field
  blank checks, Publisher select alias mapping to existing options, and blank-only updates.
  No new schema/options or Title/status/date/relation changes during metadata-only fills.
- New reads load embedded ComicInfo asynchronously before Notion creation/update. Settings/
  Notion has Fill missing metadata and native per-row Metadata… button (third table column).
  Native metadata sheet previews/edits Writer/Artist/Publisher/Series/Issues plus source.
- ComicVine.trackerInfo volume+exact issue lookup uses explicit issue numbers or a genuinely
  single-issue collected edition. It never guesses credits from first issue of a multi-issue
  volume. Native search/edition chooser + secure API-key input supports existing key setting.
  User currently has NO ComicVine API key. Existing general library fetch behavior unchanged.
- Found embedded full credits in Action Comics Weekly606 CBZ. AnimalManOmnibus folder has no
  ComicInfo. Verified DC publisher page /graphic-novels/animal-man-1988/animal-man-omnibus:
  GrantMorrison; art TomGrummett/ChasTruog/DougHazlewood/ParisCullins+various; collectsAnimalMan
  1–26 plusSecretOrigins39. Used named interior artists, not cover artist, in tracker.
- Live app fill was blocked in synchronous SecItemCopyMatching on MAIN thread. sample evidence
  /tmp/comic-notion-metadata-live-sample.txt. macOS authorization eventually returned-128
  (user canceled). Asked async user to approve/if no prompt; no textual reply yet. Never retrieve
  secret externally or change Keychain ACL. Added async vault protocol wrappers; production
  Keychain reads/saves/removes run Task.detached utility. Disconnect async as well. Fix compiled.
- To complete actual blanks independently, fetched both Notion records, confirmed5fields blank,
  then updated ONLY those fields through authorized Notion MCP tool (both successful, no warnings):
  AnimalMan page41e189d1-fe2e-8113-859b-f1e38c1a8f85 withDCpublisher credits/source above;
  Action page41e189d1-fe2e-8150-96ad-f22a70bed1e0 from its ownComicInfo. No status/date/title edits.
- Current app had user-opened AnimalMan metadata sheet, causing quit cancellation. Prefilled
  empty public metadata fields only; checked API-key field empty without exposing it. Preserved
  all7public draft values, canceled sheet, then clean quit succeeded. With app stopped, saved
  reviewed AnimalMan metadata/source URL keyed bypageID to app cache, and marked both histories
  "Metadata filled via Notion MCP". Connection/pending/reading links preserved. Reopened editor.
- Delivery runtime PID89714 Releasewith--debug-bridge, AnimalMan metadata sheet open with all
  preserved fields/sourceURL. /tmp/comic-notion-metadata-final.png capture shows populated fields;
  cache-display snapshot has white/blank-looking buttons (native/SwiftUI snapshot rendering can
  differ from onscreen rendering). No style changes attempted based solely on this capture.
- 38 distinct focused tests pass across /tmp/comic-notion-metadata-final-tests.log (38) and
  comic-notion-metadata-keychain-tests.log(36, sameexceptComicInfo2). Covers embedded reads,
  cache/restart, existing-field protection, done/date protection, publisher mapping, exact-issue
  ComicVine source parsing, main settings/reader regressions. Final Release build passed:
  /tmp/comic-notion-metadata-final-release.log. Backups .local-backups/notion-metadata/.
- Notion app connection remains saved, but NEW executable still needs macOS Keychain approval
  when it next uses the stored secret; that approval was canceled during first live fill. Future
  app-side metadata/status HTTP needs approval. MCP-updated current2records already complete.

## 2026-11-21 — Session restart handoff: browser connection
- User asked whether we can connect to their web browser; they can use Chrome or Safari.
  User is restarting this session and wants to retry browser access afterward.
- Read browser skill at
  /Users/esteban/.codex/plugins/cache/openai-bundled/browser/26.519.41501/skills/browser/SKILL.md.
  Attempted prescribed browser runtime setup through mcp__node_repl__js using the absolute
  scripts/browser-client.mjs path and intended iab browser. Tool failed before JS execution:
  `codex/sandbox-state-meta: missing field sandboxPolicy` (MCP -32602).
- No browser connection established; no tabs inspected or changed. This is a session/tool
  configuration failure, not evidence of an issue with either Chrome or Safari. After restart,
  rediscover tools/read applicable browser skill and retry supported setup. Do not claim existing
  Chrome/Safari tabs are accessible unless verified; iab is the prescribed browser surface.
- Explained the macOS Keychain popup requests the Mac login/keychain password, not the Notion
  password. User must enter it themselves in the OS prompt; do not ask them to share it.
- No app code, builds, library data, or Notion records changed during this browser discussion.
  Previous metadata work, verification, and app state are recorded immediately above.

## 2026-11-23 — Reader clock
- User requested reader-only time, positioned relative to reading rotation, with plain numbers
  and no blurred pill. Removed global RootView overlay; ContentView attaches InterfaceClock
  only when a page is present, using the existing rotatedToRead HUD helper (including swapped
  viewport dimensions at 90 degrees). Top-left/center/right preference follows reading orientation.
- Clock retains its optional setting and monospaced white text; removed material capsule and
  pill padding. Overlay does not intercept clicks or scrolls. Updated Appearance help and README.
- Release build succeeded: /tmp/comic-reader-clock-build.log. Cleanly quit PID89714 and launched
  build/Performance/Build/Products/Release/ComicViewer.app with --debug-bridge. No tests added
  for this small visual change; live rotated clock placement still needs user visual confirmation.

## 2026-11-23 — Alien reading list
- Created actual ordered reading list Alien, collection ID356E49A3-D1F5-488F-B243-7D1DC04F44CC,
  in Application Support/ComicViewer/collections, with four linked local CBZs in requested order:
  Aliens: Dead Orbit (111pages), Sacrifice (50), Labyrinth (104), Outbreak (150).
- Downloaded from GetComics: aliens-dead-orbit-tpb-2018; aliens-vol-1-4-tpb-2015 (Outbreak
  and Sacrifice individual links); aliens-labyrinth-1-4-1993-1994. Confirmed Sacrifice cover
  names Peter Milligan/Paul Johnson. RCO cached catalogue only had Dead Orbit; direct site403.
- Files saved under /Users/esteban/Downloads/Media/Comics/Alien within existing library root.
  Converted Dead Orbit RAR to stored ZIP without altering page images. Combined four Labyrinth
  issue CBZs into one with issue chapter bookmarks, retaining first issue description/credits.
  Added ComicInfo titles, source pages and edition dates to the four new archives. Archive CRC
  checks passed before atomic collection publication; no existing collections/files replaced.
- Native watcher loaded collection live, library310comics. Opened Collections/Alien and visually
  verified all4covers/titles/order/pagecounts; screenshot /tmp/comic-alien-reading-list/alien-list.png.
  Opened Dead Orbit through list: reader111pages, no errors; escaped back to list immediately.
  RuntimePID6175. Staging download/install scripts and source manifest in /tmp/comic-alien-reading-list.
  No app code/build changes for this task.

## 2026-11-24 — Choose collection/series cover
- Added Choose cover… to collection/reading-list card context menus and shelf menus, plus local
  folder/series card menus. Shared CoverPickerSheet in Collections.swift shows contained books;
  Chapters… lists manual and ComicInfo chapter covers for local comics. Reading lists start with
  each linked story/chapter. Online items support book covers (including protected cover requests
  and downloaded offline covers); online chapter enumeration isn't offered.
- Selection copies a max500px image into Application Support/ComicViewer/custom-covers/<UUID>.jpg.
  Collection.customCover stores filename; folder ComicState.customCover stores filename and follows
  existing relocation. ReaderStateStore preserves chosen artwork when saving/resetting reading
  state. Folder updates preserve existing state-file mtime/history; choosing never opens reader.
- Use automatic cover resets to the original behavior. Picker handles load/save errors; grids
  decode compact owned image and fall back if missing. Chapters inspect archive listing/ComicInfo
  only, extracting single requested thumbnail pages through existing serial cache; no full extraction.
- 20 focused tests passed in /tmp/comic-cover-picker-tests.log, plus archive nested-key/bookmark
  regression in /tmp/comic-cover-picker-archive-test.log (21 total). Includes restart/reset/order,
  rename/history preservation, manual+embedded chapters, and existing relocation/state tests.
- Release passed /tmp/comic-cover-picker-release.log; relaunched --debug-bridge, runtimePID19595.
  Live Alien context menu opened picker and showed all4Labyrinth chapter covers, screenshot
  /tmp/comic-cover-picker-chapters.png. Chosen cover saved as 325x500 JPEG (88540bytes); live Alien
  cover is Dead Orbit, matching the saved image. Collection contents/order/progress match backup
  .local-backups/cover-picker/alien-before.json. Some later AX menu attempts didn't open reliably;
  don't infer screenshot/activation artifacts are rendering bugs. Native sheet bitmap capture
  again renders buttons as blank white (known snapshot limitation); controls expose correct AX.
- README updated. No project file changes needed; shared types live in existing Collections.swift.

## 2026-11-24 — Online ComicInfo save failure
- User asked if MCP works and reported Couldn't save ComicInfo.xml (check write permissions).
  MCP state/errors worked; errors list empty because this SwiftUI metadata error isn't logged.
  AX confirmed nested Comic Details/Fetch metadata for The Demon (2026-) #2 08 Nov 2026. Source
  history confirms readcomicsonline.ru. MetadataFetchSheet passed an HTTPS comic URL to the local
  folder writer, causing file-write failure; the hard-coded error wrongly implied permissions.
- ComicInfo.load(forComic:) and new throwing save(forComic:) now store HTTP(S) metadata locally
  under remote-metadata/<sha256(full source URL)>.xml. Local folder/sidecar behavior preserved;
  boolean write wrapper remains for existing callers. MetadataFetchSheet saves off main thread
  and presents real localized errors. Remote details say No saved metadata when empty.
- Five ComicInfo tests passed /tmp/comic-remote-metadata-tests.log: online roundtrip/host isolation,
  propagated local failure, archive sidecar, existing folder/ComicVine XML tests. Release passed
  /tmp/comic-remote-metadata-release.log. Closed unsaved fetch/details sheets (only search query;
  query The Demon #2 08 Nov 2026), clean quit PID19595 and relaunched Release with --debug-bridge.
- No actual ComicVine match chosen or metadata written for user's Demon issue: user should retry
  Fetch metadata in Comic Details. Tests used temporary example URLs, no user metadata overwritten.

## 2026-11-24 — Bulk Comic Vine enrichment (BACKGROUND WORK STILL RUNNING)
- User authorized automatically fetching best-match metadata for ALL local comics and saved
  links. Scope inventory:310 app-supported local comics (299archives+11image folders),180distinct
  saved URLs from collection links and reading history,490records total. Five PDF files aren't
  supported by the app scanner and weren't included. No Notion records created/updated by task.
- Task artifacts live in .local-backups/metadata-enrichment/. inventory.json preserves original
  XML/fields/chapter metadata and destinations; results.json is the per-record checkpoint with
  status, scope, matched volume/issue IDs, fields added and reasons for unresolved matches.
  api-cache/ contains complete raw Comic Vine responses; originals/ and original-collections/
  contain pre-write snapshots where files existed. Existing nonempty fields and all Pages nodes
  retained; archive bytes and reading-state files aren't modified. Audit33original XMLdocuments
  found0unexpected field/bookmark changes. New local metadata is folder XML/archive sidecars;
  online metadata uses remote-metadata/<sha256(full URL)>.xml. Existing RemoteComic metadata
  gets blank-only additions without changing saved source actions, mirrors, IDs or reading order.
- Importer is enrich.py in that directory, with check_fixtures.py (passing). No credentials in
  scripts/logs/reports: API key is read privately from existing app defaults at process startup.
  It reuses API responses, enforces185calls/resource/rollinghour with reserve for normal app use,
  spaces requests1.2sec, checkpoints and waits/resumes automatically when allowances renew.
- IMPORTANT: detached background worker PID23139, recorded in worker.pid; stdout worker.log.
  Running independently of app/Codex shell (Python Popen start_new_session=True). DO NOT start
  another concurrently; check PID/status.json first. If genuinely stopped, resume with
  `python3 -u .local-backups/metadata-enrichment/enrich.py worker` (prefer detached Popen as
  earlier; nohup/& from exec was reaped). Ledger/cache/results preserve progress across resumes.
- At last audit:242updated,1already-populated,201pending API allowance,46needs-review. One BPRD
  book was rechecked for complete credits (hence earlier243updated); its source offered no new
  fields on recheck.247matched/pending records have XML present, including pre-existing metadata.
  Earliest API allowance2026-11-24 23:05:36 JST; individual resources renew separately.
  It will continue while Mac is awake. Whole batch is NOT complete; don't claim otherwise.
  progress.txt and review.txt refresh each pass; status.json gives precise state/next allowance.
- Matcher uses exact/close titles + years, publishers, original run dates, issue numbers and
  bundle range sizes. Never takes first-issue credits for a series/bundle. Reviewed source IDs in
  reviewed-matches.json rescue clear aliases/collected books. Work-level matches explicitly omit
  unverified printing dates/publishers/issue identity and edition-specific credits. Translated
  editions preserve titles/publishers/dates. Unclear matches remain unchanged for review, notably
  Cybersix translations/obscure titles. Numeric issue publication year is separate from run start.
- Native parser only recognizes ComicViewerVolumeID, whereas importer stores ComicVineVolumeID
  and ComicVineIssueID as extra XML tags. Thus batch identifiers are preserved for provenance but
  do not activate existing Refresh Known (which still uses first-issue metadata). Main bibliographic
  fields and Web parse normally. No changes to automatic app-wide metadata lookup for new books:
  this is the authorized one-time, resumable inventory batch, not a new always-on app feature.
- App support fixes: archive metadata cache now includes sidecar revision/inode, so external
  replacements are picked up on reopening details. Comic Details shows source link/Comic Vine
  credit where Web points there. Six ComicInfo tests passed /tmp/comic-enrichment-cache-tests.log;
  Release /tmp/comic-enrichment-release.log passed. Cleanly relaunched new app runtimePID23110
  --debug-bridge; MCP confirms310comics/Home/library route. Background worker remained alive.

## 2026-11-24 — Repeated Notion Keychain prompts fixed
- User reported two Notion Keychain dialogs every launch. Verified deployed binary was ad-hoc
  signed with a cdhash-only designated requirement: every code rebuild changed its identity.
  Installed valid Apple Development certificate exists. Public certificate OU (actual team) is
  D46WN8L976; CN's trailing FC886PCSD6 is the person identifier, NOT the team. No new certificate
  created and no Keychain ACL/partition changes, token exports, or password access by agent.
- Project/project.yml now default to Apple Development signing, Manual. Signing.xcconfig loads
  optional git-ignored LocalSigning.xcconfig containing local team setting; base config refs
  added manually to both project configurations (no regeneration). Generic shared project has
  no personal team hard-coded. README documents local setup and explicit ad-hoc test override.
  Signed build verified with codesign --verify --deep --strict; designated requirement uses
  identifier + Apple anchor + developer certificate CN, independent of executable hash.
- NotionKeychainVault adds noninteractive readWithoutPromptAsync (kSecUseAuthenticationUIFail).
  Background scheduled sync uses it; authorization failures/missing token set needsKeychainAccess
  and block automatic retries until explicit user action. Settings button becomes Unlock Notion
  and sync. Empty queue sync doesn't touch Keychain. Explicit actions may prompt; client is reused
  in memory. Typed AccessFailure retains OSStatus; no plaintext credential storage added.
- 27 existing Notion tests passed /tmp/comic-keychain-tests.log, plus3new focused cases passed
  /tmp/comic-keychain-access-tests.log: no reads for empty queue, no interactive read/retry on
  silent denial, explicit recovery preserves/syncs queue, and cancelled manual unlock stops
  background retry. Tests used ad-hoc CLI override only; delivered app uses real certificate.
- Release /tmp/comic-keychain-signed-release.log BUILD SUCCEEDED; certificate signed app launched
  PID25004 --debug-bridge. Cleanly left reader first to persist latest page, quit PID23110,
  relaunched and reopened Home's first Continue Reading card: The Demon#2 page9 restored.
  Settings/Notion confirmed silent credential retrieval succeeded (no password dialog): actual
  HTTP sync reached the existing linked-page safety check instead of Keychain failure.
- Separate observed issue NOT fixed: Notion status says linked tracker entry moved/deleted;
  11pending readings remain queued. Don't recreate/delete links or Notion rows without resolving
  intended record identity. Settings was closed afterward; reader remains on page9/fullscreen.
- Metadata worker PID23139 remains independent/alive; its pending batch is unchanged.

### Online series cover picker (2026-11-26 JST)
- User could not choose East of West artwork in Indie Comics: existing menu covered collection tiles/local folders only. Added Choose cover to online cards in Collections (shelf/grid) and Browse.
- RemoteCoverArtworkStore persists chosen owned JPEG filenames by source identity + series/issue page, shared by CollectionCover and PluginComicCover. No source links, metadata, progress, or collection order rewritten.
- CoverPickerSheet now accepts remote issues through the installed enabled readable plugin, follows continuation pages/deduplicates, resolves actual issue first-page covers through the existing authenticated runtime/cache, and offers Choose image from Mac. JPEG encoding stays off main thread; picker browsing does not open the reader.
- 12 LibraryOrganizationTests passed in /tmp/comic-online-cover-tests.log, including new persistence/reset and paginated/disabled-source issue-list coverage. Release build/live verification pending at time of this note.
- Signed Release succeeded in /tmp/comic-online-cover-release.log; codesign --verify --deep --strict passed. Relaunched --debug-bridge, PID34730, Collections/Indie Comics context restored. Native AX confirmed East of West issue chooser populated #1–#12 visible. While verifying, chooser closed and custom-remote-covers.json acquired East of West selection (user selected live); card displays East of West #1 artwork. Screenshot /tmp/comic-east-west-picker.png actually shows resulting collection card, not chooser. Did not choose or overwrite user artwork. Final app window is not fullscreen (AXFullScreen false); user activity may have changed it, do not force.

### Chapter thumbnails and immediate number shortcuts (2026-11-29 JST)
- User reported wide chapter images and numeric jumps linking standalone comics. Added CroppedCoverImage with exact GeometryReader tile bounds + centered aspect fill + clip, used by local CoverBox (chapter/library cards) and reader ChapterGridOverlay. Original page images unchanged.
- NumberedIssueNavigator now takes libraryRoots and rejects LibraryIssueNavigation non-series containers before filesystem inspection. Chapter jumps inside standalone comics still work.
- ReaderNumberInput delay is now a 2-second inter-digit window; ContentView jumps on every digit immediately, retains prefix and original issue context across its own openGeneration change, permits a following digit during its own issue opening, and cancels on unrelated navigation. Enter clears prefix; Backspace re-jumps edited number; Esc clears active prefix. Expired prefixes do not swallow Escape. Shortcut help + README updated.
- 11 number-buffer/navigator tests passed /tmp/comic-immediate-numbers-tests.log; standalone policy test passed /tmp/comic-immediate-numbers-ui-tests.log. Two actual keyboard UI tests passed with no skips in /tmp/comic-immediate-numbers-ui-final.log, proving chapter1->12 after1.1s, issue3->1->12 across opening, fresh keypad2 after2.1s, Q/W/O/P and Esc behavior. Earlier UI attempts skipped because AX frontmost targeted old running release instead of test app. Quit old release then focused test process; passed.
- Signed Release /tmp/comic-chapters-release.log succeeded, codesign deep/strict passed. Relaunched --debug-bridge PID66037; restored Local/Hard Boiled chapter view, search hard, fullscreen. Live thumbnail screenshot pending initial library scan; pre-fix /tmp/comic-chapter-before.png.
- Live scan completed with332comics; Hard Boiled chapter grid restored. /tmp/comic-chapter-after.png confirms all3chapter cards keep identical portrait bounds with centered crop and no stretching. No live chapter/reading progress edited; keyboard verification used isolated fixtures. Final14checks passed (11buffer/navigator +1standalone policy +2foreground keyboard UI).

### One-second number prefix with last-digit fallback (2026-11-29 JST)
- User shortened number-combination window from2s to1s and requested 1 then2 ->2 silently when12does not exist. ReaderNumberInput.resolve(maximum:) prefers validcombinednumber, otherwise replacesprefixwithvalidlastdigit whilepreservingdeadline. No inventedchapter0; unavailable numbers leave positionunchanged.
- ContentView uses resolver for chaptercount and retries numberedissue lookup on outsideRange using latestdigit. Removed invalid chapter/number toasts and speculative Checking issue toast. Actual source/filesystem errors still reported. Root/standalone checks preserved. Shortcuthelp/README updated.
-14tests passed with0skips /tmp/comic-number-fallback-tests.log:6navigator,6buffer/resolution,2actualkeyboardUI coveringvalid12,missing13->3 forchapters/issues,expiry,keypad,letterkeys.
- Before restart userwasreadingHardBoiled page36/121 (3chapters), PID66037. Gracefullyquitbeforekeyboardtests and focusedtestprocess viaAX (excludingoldPID). SignedReleasebuildpending /tmp/comic-number-fallback-release.log; reopenandrestoreuserreaderaftercomplete.
- SignedReleasebuildsucceeded /tmp/comic-number-fallback-release.log andcodesigndeep/strictverified. Relauncheddebugbridge PID66928;332comicsloaded. UserwasalreadybackinHardBoiledreaderpage4/121duringfinalverification (AXattempttoContinuefoundviewchanged; made no pagechanges). Didnotforcepreviouspage36orfullscreen.

### Hierarchical folder cover picker (2026-11-29 JST)
- User choosing Spawn parent artwork saw flattened Sam and Twitch issues mixed with Spawn, plus Chapters buttons on every item. Requested subfolders first and no chapter-cover selection for now.
- LibraryView passes original group.url to CoverPickerSheet.localFolder instead of flattening all descendants. Picker uses LibraryModel.entries via CoverPickerCandidate.folderContents: immediate subfolders plus direct books, with folder stack/Back and scroll reset per level. Folder tiles need no archive/thumbnail loading. Applying a cover always writes to original parent, even while browsing nested folders.
- Removed all Chapters buttons from cover picker. Online series retain Issues navigation. Reading-list candidates now deduplicate source books and ignore chapterKey/title so chapter entries are not offered as artwork. Static chapters utility remains unused by picker UI. README updated.
-14LibraryOrganizationTests passed /tmp/comic-folder-cover-tests.log, including new nestedseries isolation and readinglist book-only choices; existing persistence/reset, sourceissuecatalog, and relocation tests remain green. SignedRelease pending /tmp/comic-folder-cover-release.log; liveSpawnpickerverificationstillneeded. UserpreviousPID66928, routeLocal338comics; lastcomicSpawn053page15/24.
- SignedRelease succeeded /tmp/comic-folder-cover-release.log, codesign deep/strict verified. RelauncheddebugbridgePID70334,338comicsinitialscanloaded (339seen later as useractive). Livepicker /tmp/comic-spawn-folder-picker.png shows exactly2subfolders SamandTwitch1–26 andSpawn. /tmp/comic-spawn-issue-picker.png shows onlySpawnissues050+insideSpawnsubfolder, noChaptersbuttons. Useractiveinpickerthroughoutverification; noartworkselectedorresetbyagent. NativeAXmustscopePID70334: oldComicViewerprocessesmayremainwithnowindowsafterquit, so processnamealonefails.

### Hide redundant library folder wrappers (2026-12-02 JST)
- User identified /Users/esteban/Downloads/Media/Comics/Grimjack (Collection)/Grimjack (Capital - First) as needless extra browsing layer. MCP screenshot /tmp/comic-grimjack-before-small.png showed one Grimjack tile inside Grimjack. On disk outercontains onlyinnerplus.DS_Store;innercontains3directCBRs plusExtras,GrimjackCasefiles,v1[Complete].
- LibraryModel.entries now skips non-root directories with0directcomics+exactly1populatedchild, followingchainsuntilbooksorbranches. Usesunfilteredtopology,protectsconfiguredroots,emptyfolders,andwebseriesdescriptor groups. Private rawEntries retainscachedphysical listings/preparedindex; filtersapplyafterfindingeffectivecontentfolder. Physicalfiles/paths/metadata/progress unchanged. Coverpickerinherits samebrowsebehavior,Spawn siblingsstilldistinct.
-19tests passed /tmp/comic-wrapper-folders-tests.log (16LibraryOrganization+3PreparedDirectoryIndex). New tests covermultiwrapperchain,meaningfulbranches,directbooks,filterstability,rootpreservation,andnoURLchanges,bothbefore/afterindex. ExistingSpawnpicker tests remain green. Benchmark9600comics:1200indexedqueries8.44ms.
-Releasepending /tmp/comic-wrapper-folders-release.log; livePID70334 oldbuild untilrestart. UsermovedtoBrowsewhileworking; preservecontextaspossible.
-SignedReleasecompleted /tmp/comic-wrapper-folders-release.log; codesigndeep/strictverified. Relaunched --debug-bridgePID88305,469comicsloaded. UseractivelynavigatingCollections(New)/LocalduringQA; do notfight theirnavigation. CouldnotretainGrimjackliveviewforaftercapture; /tmp/comic-grimjack-check-small.png showsuserNewcollection. Noon-diskfoldersmovedorrewritten. NativeAXwindowqueriesoccasionallyreturnmissingwindowsduringfullscreen/usernavigation; keyboardCmdLworks.

### Special What's New collection (2026-12-02 JST)
- Userexplicitlyrequestedcurrent New collectionbe renamed What'sNew, madespecial,alwaysfirst,subtlecoverframeglow. CurrentconfirmedID6C776288-112B-42C1-AAB6-57A8AD9AD0E2,4items,filecollections/<ID>.json. Firstturninterruptedafterreadonlyinspection; resumedworkcompletedcode.
- Collection.specialRole:CollectionSpecialRole? (.whatsNew), backwardcompatibleoptional, isWhatsNewcomputed. CollectionSortSupport partitionsspecialfirstaftereveryregularsort; CollectionStore.reloadFromDiskalsopinsfirstforAddToCollectionmenus. makeWhatsNew(id) atomicallywritesrole+namewithoutchangingitems,readingorder,customcover,created,ID. Statussurvivesrenames.
- CollectionFolderCard overlays1.5ptwarmgoldstroke(opacity.6)andstatic6ptradiusglow(opacity.3),noanimationtimer. READMEupdated.
-18LibraryOrganizationTests passed /tmp/comic-whats-new-tests.log includingnewspecialpersist/allsixsorts/regularorderunchanged/renameandlegacycompatibility. Releasepending /tmp/comic-whats-new-release.log. REAL USER COLLECTION NOT YET MODIFIED: afterbuild,gracefullyquitoldPID88305,backupJSONin.local-backups/whats-new,latestreadandatomicallysetname="What's New",specialRole="whatsNew",preserveallotherfields,thenlaunchsignedapp --debug-bridgeandverifytitle+firstposition/glow.
-SignedReleasepassed /tmp/comic-whats-new-release.log;codesigndeepstrictverified. OldPID88305wasalreadygoneaftertests,noongoingappatmutation. Backeduprealcollectionto.local-backups/whats-new/<timestamp>-6C776288-112B-42C1-AAB6-57A8AD9AD0E2.json;atomicJSONsetname="What's New",specialRole="whatsNew";assertedallotherfieldsexactlypreserved(4items). RelauncheddebugbridgePID89629. MCP screenshot /tmp/comic-whats-new-first-small.png confirms firsttileWhat'sNewwithsubtlegoldframeahead ofAlien,Batman,etc;all4itemsretained. ScrolledcollectionlisttotopusingAXscrollbarvalue0;restoredfullscreen. Livevisualverified,noartworkreplacement.

### Neon backlight for What's New cover (2026-12-02 JST)
-Userrequestedneonglowcomingfrombehindthumbnailinsteadofthinwarmframe. CollectionFolderCardnowaddsbehindcoverroundedamberfill(.7)withtwooutwardshadowlayers(radius9/.85and20/.5),slightlyinset2pt,andthinwarmbright1ptedge. OnlyspecialWhat'sNewcard;staticeffect,noanimationtimer. Collectiondataunchanged. READMEupdated.
-Purevisualchange,noredundanttestsadded. SignedReleasebuilding /tmp/comic-neon-cover-release.log. MCPofflineattaskstart(apparentlyuserclosedapp);launchfinalsignedbuildandvisuallyverifyfirstcollectiontileafterbuild.
-SignedReleasepassed /tmp/comic-neon-cover-release.log,codesigndeepstrictverified. Launched --debug-bridgePID90209; MCP /tmp/comic-whats-new-neon-small.png confirmsvisibleamberlightspillingoutfrombehindfirstWhat'sNewcoverwithbrightedge,andnormalothercollectiontiles. Collectiondataunchanged.

### iPhone UI first pass (2026-12-05 JST, in progress)
-UserrequestedfocusonimprovingiPhoneUI. Readall8iOSfiles: existingappverybasicpairingForm,folderportraitgrid,andTabViewreader. NorepoAGENTSfound,noagentsused,noprojectregeneration.
-Reworkedexisting5iOSfilesonly: ComicViewerMobileApp definesMobileStyle(offblack/surface/coral)+mobilePanel;pairedrootTabViewLibrary/Collections. ConnectView noweditorialheading,nearbyMacselection,labeledaddress/code/portcard,Donekeyboardtoolbar,connectionsettingssheetwithconfirmdisconnect. LibraryBrowseView compactfoldercards,2:3boundscroppedcovers,localfoldersearch/sort,ContinueReadinghorizontalcards,readstatus/progress,pullrefresh,retry/emptystates;CollectionsusesexistingServerClient.collectionsAPI,onlylocalcomicIdentriesreadable,onlinesourcelinkslabeledavailableonMac. ReaderViewcustomhideablechrome,close,pagecount/percent,slider,previous/next;exclusiveone/doubletaptoavoidconflictwithzoom;errorretry;flushprogressondisappear/background. ServerConnectionisConnectingguardandobservedreadingProgresscacheupdateslibraryimmediatelyonreaderexit. NoMacsourcechanges.
-SimulatoriPhone17ProiOS26.5UUID0714B871-A47D-4D73-9ABC-6639ADEBBB6Bbootedviaxcrun/openSimulator. Mobilebuildderivedbuild/MobileUI,CODE_SIGNING_ALLOWED=NO. InitialprebuildfailedbecauseeditedappreferencednotyetwrittenCollectionsview;completedbuild /tmp/comic-mobile-ui-build.log PASSED. Latestprogresscachechangesrebuilding /tmp/comic-mobile-ui-final-build.log (session14189).
-VisualConnectverified /tmp/comic-mobile-ui-qa/connect-small.png:polishednative darkscreen;realMacBookAirBonjourdiscovered. RealMacdataNOTusedfornetworktests.
-IsolatedPythonHTTPfixture127.0.0.1:18765 runningexecsession81486 via/tmp/comic-mobile-ui-qa/server.py. Sixsmallcopiedcachedcovers,fictionallibrarygroupsFriday/Spawn and6books,2collections,pages/progressAPI;POSTsonlywritetmp/progress.json(norealprogress).Pairfake000000,tokenmobile-ui-fixture-token. RootiOSappbundleorg.example.comicviewer.ios.
-TemporaryindependentXcodeGenUIQAproject /tmp/comic-mobile-ui-qa/MobileUIQA.xcodeproj (DONOTregeneratemainproject),testfileMobileUIQATests.swift. UItestslaunchinstalledappbundleID;capturesnamedattachments. Firstrun /tmp/comic-mobile-phone-qa.log FAILEDharnesstypingaddress:secondcoordinateTaplandedonBonjourrowafterkeyboard/layoutshift,lostfocus,selectedrealMacname.DidnotconnectrealMac. ResultPhoneQA.xcresult,exportshotsfolder.
-NEXT:afterfinalmobilebuild,uninstall/reinstallONLYfreshSIMapp,seedappcontainerLibrary/Preferences/org.example.comicviewer.ios.plist withconn.host127.0.0.1,conn.port18765,conn.codeempty,conn.tokenempty. RevisedUITestexpectsprefilledaddress/portandtypesonly000000code,Done,Connect. RootautoConnectskipsbecausecodeempty. RerunQAnewresultbundle(e.g.PhoneQA2.xcresult). Testcoverspairing,LibraryContinue,Fridayreaderresume23->24,taphide/show,landscape,close/immediateprogressupdate,Collectionstabanddetail. Onsuccessverifyprogressfixtureindex23. ExportattachmentsxcresulttoolandscreenshotsforvisualQA;thenanyneededrefinements,DynamicType/smallphoneverification,READMEupdate. AtendclearfixturecredentialsandsafelystopQAserver,leavesimulatorpairingscreenordeliverreviewimagesinbuild/MobileUIReview. DONOTleavefakefixtureaspersistedrealuserconnection.
-CoremobileflowPASSED /tmp/comic-mobile-phone-qa3.log andQA4testPhonePairBrowseReadAndCollections:pairedfixture,library,Fridayresume23->24,immersivecontrols,portrait/landscape,closeupdatedContinueReading,Collections+detail. FixtureprogressPOSTverifiedindex23/count110.
-QA2caughtrealreaderpopwhenobservedprogresschangedparentLazyVGridNavigationLink. Fixedallmobilelinkswithvalue-basedMobileDestinationenum+root.navigationDestination,keepsdestinationstablewhenprogress/coversupdate. ReaderlastObservedIndexskipssavinginitialrestoredindex.
-QA4largertexttestpassedassertionsbutvisualrevealedcramped2colaccessibilityandnarrowResumeCard. Fixedallfolder/collectiongridsAXsinglecol(min300,max550);FolderTileAXunlimitedtitle;ResumeAXwidertext/unlimitedtitle;Sorticon-onlyAX;Connectcode/portAnyLayoutverticalAXandConnectiondetailScrollView. Build /tmp/comic-mobile-accessibility-final-build.log PASSED. Latestsource6files? ServerClientunchanged. acceptServerProgress clearslocaloverrideafterexplicitMacrefresh.
-QA4SearchtestfailedharnessCancelbuttonrenamedCloseiniOS26;fixedselectorfallbackandQA5SearchFolderConnectiontestPASSED. QA5offline-refreshtestfailedtofindTryAgainafterambiguousswipe;testnowdragsverticalheaderoutsidehorizontalshelf,fixtureallresponsesno-store,networktogglequeriesnewnonce.
-Currentfinalfull4testsuite /tmp/comic-mobile-phone-qa6.log, result/tmp/comic-mobile-ui-qa/PhoneQA6.xcresult,session52746. Coversfullflow,folder/search/connectiondetails,largestDynamicType,offline503+retry. Needinspectresultsandfinalscreenshots. FixturedaemonnewPIDlookuplsofport18765,execsession90490(newendpoint/qa/network?offline=1or0,logsrequests.jsonl);oldserver6061/7658terminatedsafely.
-SimulatorSourceappinstalledlatest,withfixturehost127.0.0.1port18765codeemptyinitialthenUItestpairs000000. MustclearfixturecredentialsafterQAandstoptestdaemon;leavesimConnectscreenreadyuserrealMac,notfakecredentials. Screenshotsbuild/MobileUIReview currentlyQA4(normalLibrary/Collectionslookgood,landscapeapp.screenshotBUGcropsportraitcanvas). ChangedlandscapecapturetoXCUIScreen.main.screenshotinQA6,waitapp.framewidth>height+1sec;needverifycorrectartifact. Rawphotoscanalsogetfromxcrunsimctlio.
-UnsignedrealdeviceReleasebuildinprogress /tmp/comic-mobile-device-build.log,session(outputlater). Mainprojectnotregeneratedorchanged. READMEnowdocumentsmobilefeaturesandSimulatorbuild.
-FINALmobileUIcomplete: /tmp/comic-mobile-phone-qa7.log ALL4UItestsPASSED0failures(85s),resultPhoneQA7.xcresult. Coversmanualcodepairingagainstlocalhostfixture,Library/Continue,Fridayresume23->24,Tapchrome,rotation,close+immediateprogress,Collectionstab/detail,foldernavigation,searchempty+nativeClosebutton,Macconnectionsheet,largestAXtext,andHTTP503pullrefreshretryretainingoldlibrary. PriorQA6fixtureofflineflagleakedfromabortedtest;fixedTEMPtestsetUpresetendpointfreshUUIDandno-storefixtureheaders;noappbug.
-ExactlatestSIMbuild /tmp/comic-mobile-accessibility-final-build.log PASSED;unsignedphysicaldeviceRelease /tmp/comic-mobile-device-build.log PASSED (sourceincludesAXrefinements). NoMacbuildorprojectregenerationneeded. AllchangesiOS5files+README+MEMORYonly(relativetopreexistinguncommittedwork).
-Final12screenshotsfull+1200pxpreviewsinbuild/MobileUIReview:01-connect,02-library,03-reader,04-reader-landscape,05-collections,06-collection-detail,07-folder,08-search-empty,09-connection,10-large-text-library,11-large-text-folders,12-library-offline. VisuallycheckednormalLibrary/Collections/Reader,actualproperlandscape(XCUIScreen.maincapturefix),singlecolumnAXfolders,offlinecard. Earlierlandscapeapp.screenshotcroppingwasXCTestcapturebug;screen-levelshotcorrect.
-Cleanedtestsimulator:terminated/uninstalledfixtureconfiguredapp,reinstalledLATESTbuild,uninstalledtemporaryUIQA Runner,launchedproductionappbundlePID9065atConnectscreen. Verifiedconn.host/code/tokenempty. Stoppedonlyisolatedfixturedaemonbyexactscriptpath;port18765nolongerlistening. RealMaclibrary/progress/collections/credentialsunchanged. SimulatoriPhone17ProleftopenreadyrealMacpairing;appnotinstalledonphysicalphone.

### iPhone online collection reading (2026-12-05 JST)
- User tapped The Demon in real What's New collection and nothing happened. Reproduced with native XCUITest before fix. Mobile collection UI only linked local comic IDs; no online server endpoints existed.
- Added @MainActor OnlineServerLibrary in existing ComicServerAPI.swift: opaque saved/issue IDs, installed enabled readable-source checks and saved-collection membership, series catalog/continuation -> issue/folder listing, coalesced/cached page resolution, protected source image streaming using Mac browser cookies, central progress preserving bookmarks/artwork and preview qualification. Existing authenticated API routes handle online IDs; URLs/cookies stay on Mac. No desktop reader changes from phone navigation. ComicServer starts initial library scan for phone even if desktop reader stays open; API scanning flag/mobile wait avoids false empty Library on startup.
- Mobile models/client support opensCatalog, detailed server errors, reading qualification metadata; collection/issue links route series to folder browser and issues to Reader. Reader counts only active loaded-page viewing time. Server errors distinguish 401/403 and instruct source-session recovery. README updated.
- Tests /tmp/comic-online-phone-tests.log: 21 passed (18LibraryOrganization+3OnlineServerLibrary), includes series/action IDs, page request coalescing, source/membership revocation, progress bookmark/customcover preservation/preview qualification. Signed Mac Release and simulator Debug built/installed. Current latest final builds /tmp/comic-online-phone-final-release.log (in progress), /tmp/comic-online-phone-final-ios.log PASSED.
- Live Mac source initially HTTP403 for Demon series. Opened genuine RCO source browser via Settings Sources; homepage loaded normally, no CAPTCHA interaction. Retrying real authenticated API succeeded: 3 issues, #1 has38pages, firstJPEG446417bytes at /tmp/comic-demon-live-page.jpg (visually verified). No URL changes/source bypass. AX button indices shifted; accidentally clicked RCO update before selecting browser by description; sameversion1.5.0 reinstalled. Avoid button indices! Select description 'Open browser session for ReadComicsOnline'.
- Native app AX often only shows current Space; use resolved process id from unixPID then frontmost true; menu app 'Comic Viewer' Settings…; perform dependent actions in same AppleScript. Source sheet capture via CLI after same script works. Mac original reader Friday Book02 progressed from42->53 during work; PRESERVE latest user position. Do not force42. Current MacPID23661 old-final build, two shared-model reader windows1470x923/900x450 and source settings sheet; graceful restart finalbuild needed, preserve currentFridayprogress. Source cookies in persistent WK data store.
- Real iPhone simulator UUID0714B871-A47D-4D73-9ABC-6639ADEBBB6B; bundleorg.example.comicviewer.ios remains paired to actual MacBook-Air.local8080. Never clear/uninstall/reset pairing or print code/token. Latest simulatorbuildinstalled. /tmp/comic-mobile-online-check.py privatelypairsusingexistingprefs; prints only issue/page/image results. It does NOTPOSTprogress.
- Live native UI QA now running /tmp/comic-demon-live-ui.log, /tmp/comic-mobile-ui-qa/DemonLive.xcresult session13101. Test navigated Collections->What'sNew->TheDemon->#1, found Nextpage and Page1of38. Still need final result/screenshot actual page and next/previous. Temp test no fixture reset. Test leavesphoneDemonreaderpage1. Keep production pairing. Remove only temporaryUIQA runner aftertesting ifdesired. Finalbuild Release session6065.
- Final Mac Release /tmp/comic-online-phone-final-release.log PASSED and codesign deepstrict/teamD46WN8L976 verified; finaliOSDebug /tmp/comic-online-phone-final-ios.log PASSED. Gracefully restarted Mac, single open-a-withfileevent restored Friday latestpage66 in one window; currentPID24716. Source session survivedrestart; realAPIpages1,34,35,36,37,38 all200 JPEG with1600px size. Phone loadedactualDemonpage38.
- LiveUIQA harness got stale installedunsignedRunner / overlapping xcodebuild cleanup processes, so failures untrustworthy: oldtestmethodexecutedafternewSwiftmethodcompiled; conflicting runs changedpage35 andhidcontrols. Stop exactoldxcodebuildPIDs24887/24943 then ONLY uninstall org.example.comicviewer.mobileuiqa.xctrunner (NEVERproductionapp). Current ONE fresh nativeNavtest /tmp/comic-demon-navigation-final3.log session15707, resultDemonNavigationFinal3.xcresult. SourcefilecurrenttestDemonLivePageNavigation usescurrentreader, showchrome/retrypageifneeded, waitactualimage, readcurrentpage, previous+nextandrestore. Needverify runtimeexecutescorrectmethod andfinalresult. Don't start new xcodebuild until previoussessionEXITED, notmerelytestfailed. Fullflowbefore tests didsuccessfullynavigateCollections->What'sNew->Demon->#1andread38count; imagefirstpage/liveHTTPverified. Need finalnativepage-turn result andartifact. Macreaderpage66preserve.
- FINAL successful native UI test /tmp/comic-demon-navigation-final3.log (DemonNavigationFinal3.xcresult): testDemonLivePageNavigation PASSED0failures9.16sec, actualloadedimage at currentpage9 -> Previous8loaded ->Next9loaded, restoredlatestpage9. User appearsactivelyusingphone whilewetest (pageschanged38->35->9); DONOTreset38orotherpositions. Final22checks total21unit+1nativeUIpass, signedMacandSimulatorbuildspassed. RealseriesAPI3issues/38pages andJPEGpages1+34..38 verified200. Screenshot exportedbuild/MobileUIReview/13-demon-online-reader.png. AppinstalledandrunningrealpairedMac+phone, nofakedata. Taskcomplete.

### Right-aligned thumbnail crops (2026-12-06 JST)
- User requested removing excess from LEFT of wide card artwork, keeping RIGHT edge instead of centered crop.
- Shared CroppedCoverImage now frames aspect-fill with .trailing alignment. CoverImage, legacy/custom/reading-list/cover-picker/Home covers and reader Up Next use this helper. ComicVine candidate thumbnails and mobile MobileCoverImage use equivalent trailing frames. No source/cache image changes or stretching.
- Rendered actual shared SwiftUI helper via /tmp/comic-right-crop-check.swift using red/green/blue landscape bands; output /tmp/comic-right-crop-preview.png is correctly solid BLUE (rightmost band) in200x300 portrait. iOS build /tmp/comic-right-crop-ios.log PASSED; signed Mac Release /tmp/comic-right-crop-mac.log pending session15212. No new unit tests for visual alignment. README updated. Simulator not booted, leave it shut down. CurrentMacPID24716 route local; restart signedupdatedMac afterbuild, retain persistednavigation.
- Signed MacRelease PASSED /tmp/comic-right-crop-mac.log, codesign deepstrict verified, diffcheckclean. Gracefullyquit oldPID24716 and relaunched updatedapp --debug-bridge with persistednavigation. iOS simulatorbuildpassed; simulatorremainedshutdown. Visualverificationactualsharedrendererconfirmsrightedgekept. Complete.

### Cover picker clicks after right crop (2026-12-06 JST)
- User reported unable to choose cover; MCP showed P folder Paperinik coverpicker. Reproduced actual mouseclick at screen480,372 (first visible Evronians tile) incorrectly selected Two fromrow2! Old AXboundsfirstbutton233,52,327x243; visibleactual399,250,162x243. Clipped oversizedimages leaked hitareas intoothercards.
- Fixed shared CoverTile with rounded contentShape atvisiblebounds and CroppedCoverImage with Rectangle contentShape onfixedframe beforeclip. Equivalent mobile/CVcover frames constrained. Keepsrightedgecrop.
- Bothbuilds PASSED /tmp/comic-cover-hit-area-mac.log and /tmp/comic-cover-hit-area-ios.log; signedMac verifieddeepstrict; diffcheckclean. RelaunchedsignedMacPID40924 --debug-bridge. NativeAX nowfirstbutton399,250,162x243,row2button399,545,162x243 (nonoverlapping). Exactsameactualmouseclick480,372 nowcorrectlyselectedEvronians anddismissedsheet; savedJPEG visuallyverified /tmp/comic-cover-hit-selected.jpg. Nounitneededforvisualhitshape; actualclick regression verified.
- Targetfolder /Users/esteban/Downloads/Media/Comics/-P. Originalcustomcoverreferencecapturedprivately /tmp/comic-cover-picker-original.json beforetesting; restoredONLYcustomCoverfield aftertests, preservingotherstateandmtime. Originalartfileexists,notdeleted. RootqueriedPaperinik tofindP, switchedHome->Library torecreatecoversafterrestore, reopenedPcoverpicker andleftopenreadyuserselection. LibraryqueryPaperiniknowpersisted; restlibrarydataunchanged. Sourceimagesunchanged,readingprogressuntouched. Test-createdextraartfilesharmlessnotreferenced.

### Skip one-comic folder navigation (2026-12-06 JST, in progress)
- User MCP screen: local Library > Mickey Mouse > The World to Come showing sole Mickey Mouse and the World to Come cbr (lastreaderpage5/130). Wantsredundantscreensskipped. Causeoldentriesruleonlyskippednonroot0books/1populatedchildfolderwrappers; AppRouter.openGroup alwaysappendedfolderpath even1book0folders.
- AddedLibraryModel.soleComic(in:) usingUNFILTERED entries/wrapperresolution, requires0groups+1comic. AppRouter injectednavigationLibrary optionalinitparameter forisolatedtests; openGroup nowopenIssue solebook withoriginalparentpath/origin unchanged. Chaptergridremainswhenbookhaschapters; nofakefolderinBackhistory. openRecentlyAddedgroupusesamerule. Listings/filesystem remainintact forcoverpicker/organization. READMEupdated.
- /tmp/comic-single-book-navigation-tests.log TESTSUCCEEDED: LibraryOrganizationTestsincl2newtests(single+wrapperbefore/afterindex,empty/multi/searchfilterdoNOTskip; routerchapterselectionparentpath/queryandBack) plusAppNavigationTestsandRecentlyAddedGroupingTests. SignedReleasebuilding /tmp/comic-single-book-navigation-release.log session92262. CurrentMacPID40924 sameoldbuild; usercurrentfolderpath /Users/esteban/Downloads/Media/Comics/Mickey Mouse/The World to Come; actualcomicpathvia rg files. Need gracefulbacktoMickeyparentbeforequit/newbuild, thenliveclickfoldercard shouldreaderopen5/130withoutonecardlisting, Escparent. Preserveuserprogress,donotdelete/movefiles. Simulatoroff,nophonechangesneeded.
- FINAL /tmp/comic-single-book-navigation-tests.log PASSED29checks(20LibraryOrganizationincl2new+5AppNavigation+4RecentlyAddedGrouping). SignedRelease /tmp/comic-single-book-navigation-release.log PASSED/codesigndeepstrictverified. UpdatedMacPID49449runningfullscreen.
- Relaunchstartupscanbrieflyblocked open() syscall inFileManager.readDirectory; sample/tmp/comic-single-folder-startup-sample.txt tracedmacOSDownloadspermissionprompt(UserNotificationCenter). AlsoSecurityAgentNotionlogin-keychainprompt. UserclearedbothbeforeourAllowclick(windowalreadygone); didNOTenter/seeuserpasswordorchangeKeychainpermissions. Libraryreturned573andscancomplete. Donotmistake0pendingpromptfornewnavigationbug.
- LiveactualMickeyMouseparentshows6series. AXnamedwindow'Comic Viewer'(window1canbeblankfullscreenhelper!), clicked5thcardTheWorldtoCome. MCPdirectroute.reader130pagesactualcoverimage /tmp/single-book-reader-small.png, NOintermediateone-cardlisting. EscverifiedreturnsMickeyMouse6series /tmp/single-book-back-small.png. Currentuserpositionbecamepage1beforeourtest(useractive),didnotresettoold5. Noon-diskfolders/filesmoved. Complete.

### Continuous vertical reading (2026-12-06 JST, in progress)
- User requested basic webtoon/continuous scrolling in BOTHMac+iOS, polishlater. Implementedsavedmode Pages/Continuousscroll. MacReaderSettings.ReadingLayout enum+persist reader.readingLayout; ReaderSettingspanechoice; top-rightReadermodeMenu. Pagedexistingunchanged. Continuousalwaysupright, disablesrotatedHUD+singlepagepan/interception+UpNextoverlay.
- ReaderSession.continuousPage(at:maxPixel:) asyncusesactiveReaderPageSource/cache(archive/offline/protectedremote)withgeneration/cancelguardwithoutadvancingindex;AppModelfacade. MacvirtualLazyVStackmaxwidth1000,aspectcorrectpageheights,asyncneighborloads/releasesbitmapswhenoffscreen,retry,existingkeyboard/chapter/indexandprogressbindings.
- iOSReaderView @AppStorage reader.continuousScrolling bool, topmodePickerMenu, MobileContinuousReader/LazyVStack, MobileScrollingPage loadedUIImage/aspectheight/retry/releasesoffscreen. Separate scrollingImages trackingforqualification. AddedServerConnection.scrollingPageData typedmethod401->pair->persistnewtoken->retryonceWITHOUTdismissingreader, soMacrestartdoesn'tbreaklongscrollsessions. NoURL/authsecretsexposed. Latestmobilebuild /tmp/comic-continuous-ios-tracking-build.log PASSEDincludesautorepair+newtracking.
- Initial .scrollPosition nativebinding feedback FAILEDQA: Macblankatpage3; iOSswitchedpage1->2automatically. ReplacedBOTHwithScrollViewReader + per-visiblepageGeometryPreferenceKey; tracknear-topline, separatevisiblePage marker toavoidfeedbackandguardinitialTargetresume. Macnewfixsignedbuilding /tmp/comic-continuous-mac-scroll-fix.log session96243; oldsignedMacPID51764currentlyblankcontinuousWizardsNewWorld#1page3,awaitrestartfixedbuild. DON'TclaimMacverifiedyet.
- /tmp/comic-continuous-mac-tests.log PASSED10tests(5ReaderSessioninclnewneighborloadkeepsindex/invalidindex+5AppNavigation). FirstsignedRelease /tmp/comic-continuous-mac-release.log PASSED/codesignverifiedbutfailedlivetracking,notfinal. EarlieriOSbuildscompileallpassed. READMEupdatedmodeinstructions.
- UseractivelyusingMAINphoneSimulator0714B871-A47D-4D73-9ABC-6639ADEBBB6B! AlreadytryingcontinuousAntonBlake48pages,waspage4thenmaymove. DO NOToperateuserphoneforQAorresetprogress. FirstUITestonmainfailedbecauseexpectedLibrarybutuseralreadyinreader. Originalphonehasoldercontinuousbuildrunning/installedbefore401fix; caninstallnewbuildoverexistingwithoutterminate toleavereadinguninterrupted, nextlaunchgetsfix. Needfinaldeliveryclarity.
- CreatedseparateTEMPQAphone `ComicViewer Continuous QA` UUID6D8C614C-7663-48C0-8111-48D0AED4DFE2 saved/tmp/comic-continuous-qa-device. Onlyconn.*privateprefscopiedfrommainphone, host127.0.0.1 torealMac8080; secretsneverprinted. Freshappinstall, nofakedata. QAbookMickeyMouse/WorldToCome130pages; independentfromuserAnton. EarlierisolatedUITest /tmp/comic-continuous-phone-isolated-ui.log failed page1missingbecausefeedbackjump. NootherxcodebuildUIQArunningwhenstartingnew.
- CURRENTnewisolatedrun /tmp/comic-continuous-phone-tracked-ui.log, resultContinuousScrollTracked.xcresult execsession(seetoolsnext). TempUItestapp.launchroot->LibrarysearchMickey->MickeyMousefolder->WorldToComefolder->comic->forcePages->captureoriginalcounter->Continuous->waitloadedoriginalimageandcounterunchanged->2swipesverifycounterchanges->Pagescounterpreserved->restoreoriginalcounterviaNext/Previous->Continuousoriginalsame. Testrestoresbookstartpositiontooriginalatbeginoftest,notfixed1. LatestQAappinstalledfixedtracking+401renewal. Finishresultandvisuallyinspect.
- MaccurrentWizardsfolderopenedfirstissueforQA,originalwaspage1/41;usedCmdRightx2topage3testswitch. Restoreoriginalpage1afterMacQA; preserveuserfolderWizardsOfMickeynavigation. NeednativeMacnewbuildrestart+openissuefromsamefolder,modepersistcontinuous,testimagesvisibleandscrollprogress+keyboardjump+switchPages. FrameGeometrynewcodelikelyfix,ifnotdebug. Keychain/DownloadspromptsafteradhocDebugunittests userusuallyclears; don'tenterpassword. FuturetestsuseexistingcertsignatureinsteadadhocifpossibletoavoidTCC/Keychainidentityflip.
- iPhone FINAL isolated test /tmp/comic-continuous-phone-tracked-ui.log TESTSUCCEEDED (ContinuousScrollTracked.xcresult): realMickey130pages, layoutPages->Continuouspreservesoriginalpage2,2verticalswipesupdateprogress,Pagespreservesnewindex,restoreoriginalandContinuouspreservesagain. Actualscreenshotsbuild/MobileUIReview/Continuous-scroll-start.png and -moved.png visuallyverified upright,stackededges,noaspectdistortion.10unit+1UIpassed. RemovedONLYcreatedQAdevice6D8C614C... afterexports. RestoredQAcomicMickeyoriginalpage1viaauthenticatedlocalprogressPOST0/130 (firstfailedtesthadsaved2); mainuserAnton48page9untouched.
- Originalphone0714... userreturnedLibrary; installedLATESTtracking+401autorepairbuild /tmp/comic-continuous-ios-tracking-build.log and relaunched, realpairing/Antonpage9preserved. LastMacrestartrequiresphonefreshlaunch; didrestartLibraryphoneagainafterMacPID53731 soauthfresh. MainSimulatorremainsbooted,usernotinreaderlastcapture.
- MacgeometrySwiftUIstripstillBLACKMCPcapturethoughimagecacheloadsandAXscrollindexupdatescorrectly(page3->scroll5->CmdRight6). Askeduserasyncwhetheractualpagesvisible; noanswer yet. CouldbeNSView.cacheDisplay GPUcaptureartifact. Addedopt-in compositorcapturetoAppDebugBridge usingScreenCaptureKitONLYwhenCGPreflightScreenCaptureAccessalreadytrue(noOSprompt); asyncsnapshotfallbackexisting. Build /tmp/comic-continuous-mac-capture.log PASSEDsigned/relaunchedPID53731butcapturestillblack(preflightlikelyfalse). ExtraMCPchangeonlydebug/performancebridge; normalcapturefallbackworks. DoNOTclaimMacvisualverifiedyet.
- NOWreplacedMacSwiftUIstripentirelywithNATIVErecyclingNSScrollView+NSImageViewdocument inexistingContentView.swift. NativeContinuousComicReader.NSViewRepresentable, visiblepagehosts±1only,CGimageasyncsourcecache,cancels/releasesoffscreen,aspectcorrectheightsandanchor-fractionpreservationonresize/load,indexsyncwithoutfeedback,initial/programmaticpendingJump,binary-searchpageatline100,retrybutton,AXpagelabels. AvoidsSwiftUIrenderingproblem; nopostionprefsonMacnow. Mobilegeometrytrackingunchanged/passed.
- CURRENTsignedMacnativebuild /tmp/comic-continuous-mac-native.log execsession69104. Needawaitcompile,verifycodesign,relauncholdPID53731gracefully (currentlycontinuousWizardsNewWorld#1page1/41, originalprogress1; preserve/restore1afterQA). CurrentfolderWizardsOfMickeypathmayfromusernav,preservedinrouter. Openfirstissueafterrestart,verifyactualMCPcapturesnativeimage(notblack),testscrollchangesindex+CmdRightjump+Pages/Continuousswitchposition,restorepage1andparentfolder. Ifnativeworksalltaskcomplete. UItestsnotrerunneededifonlyMacnativeview; unit10alreadyvalidatepageloadprogressseparation.
- COMPLETE: NativeMacstrip FIXEDblackrendering andMCPnowcapturesactualuprightpages. Finalsigned /tmp/comic-continuous-mac-native.log BUILD SUCCEEDED/codesignverified; MacPID54102. Liveinitialpage1actualcover /tmp/continuous-mac-native-page-small.png, CmdRightadvancedpage2ANDnativebar0->.02209, actualscrollbar.045advancedpage3andrenderedrealcomicpanels /tmp/continuous-mac-native-scrolled-small.png. Pages/Continuousswitchbothpreservedpage3/41(nonloading). RestoredtestWizardsoriginalpage1withOandEscparentWizardsfolder,restoredfullscreen. ReadingmodeCONTINUOUSpersistsonMacandphone. NoMacvisualverificationpendinganymore; asyncoldquestionaboutblackisobsolete.
- Latestmobiletracking+401buildinstalledonoriginalphone0714... andLibraryrelaunchedagainAFTERfinalMacrestarttoensurefreshcredentials; AntonBlakerealuserpage9/48preserved. TemporaryQAdeviceDELETEDonlycreatedID6D8C614C...,exportsretained. QAcomicMickeyrestoredoriginalpage1/130viaAPI; nofilesmoved/deleted. Macnativeimageviewsretainonlyviewport±1anduseReaderPageSourceactivecache,phoneLazyVStackreleasesoffscreenUIImages.
- Finalvalidation10unitchecks+1isolatedendtoendiPhoneUIpassedplusMaclivephysicalnativeUI/imagecapture/progress/pagejumps/modeswitch. Artifactsbuild/MobileUIReview/Continuous-scroll-start.png,-moved.png,-mac.png. Mainappfullyupdatedandrunning. NativeupdateNSView DOESobserveAppModelindexcorrectly; verifiedbarpositionchangedwithCmdRight, noextraexplicitrevisionneeded. ModernMCPScreenCaptureKitcaptureprefersowncompositedwindowonlyifalreadyScreenCaptureauthorized,fallbackunchanged(noapprovalprompt),includedfinalMacbuild. READMEupdatedinstructions.

### Reader right-click mode menu and clean overlay (2026-12-06 JST, in progress)
- User wantsremoveBack/ReloadoverlaytopleftandmoveReadingmodefromfloatingtoprightbuttonintoright-clickmenuoncomicimage. Maconly(rightclick); iPhonecontrolsunchanged.
- ContentViewremovedreaderNavigationVisibleandtopLeadingnavigationoverlay+topTrailingmodeMenu. ReaderSurface.contentShapeRectangle.contextMenu containsPickerReadingmode(Pages/Continuousscroll). NativecontinuousNSImageViewnowContinuousReaderImageViewoverridemenu(for:)returnReaderModeContextMenu nativeNSMenuwithReadingmodesubmenuandcheckedchoices/actionwritingReaderSettings.shared. Esc/CmdRexistingcommandsunchanged. READMEupdatedMacrightclick/iPhonebuttoninstructions.
- First /tmp/comic-reader-context-menu.log FAILEDnativeNSMenuactorisolation; fixedclass @MainActor. CorrectedsignedRelease /tmp/comic-reader-context-menu-fixed.log CURRENT exec92823,~1mincompile,errorsnotseen. DON'Tquit/relaunchuntilexplicitBUILD_SUCCEEDEDandcodesignverify. AccidentallyquitoldPID54102afterinitialfailedbuild (rgerrorret0); warmrestoreattemptduringbuilddidnotlaunch, CURRENTAPPoffline. NeedrestorebookafterfinalbuildusingONEopen -a app <file> --args --debug-bridge. Actualbook /Users/esteban/Downloads/Media/Comics/Mickey Mouse/The World to Come/Mickey Mouse and the World to Come (2010) (GreenGiant-DCP).cbr. Userwasreadingpage42/130(lastMCP),mayhaveadvancedbeforequit; usepersistedresume,neverhardreset42. Lastoldmodelikelycontinuousglobaltrue;preserveoriginalmodeaftertestboth. Originalfullscreen1470x923;restorefullscreenifneeded.
- NeedliveverifybothnativeandSwiftUIrightclickmenusrightclick/Controlclickinsideimage,selectPagesthenContinuouscheckindexunchangedandnofloatingtopleftBack/Reload/toprightMode. UseSystemEventsresolvedPIDid,namedreaderwindowavoidblankfullscreenhelperwindow1. Control-clickpossiblevia keydowncontrol/clickatcenter/keyupcontrol. NativeAXimagePageN.menuAXShowMenualsoavailablemaybe. Queryentirecontentsafterpopupthenchooseinneritems. NounittestsneededreversibleUIaffordance;actualUIverify+signedbuild. Allpre-existinguncommittedchangespreserve,noprojectregen/agents.
- COMPLETEimplementation: corrected @MainActor nativeNSMenuclass, /tmp/comic-reader-context-menu-fixed.log BUILD SUCCEEDED, codesign deepstrictverified. Relaunchedsignedapponeopenfileevent --debug-bridgePID65887, userMickeyWorldToComepage42/130restored,fullscreen1470x923restoredautomatic. ActualMCPscreenshot /tmp/reader-context-menu-small.png confirmsNOtopleftBack/ReloadandNOtoprightfloatingmode(buttonclockremainsasrequested).
- NativeautomationControlclickonpagedimage successfullyopenedcontextmenu; AXnamedwindowentirecontentsshowedReadingmode>Pages/Continuousscroll. ModewasPagesbefore/after,42unchanged. Finalautomatedmenu-selectiontestDIDNOTcomplete: macOSSystemEvents/osascripterror 'osascript is not allowed assistive access. (-25211)' afterfocusing/delay. STOPPEDinputautomation,noCGEvent/alternatewaybypass. Tolduserfinalclickunverified. MenucodeplainPickerbindingforpagedandNativeReaderModeContextMenuactionforNSImageViewcontinuous; compiledcorrectly. KeepEsc/CmdRshortcuts; iPhoneUIunchanged. NoextratestsforreversibleUIchange. Usercurrentreader42preserved,appupdated/running. Noagents,commits,projectregen. Futuredon'tquitappunlessBUILD_SUCCEEDEDexplicit.


## 2026-12-09 — Rotation shortcut, search cursor, shelf scrollbars, stable app signing
- Shift+R now calls ReaderSession.toggleDefaultReadingRotation: toggles/persists ReaderSettings.defaultView, clears the current manual override and cancels orientation probing. R remains per-comic. Shared reader context menu and shortcut help include Shift+R. Search TextField continuous hover asserts NSCursor.iBeam; Home RecyclingCoverGrid hides its horizontal scroller while retaining horizontal content/scroll handling and the vertical list scroller.
- CRITICAL deployment: earlier work in this thread mistakenly launched build/plugin-tests products built with CODE_SIGNING_ALLOWED=NO. Their linker/ad-hoc signature loses stable Keychain identity. NEVER use unsigned test products as the everyday app. Existing valid Apple Development identity and LocalSigning.xcconfig are configured. Build deployed apps with default signing in build/desktop-signed (no unsigned override); codesign --verify --deep --strict must run with normal Keychain access (sandbox-only verification spuriously reports CSSMERR_TP_NOT_TRUSTED).
- Built default-signed Debug app successfully, verified Apple-anchor + bundle identifier + existing developer certificate designated requirement. Installed it at /Users/esteban/Applications/ComicViewer.app and launched with --debug-bridge, PID38617. Previous installed app backed up in .local-backups/signed-ui-update-20261209-153927/ComicViewer.app. Use this installed signed app for future GUI/MCP work. No Keychain secrets read/exported or ACLs changed. Existing Notion silent background authorization policy retained. After startup delay, no SecurityAgent/authorizationhost process and zero UserNotificationCenter windows observed; MCP error feed empty. Notion configured with109 pending readings; did not manually sync/change external records.
- 39 focused tests passed: ReaderSessionTests (including default persistence/manual override), NotionTrackerTests (silent denial/no automatic interactive retries), NavigationLayoutTests. Logs /tmp/comic-ui-shortcuts-tests.log and /tmp/comic-ui-signed-build.log. README warns against deploying unsigned test products. Startup returned to Online/GetComics random shelf; last reader position remains persisted rather than being forced open.


## 2026-12-09 — Actual legacy Keychain no-prompt guard (supersedes signing-only claim)
- User still received a launch password dialog after developer signing was restored. Signing alone did NOT solve access to the existing legacy login-Keychain item. Do not claim that restored signing grants credential access.
- NotionKeychainVault now serializes its operations with NSLock and wraps silent SecItemCopyMatching in SecKeychainGetUserInteractionAllowed/SetUserInteractionAllowed(false), restoring the prior setting in defer. The existing kSecUseAuthenticationUIFail query remains for the other Keychain backend. Legacy functions are deprecated but needed for the current file-backed credential; no Keychain ACL or secret storage changes were made. save/remove take the same lock to avoid overlapping policy changes. Protocol silent-read fallback now fails closed instead of invoking interactive readAsync.
- safeMessage now exposes the controlled AccessFailure Settings/Unlock help rather than a generic persistence error. MCP get_state adds notionNeedsKeychainAccess, notionSyncBusy and redacted notionStatus for diagnosis.
- 32 NotionTrackerTests passed, including actual platform interaction-flag suppression/restoration and no interactive fallback; /tmp/comic-keychain-silent-legacy-tests.log. Signed normal build passed /tmp/comic-keychain-silent-legacy-build.log; installed /Users/esteban/Applications/ComicViewer.app. Final previous-app backup .local-backups/signed-ui-update-20261209-160314/ComicViewer.app.
- Live first updated launch PID39762 performed the delayed startup read and reported notionNeedsKeychainAccess=true, notionSyncBusy=false. No password windows observed by /tmp/comic-keychain-startup-watch.applescript monitor (actual script name watch-comic-keychain-prompts.applescript), log /tmp/comic-keychain-startup-watch.log. The monitor finished normally after slow System Events queries; attempted stop found it already gone and sent no signal.
- IMPORTANT functional limit: Notion sync is paused until the user explicitly authorizes via Settings → Notion → Unlock Notion and sync. Queue remains intact. This fixes startup dialogs by failing closed, not by bypassing macOS authorization. User may need one-time Always Allow for this stable signed app for silent sync across launches. Never type/read the Mac password or export the Notion secret. Pending async question asked exact dialog wording; no reply received during implementation.


## 2026-12-11 - ReadComicsOnline curated must-read list
- GetComics has 1,941 marked posts for 256 mustReadTitle works. Added explicit RCO edition IDs: 54 catalog entries representing 52 works. Issues inherit the parent's marker. Ambiguous reboots/runs are excluded; 204 source works are unmatched or need review, not declared unavailable.
- plugins/readcomicsonline/curation.json is the reviewed mapping; sync-curation.cjs embeds it in standalone plugin.js version 1.6.1. apply-curation.cjs retags native snapshots, asserting non-curation comic fields remain unchanged. Cached roots, cold batches, incremental refresh and issue parsing apply markers using exact same-origin comic slugs. No core/UI changes.
- 20 Node tests passed /tmp/rco-curation-tests.log; 7 WebKit cases passed /tmp/rco-curation-webkit.log using signed app CLI. Existing 9,690-entry cache retained; full snapshot comparison confirmed only mustRead/mustReadTitle changed, including preserved saved/lastSynced dates. No website crawl.
- Installed with /tmp/comic-install-rco-curation.py --apply. Backup .local-backups/rco-curation-20261211-042254. Installed script matches repo bytes. Relaunched signed ~/Applications/ComicViewer.app with MCP, PID49478; 669 library comics, empty error feed. Opened Online via File menu. Fullscreen AX named-window selector was unavailable; MCP image quota exhausted, so no visual filter verification claimed. User access: Online > ReadComicsOnline > filter menu > Must-read only.

## 2026-12-11 — Independent RCO reading audit (read-only)
- User requested auditing all RCO catalogue entries against independent online recommendations, beyond the GetComics matching. Completed systematic comparison of all 9,690 entries from the Dec 8 cached snapshot; did not recrawl catalogue or change installed curation/app data.
- Artifacts: audits/readcomicsonline/2026-12-11/index.html (portable searchable report), catalog-audit.csv (all 9,690 rows), audit-results.json (annotated evidence), shortlist.json, sources.json, summary.json, and unmatched-source-evidence.csv/json (unmatched recommendations are leads, not confirmed absences).
- 17 public source pages: official Eisner book/series/collection/issue winners from 1980s–2026, ALA adult lists 2021–2024, selected Harvey categories, Jamie Coville combined critics lists 2021–2025. Extracted 1,691 recognition records. Public HTML cached privately under .local-backups/rco-audit-sources-20261211; 2023 Coville page required ?amp=1 (recorded in source provenance).
- 45 title/year/source-creator checked editorial shortlist additions, 218 other possible additions, 137 run/edition/issue review entries; 54 existing curated entries retained; 9,236 no-source matches are NOT quality exclusions. Source families overlap; critic-list appearances are not independent votes or reader ratings.
- Strong gaps include The Good Asian, Beneath the Trees Where Nobody Sees, Laila Starr, Do a Powerbomb, Human Target, Mister Miracle 2017, Giant Days, Monstress, Pulp, Monsters, and newer Absolute titles. Ultimate Spider-Man 2024 and Ultimates 2024 now have independent recommendation evidence for their own creators, rather than borrowing recognition from older namesakes.
- Reproduce parsing with tools/audit_rco_catalog.py --offline (requires cached source HTML and /tmp/rco-audit-current.json input), then tools/render_rco_audit.py. Validation checked 9,690 unique IDs/CSV rows, preserved current flags, 45 sourced shortlist rows, Harvey title parsing including Raised by Ghosts; HTML JavaScript syntax and DOM execution of search/filter/pagination passed. No visual browser rendering verification claimed.

### Audit shortlist applied to the app (2026-12-11)
- User explicitly requested applying the new selection and launching the app. Installed RCO plugin 1.6.2: 99 exact series IDs = original 54 plus all 45 audit-shortlist IDs. Existing labels unchanged; no ambiguous leads added. independentAudit provenance in curation.json links the report/evidence/shortlist. The audit report retains its original 54-entry comparison baseline and now explains subsequent installation separately.
- 21 plugin regressions passed, including independent new runs, issue inheritance and excluded alternate editions. Full 9,690-record snapshot comparison verified ONLY mustRead/mustReadTitle changed; IDs, links, resources, sync checkpoint and other snapshot data retained. No catalogue recrawl or app rebuild.
- Installed via updated /tmp/comic-install-rco-curation.py --apply; backup .local-backups/rco-curation-20261211-045337. Verified installed version/script SHA match repository and active native snapshot has 9,690 entries / 99 curated.
- Launched existing signed ~/Applications/ComicViewer.app --args --debug-bridge. MCP online PID50405, route browse, 669 library comics, no error events. Native browse currently restored prior archiveorg.heavymetal1977.stream catalog; RCO filter accessible via Online > ReadComicsOnline > Must-read only. No visual filter check claimed.

### Additional strong run matches applied (2026-12-11)
- User requested adding the titles previously in doubt. Explained original named strong omissions were already included, then resolved and installed 14 further exact run/year matches: Transformers 2023, Birds of Prey 2023, Wonder Woman 2023, Fantastic Four 2022, Daredevil 2019 and 2022, Black Widow 2020, X-Men Red 2022, Captain America 2025, Ultimate X-Men 2024, Uncanny X-Men 2024, She-Hulk 2022, TMNT 2024, G.I. Joe 2024. Evidence filtered to matching creators and recognition years; verification URLs and evidence recorded in audits/readcomicsonline/2026-12-11/reviewed-additions.json, linked from curation.json.
- Plugin 1.6.3 now contains 113 curated entries; 22 Node regressions passed, including exact included/excluded same-name run pairs and issue inheritance. Installation backup .local-backups/rco-curation-20261211-045920. Full snapshot comparison verified exactly 14 added IDs, all previous 99 labels retained, every non-curation field and 9,690-entry catalogue preserved. No full crawl.
- Quit and relaunched signed installed app with MCP; PID50646, 669 local comics, browse route, no error events. Active native snapshot and installed script/version/hash verified. Original audit report remains a comparison against the original 54-entry baseline; subsequent additions recorded separately.

### RCO cover diagnosis and public-cover repair (2026-12-11)
- User reported blank thumbnail cards. MCP capture confirmed Dark Knight III spinner. Main-host legacy artwork URLs returned Cloudflare HTTP403 while the identical CDN paths decoded successfully for All-Star Superman 2024, Dark Knight III 2016 and East of West 2013.
- A bounded cover probe (/tmp/rco-cover-audit.py, results /tmp/rco-cover-audit/results.json) checked 113 curated cards plus 40 other legacy entries: 53 image decodes, 3 original-host403s, 100 subsequent429 responses. The broad probe itself hit the CDN rate limit; do NOT describe the 100 rate-limited requests as missing images or claim all covers were independently verified. No full catalogue crawl.
- Installed plugin 1.6.4 normalizes only known RCO /uploads/manga/<slug>/cover/ paths to HTTPS CDN and sets public cover useBrowserCookies=false, enabling the existing generic RemoteImageCache disk cache. Reader/issue-page images and foreign hosts retain cookie policy. All returned cached/native/cold/incremental cards pass normalization. Native snapshot migrated 43 legacy coverString URLs and 9,672 public coverResource contexts; all 9,690 IDs, 113 curation flags/titles, reading links and every other snapshot field retained.
- apply-curation.cjs now permits only expected public-cover transformations in addition to curation, verified independently against allowed URL/path changes; VM-created objects are serialized before strict comparison to avoid cross-realm prototype mismatches. Installed using /tmp/comic-install-rco-curation.py --apply, backup .local-backups/rco-curation-20261211-050642. Existing signed app relaunched (PID51032), no core rebuild.
- 24 Node tests and 7 installed-app WebKit fixtures passed. Native CLI three-cover probe (/tmp/rco-repaired-cover-probe.js) through actual PluginResourceTransport decoded 6,938 / 9,114 / 8,448-byte images. Native grid screenshot showed real RCO covers; 52 newly written public thumbnail JPEGs observed. Diagnosis artifact audits/readcomicsonline/2026-12-11/cover-diagnosis.json.
- UI restored ReadComicsOnline and Must-read only (113). Search AX value tests do not update SwiftUI binding reliably; cleared temporary AX search value. Specific Dark Knight III card was NOT visually revisited; native image transport decode was verified instead. macOS menu actions must activate the app and open/select within the SAME osascript invocation: approval/UI focus changes otherwise dismiss menus. Accessible source control: menu button <source name> of group 1 of window 1; filter: menu button Filter. Main window origin {0,33}, size {1470,871}. MCP captures active window only and may omit popup menus.

## 2026-12-12 — Readable Comic Details layout
- User requested larger text and a cleaner grid/layout for Comic Details. Replaced the cramped 430x590 sheet containing a 320-point caption-sized popover with private ComicDetailsView in Sources/LibraryView.swift: 760x700 sheet, fixed title/Done header and metadata-actions footer, single vertical scroll area, 136x204 cached cover, wrapping 27-point title, 16-point synopsis/metadata values, 18-point section headings, 13-point field labels, 24-point margins and two-column Publication/Creators sections. Long Characters/Teams values use full-width rows. Synopsis no longer has a nested 180-point scroll area. Empty/loading/error states and text selection included. Existing metadata lookup/refresh/source link retained; no metadata or reading-progress writes added.
- Signed Debug build passed /tmp/comic-details-layout-build.log using existing Apple Development blazquez.e@gmail.com / team D46WN8L976, codesign deep/strict verification passed. Installed using /tmp/comic-install-signed-ui-update.py; previous app backup .local-backups/signed-ui-update-20261212-221434/ComicViewer.app. Initial quit was blocked by an open details sheet; closed with Escape and then quit successfully before relaunch. Installed app running with MCP PID57128, 679 local comics, no recent error events.
- Live MCP captured the new Doctor Strange details sheet at 760x700 and observed metadata loading, then populated section shapes. HOWEVER sheet cacheDisplay captures lose opacity/GPU content (white section masks; main Home capture can omit all cover shelves). External window-only screencapture failed to create an image; no screen-recording permission requested or bypassed. Do NOT claim reliable final visual/color QA. No extra UI-only tests added; build and signature checks completed. User was interacting with Home/details during verification. Reader previously Doctor Strange page6/125; no page-position mutation performed.

### Synopsis last and library hover metadata (2026-12-12)
- User asked to move Synopsis below all other Comic Details information, and replace title-only library tooltips with a delayed popover like GetComics' information panel. Synopsis now follows Publication, Creators, and Characters & teams.
- Added private LibraryComicHoverDetails modifier and LibraryComicHoverCard in Sources/LibraryView.swift, used by both CoverCell (library grids) and ContinueCard (Home reading shelves). After 700ms settled hover, a dark native popover shows title, known page count, Author/writer, Penciller, Year, Publisher; unavailable fields omitted. 360-point content width, wrapping 18-point heading / 14-point metadata. Reads local ComicInfo asynchronously only after delay, no network fetch; shows basic title/pages while loading. Task keyed by full comic URL + hover state; leaving/recycling cancels updates and dismisses; tap also dismisses. Removed old .help title tooltips from those two cards. Folder/collection cards unchanged.
- Signed normal Debug build passed /tmp/comic-library-hover-build.log; deep/strict signature verification passed. Installed backup .local-backups/signed-ui-update-20261212-222542/ComicViewer.app. Verified installed executable and debug dylib SHA match build. First open raced previous app exit; relaunched after pgrep confirmed no process. Updated app MCP online PID57629, 679 local comics, no errors.
- Verified actual hover on Doctor Strange Home card via /tmp/comic-hover-check.swift 380 300: MCP reported new 386x246 popover window (360 content plus chrome). Moved pointer to 900 90; popover disappeared, only main window remains. Did not open a comic or change page progress. Build validates layout order; main/sheet MCP screenshots still omit GPU-backed content, so full color/screenshot QA remains limited. App left on Home with pointer off the cards.

### Compact hover styling matched to GetComics (2026-12-12)
- User found library hover card too large and explicitly requested GetComics info-card sizing. LibraryComicHoverCard now matches Sources/BrowseView.swift detail styling: width320 (was360), padding16 (was20), VStack spacing8 (was14), .headline title (was18pt), .caption metadata/pages (was14pt), semibold caption labels fixed90-point column and 8-point row gaps. Removed larger spaced Grid. Same six fields, 700ms delay and lazy metadata behavior retained. Full Comic Details sheet sizing/fonts unchanged.
- Signed Debug build passed /tmp/comic-hover-compact-build.log, deep/strict codesign passed. Installed backup .local-backups/signed-ui-update-20261212-223823/ComicViewer.app. Explicitly confirmed prior process exited before installing/relaunching to avoid previous LaunchServices race. Existing signed ~/Applications/ComicViewer.app launched with --debug-bridge.

## Latest handoff — all progress saved (2026-12-12)
- User explicitly requested saving all progress to memory. The preceding dated entries preserve implementation details, audit evidence, installed plugin/app versions, validation, backups, and known limitations. Preserve all existing dirty/untracked repository work; no commit, reset, cleanup or catalogue recrawl was requested.
- Current delivered UI: readable 760x700 Comic Details sheet, synopsis LAST after Publication/Creators/Characters & teams, and a compact library/Home hover card styled exactly like GetComics (320-point width, 16-point padding, 8-point spacing, headline title/caption values). Hover fields: title, positive page count, Author, Penciller, Year, Publisher; absent fields omitted. 700ms delay; asynchronous local metadata only; leaving/recycling cancels/dismisses. User calls this component the "hover card" and specifically prefers the smaller GetComics sizing. Sources/LibraryView.swift contains the implementation; full detail sheet keeps larger readable typography.
- Latest UI build and install completed successfully: /tmp/comic-hover-compact-build.log, normal developer signing and deep/strict verification; installed ~/Applications/ComicViewer.app; backup .local-backups/signed-ui-update-20261212-223823/ComicViewer.app. Latest recorded running instance was PID58243 with 679 local comics. On THIS save request, a fresh MCP get_state reported the bridge OFFLINE; do not assume it remains connected or claim the app is currently running. No launch/restart performed merely to save memory.
- Validation boundaries: original larger hover card was live-tested appearing and dismissing; compact styling was compiled, signed, installed and confirmed responding via MCP after launch, but no second pixel-level hover visual check. MCP cacheDisplay captures can omit GPU content or display white masks; external screencapture was unavailable. Do not report complete visual/color QA.
- RCO installed plugin remains 1.6.4 with 9,690 cached catalogue entries, 113 exact curated selections (54 original +45 independent shortlist +14 resolved runs), 43 legacy cover URLs repaired and 9,672 public cover contexts made disk-cacheable. Audit/report and review provenance are in audits/readcomicsonline/2026-12-11/ and plugins/readcomicsonline/curation.json. Native transport verified the three known broken curated covers. Other probe HTTP429 responses are rate limiting, not proven missing artwork; no exhaustive successful cover audit claimed.
- Deployment: use signed build/desktop-signed and existing developer identity; never install unsigned fixture builds. Quit may be blocked by an open sheet; dismiss it then quit. Wait until the old process has actually exited before installation/open to avoid LaunchServices restart races. /tmp/comic-install-signed-ui-update.py backs up and installs the app; /tmp/comic-install-rco-curation.py installs the plugin and migrates snapshots. Temporary scripts/logs may disappear; durable source and evidence live in the repository/local backups.
- Keychain: silent startup reads fail closed; Notion may remain paused until explicit Settings → Notion → Unlock Notion and sync. Do not change credentials/ACLs or claim signing alone fixes access. No Notion records or reading positions were modified for these UI tasks.
- User typed `codex --yolo`; explained that it is a CLI launch flag and cannot change this chat's permissions. No permission settings were changed, and no new CLI session was launched. Continue to minimize unnecessary questions while honoring actual tool/sandbox approvals.


## December 13, 2026 — roadmap item 4
- Stable online identity is source ID plus the source's stable issue ID, persisted on Comic and
  reading-history rows. Complete-URL version 1 keys remain the fallback. Preserve ambiguous old
  state instead of assigning it to a guessed source. Migration originals stay on disk.
- Reader, history, Home snapshots, offline lookup, library reset/refresh, Notion receipts/queues,
  server state, and backup/import now use the same reading identity. Backup version 2 preserves
  .online-migrated markers, including resets. Existing backup version 1 still imports.
- Phone progress is persisted per server certificate and comic, with a client ID and monotonic
  sequence. One sender retains updates until an HTTP success acknowledgement. Delayed replies
  cannot remove newer queued positions. Unauthorized writes retain the queue for reconnect.
- Mac ServerProgress.commit serializes local/remote progress on MainActor, checks sequence,
  preserves annotations, records qualification/recency, flushes the open desktop state first,
  updates one library record, and throws on failed persistence.
- Sharing uses TLS via Network.framework, with Swifter restricted to loopback. Pairing compares
  certificate fingerprints and uses a five-minute code. Device credentials persist in Keychain
  and are individually revocable. OPDS has a separate read-only credential and public-certificate
  export. Images send an authentication header. No credentials added to MCP state.
- SharingSecrets uses service ComicViewer.Sharing.v1 with the existing no-prompt interaction
  policy. TLS PKCS#12 needs a nonempty transport passphrase for Security import, and uses
  memory-only import on macOS 15+. Temporary key files stay in the owned work directory.
- iOS has a real test target (iOSTests/ProgressSyncTests.swift). Simulator tests cover persisted
  retry, acknowledgement races, server separation, plus a live isolated Mac server fixture.
- Full Mac regression: 339 passed, 2 interactive keyboard tests skipped (foreground session).
  Final backup/reset tests: 20 passed. iOS live suite: 4 passed, no skips.
- A paired physical iPhone 14 is available and a signed iOS device build/provisioning profile
  was obtained. Physical execution is blocked by locked-device CoreDevice error 12040.
  User was asked asynchronously to unlock it or accept simulator verification; no reply yet.
- Signed Mac app deployed and launched with --debug-bridge. PID at first launch 93983.
  Original GUI PID 71987 quit gracefully. App backup .local-backups/signed-ui-update-20261213-180929;
  profile state/history/Notion backup .local-backups/roadmap4-profile-20261213-180929.
  Final backup-format and hover stability update built and deployed; previous-app backup
  .local-backups/signed-ui-update-20261213-182048. Final GUI PID 95468 responds through MCP,
  681 library comics, scan complete, Home ready, no reported reader/download errors.
  The Downloads consent dialog initially blocked scanning; the later scan completed.
  A launch crashed in AppKit's animated popover resize. Hover metadata now finishes loading
  before presentation, avoiding replacement of the loading content during popover opening.
  Final normal launch succeeded. This mitigates the observed resize path; it does not prove
  every possible AppKit popover crash eliminated. Final build log /tmp/comic-hover-stability-build.log.
  Final hardware check still returns kAMDMobileImageMounterDeviceLocked; do not claim physical
  iPhone execution passed. Simulator/live Mac verification remains the acceptance evidence.
- Debug --sharing-fixture OUTPUT.json requires CFFIXED_USER_HOME and output inside that isolated
  profile. It generates one fake book, in-memory credentials, and a temporary TLS endpoint.
  No personal library data or real credentials. Fixture self-expires after ten minutes.
  Temporary session descriptor /tmp/comic-sharing-device-session.json identifies it.
- Roadmap item 4 code is complete; physical acceptance awaits an unlocked device. Items 5 and
  remaining parts of 6 have not been claimed complete.

## December 14, 2026 — roadmap item 5 complete in source and signed build
- User said continue; continued item 5 (M3/M4/M7/M13), not the remaining item 6 performance work.
- PageIndex uses fingerprinted generations, per-generation extraction locks, scoped file
  consumers retaining directories during reads, an 8-generation cache, and managed work dirs.
  Nonempty output from a failed extractor is no longer published. Full extraction uses fresh
  staging and only publishes successful, complete output. Nested paths remain intact.
- OPDS CBZBuilder caches source/page fingerprint snapshots in bounded managed generations;
  Package instances retain directories across cache clear. Streaming sizes the opened FD.
- ArchiveFingerprint now includes inode/device and creation date as well as size/mtime.
- ArchiveChapterEditor uses journaled same-volume staging, a precommit fingerprint recheck,
  and atomic rename for CBZ. CBR publishes verified sibling before source deletion. Tests cover
  precommit interruption, conflicting writer, normal CBZ trim and CBR publication.
- Notion failures carry shared/item scope. Item-specific failures retain per-item retryAfter
  and failureCount in activity; healthy items continue. Shared auth/throttling/transport/service
  failures stop the batch. Manual sync bypasses delays. Persistence failure restores pending state.
- VerifiedSeedContent checks every piece before advertising a seed (off-main), verifies outgoing
  piece reads, checks source fingerprints, and caches at most 8 pieces/16 MiB per seed. Accepted
  piece sizes are <=16 MiB. Changed sources pause; resume re-verifies; manual pauses persist.
  Seed registration generations guard removal/supersession during verification. Stored-seed saves
  merge records still restoring asynchronously. A moved collection with unchanged inner names works.
- Full suite /tmp/comic-roadmap5-regression-tests.xcresult: 351 executed, 349 passed, 2 interactive
  keyboard skips, zero failures. Final /tmp/comic-roadmap5-final-tests.xcresult: 70 passed,
  no skips/failures. Signed build verified deep/strict; git diff --check clean.
- Final product build/desktop-signed/Build/Products/Debug/ComicViewer.app is ready. NOT installed
  this turn: MCP showed the user actively reading The Private Eye 009, page 6/34, PID95468.
  Left that reading session running. Current installed app therefore predates item 5.
- Updated TORRENTS.md and audits/codebase-2026-12-12.md with behavior, evidence and limits.
  No real library trimming or test torrent announcements; tests use throwaway sources and mocks.
- Item 6 remains next. Physical iPhone acceptance for item 4 still pending from earlier locked
  device checks; no new physical test was claimed in this turn.

## December 14, 2026 — per-issue horizontal comic preference
- User requested a right-click setting for rare landscape comics: default horizontal reading
  plus rotated, uncropped thumbnail covers. Added checked **Horizontal comic** menus to Library,
  Home issue shelves, Collections/reading lists, readable online issue cards, and reader context
  menus. Series/download-post cards do not receive an issue preference.
- Optional ComicState.horizontalFormat is backward compatible and travels with existing state
  relocation, online identity, and backup machinery. ReaderStateStore preserves it across progress
  saves and reset. Library resets including chapter removal keep the format and clear qualification.
- ComicFormatStore in ReaderSettings.swift loads visible issue preferences off-main and caches
  them. A preference edit flushes pending active-reader progress first, atomically updates state,
  preserves annotations/artwork/versions/recency, then clears temporary reader rotation. Damaged
  state is not overwritten. Backup import invalidates the preference cache.
- Reader opens flagged issues horizontally regardless of global rotation. R still temporarily
  rotates; reopening restores the horizontal default. Unchecking restores the global default.
- Shared CroppedCoverImage quarter-turns wide artwork clockwise and fits it completely in the
  existing portrait tiles. Portrait variant covers remain upright and fit completely. Applied to
  local/remote/custom covers, collection and smart shelves, chapter thumbnails, reading lists,
  cover choices and Up Next previews. Original image files and cover caches are not rewritten.
- CollectionItem optionally preserves onlineIdentity so saved library references share format
  state with their reader without rendering-time library scans or download-folder traversal.
- Targeted tests: 54 passed before final library-reset and preview additions. Full final run
  /tmp/comic-horizontal-regression-tests.xcresult: 359 executed, 357 passed, 2 interactive keyboard
  skips, zero failures. Includes actual ImageRenderer pixel checks for both wide-artwork edges,
  state durability/corrupt-state refusal, pending saves, reset, reopen/defaults and backup roundtrip.
- Signed app installed at ~/Applications/ComicViewer.app, signature deep/strict verified.
  Backup .local-backups/horizontal-update-20261214-181820 includes prior app and profile state.
  This deployment ALSO installs the previously pending roadmap item 5 changes.
- GUI PID12592, MCP online: 681 comics, scan complete, The Private Eye 009 restored to page6/34,
  zero recent reader/download errors. Did not automatically flag the user's issue as horizontal.
  Finder opening created a second 900x450 reader window; closed that duplicate via AXCloseButton
  and retained the main 1470x871 reader window. README documents the new option.
- Roadmap item 6 and physical iPhone acceptance for item 4 remain pending.

## December 14, 2026 — horizontal format for an entire series
- User asked to apply horizontal format to all The Private Eye issues without setting each issue.
  Added checked **Horizontal comics** on local series folder context menus and **Series →
  Horizontal comics** in local issue menus. The current folder's background menu also offers it.
- Format preference now inherits through local folder ancestors. The same optional ComicState
  horizontalFormat field on the folder is the default; nil inherits, true enables, false opts out.
  Online source-scoped keys remain independent and do not inherit filesystem preferences.
- Applying a series choice preflights all current descendant state (including nested folders),
  flushes active-reader saves, writes the folder rule, and clears current descendant overrides.
  Unreadable/damaged state aborts before changes. Failed writes attempt rollback while retaining
  original bytes/timestamps and report failed restoration. No archive/image files are rewritten.
- New issues automatically inherit the folder rule. Individual issues can opt out; explicit false
  survives reader saves and resets. Existing backup/relocation machinery preserves folder state.
  Relocation invalidates the format cache. Reader waits for cold inherited settings before
  publishing the first page. Ancestor records and in-flight reads are shared/cached off-main.
- GroupCard now uses the folder preference for its representative cover too. Actual MCP capture
  showed The Private Eye's previously cropped cover becoming a complete clockwise-rotated cover.
- Full final suite /tmp/comic-series-format-regression-tests.xcresult: 364 executed, 362 passed,
  2 interactive keyboard skips, zero failures. Prior focused run: 59 passed. New tests cover
  nested/future issues, sibling prefix boundaries, opt-out/reset durability, corrupt preflight,
  rollback on unwritable descendant state, and cold first-page orientation.
- Signed app installed and verified; backup .local-backups/horizontal-series-update-20261214-183058
  contains previous app and state. Current GUI PID14721, MCP online, 681 comics, scan complete.
- APPLIED the new setting through the actual native folder context menu, not an offline JSON edit:
  filtered local search to The Private Eye, right-clicked folder, clicked **Horizontal comics**.
  Then confirmed AXMenuItemMarkChar ✓ on the folder menu, opened the folder, and confirmed the
  inherited **Horizontal comic** menu on an issue also had ✓. App is left showing its 10 issues.
- Verified the saved series rule at canonical folder
  /Users/esteban/Downloads/Media/Comics/The Private Eye is true. All 10 issues inherit it. Compared
  every individual issue state file against the pre-update backup: all 10 unchanged byte-for-byte
  (or still absent). Issue9 saved progress remains page6. No source comic files changed.
- README updated. Item6 and physical iPhone acceptance remain pending; Notion still reports its
  existing explicit Keychain unlock requirement without a background password prompt.

## December 14, 2026 — horizontal thumbnail direction/fill adjustment
- User changed the requested thumbnail behavior: rotate the OTHER direction and fill every card,
  allowing some cropping. This supersedes the original clockwise/uncropped thumbnail requirement.
- Shared CroppedCoverImage now turns landscape artwork COUNTERCLOCKWISE (-90 degrees), uses
  scaledToFill with centered cropping, and clips to final card bounds. Portrait variant covers
  stay upright but fill their cards too. Reading orientation and issue/series preferences unchanged.
- Updated the existing rendered-pixel regression to assert blue/green/red stripe order for the
  reverse rotation and colored pixels at card sides/corners (no layout letterboxing). Both
  PortraitCoverRenderingTests passed: /tmp/comic-horizontal-fill-tests.xcresult. No full suite rerun
  for this view-only adjustment; prior full series run was 362 passing, two keyboard skips.
- Signed build installed, signature verified; prior app backup
  .local-backups/horizontal-cover-fill-20261214-191906. Current GUI PID15757, MCP online.
- Live MCP capture successfully showed all 10 Private Eye issue cards: counterclockwise rotation,
  filled card widths, centered cropping, no added side bars. App left in The Private Eye folder,
  search The Private Eye. During restoring navigation, AXPress opened issue001 at its existing
  last page32/32; immediately returned with Escape. Issue009 remains saved at page6.
- README and ComicState comment updated to describe the new cropping/direction behavior.

## December 14, 2026 — UI/UX roadmap implementation, first two batches
- User approved the UI/UX recommendations and later said continue. Implemented initial Home/Library/series work and Online/Settings follow-up. Full roadmap is NOT complete. See audits/ui-ux-roadmap-2026-12-14.md for remaining items.
- Home now presents Continue Reading, Recently Added, Recently Read with See All and persistent per-shelf visibility. Removed duplicate library grid, added Browse Library. Uses original GeometryReader/comicGrid layout after direct ScrollView caused blank MCP captures. Final Home capture successfully displayed populated shelves.
- Library exposes Folders/All Comics via toolbar menu, root search shows flat matching issues using recycling grid. Unread uses same first-page/unknown-total semantics as Home. Offline remains accessible via Library filter menu. Folder cards show issue count. Series headers show completion count, next/continue button, first issue's writer/artist/publisher loaded asynchronously and series horizontal options.
- Home/Library show history buttons; folder title menu navigates ancestors. Shelf searches have independent persisted keys. See All uses existing SmartCollectionItemsView. Local context menu now groups Reading, Series and Organize. Larger metadata grouping, pins, custom smart collections etc remain pending.
- Online exposes Discover/Must Read/All Comics, independent per-source persistent ordering/filter preferences. Search labels active source. Sort and actions have separate menus. Refresh dropdown exposes Check for Updates and Rebuild where supported. Source lastSyncedAt shown if available.
- Must Read no longer filters child series issues by their individual curated flag. Back restores parent must-read and shuffle state. Tests cover this and independent source preferences.
- Online Recently Added deliberately pending because first-seen catalog dates are not tracked reliably; publication dates are not addition dates.
- Settings grouped General/Content/Data/Integrations. Scrollable sidebar fits the 660pt window. Refresh exists only for actionable panes; no unrelated rescans in Appearance/Reader. Native viewport test now locates largest scroll area because sidebar also scrolls.
- 13 targeted Home/Library/navigation tests pass (/tmp/comic-ux-final-tests.log), including two new shelf/ancestor navigation tests. 26 Online/navigation/settings tests pass (/tmp/comic-ux-online-tests.log), including two new catalog-section tests and all ten Settings viewports. Signed build and git diff --check pass.
- Installed ~/Applications/ComicViewer.app with --debug-bridge. Latest GUI PID22229; backup .local-backups/ux-dashboard-20261214-221115. Earlier backups ux-dashboard-20261214-194005 and -194142.
- MCP verified Home populated shelves, Library search showing all 10 Private Eye rotated covers, See All route and zero reader/download errors. Final Online live automation limited after System Events returned osascript is not allowed assistive access (-25211). Do not bypass OS permission. MCP read-only tools still work.
- Files touched this work: Sources/LibraryView.swift, RootView.swift, Collections.swift, SettingsView.swift, BrowseView.swift; Tests/ReaderNavigationTests.swift, CatalogTests.swift; roadmap doc, README, MEMORY.

## December 15, 2026 — UI/UX roadmap continuation
- User said “gooooo” and reiterated they want the full roadmap completed. Continue the roadmap rather than treating this update as a final state.
- Added `RemoteCatalog.firstSeenAt` (optional Codable dictionary by comic ID) and preserve/persist first-seen observations across fetched catalog batches. Legacy catalogs use prior sync time as a baseline so the initial migration does not classify the whole existing source as newly added.
- Added Online → Recently Added, limited to 30 days, with per-source persistence. Catalog root items use their stored first-seen timestamps.
- Unified Online Search now has a My Library scope searching local title, series, and ComicInfo tooltip text on a detached worker. Added “Hide books already in My Library” exact normalized title filter for online results.
- Replaced separate sidebar Downloads and Torrents entries with Transfers (segmented tabs, combined active count). Underlying download and torrent panels remain the existing views.
- Added shared Back/Forward controls to Online, unified Search, and Collections; added a completed check badge to local comic covers.
- Built Debug desktop target successfully (`/tmp/comic-roadmap-build3.log`); installed signed build to `~/Applications/ComicViewer.app` with backup `.local-backups/ux-dashboard-20261215-231540`. MCP reports app running PID33292, route Browse. Catalog request still running at first state read; scan is also still warming after launch.
- Roadmap status is updated in `audits/ui-ux-roadmap-2026-12-14.md`. Remaining: fuzzy-but-safe membership matching, compact-width history layout, menu consistency in Collections/reader, user-defined smart collection rules, adjustable cover size, Library multi-select, undo, keyboard cover navigation/previews, and robust cross-issue series identity reconciliation.
- Do not overstate validation: build succeeded and MCP confirmed launch/state; no tests were added or run for this continuation.
- Final pass added the Recently Added sparkle to online cards. Rebuilt successfully (`/tmp/comic-roadmap-build4.log`) and installed backup `.local-backups/ux-dashboard-20261215-231833`; MCP confirms final app PID33629, route Browse, 670 library comics, scan complete, catalog request complete, zero recent errors.
- Follow-up after user said “go on”: Library → All Comics now supports multi-selection, with selection marks/count and batch-add to existing/new collections. `NewCollectionSheet` accepts additional items for the batch. Cover size is a global 160/200/240pt Compact/Standard/Large choice available in Home/Library, Browse, Online Search, and Collections. `GridStyle.tileTarget` reads persisted `grid.coverWidth`; the recycled NSCollectionView reloads/invalidates layout and thumbnail views on size changes. Build succeeded `/tmp/comic-roadmap-cover-size.log` and signed app installed, backup `.local-backups/ux-dashboard-20261215-232915`; MCP PID35037, 670 comics, scan complete, Home snapshot ready. No tests run. Roadmap doc updated. Remaining: user-defined smart collection rules, undo, keyboard cover navigation/previews, compact-width history controls, further menu consistency, series normalization, safe fuzzy duplicate membership. MCP capture currently shows Home toolbar but its scrolling body is black despite the Home snapshot being ready and 21 cover-host views; verify whether this is a stale scroll/capture issue and fix if reproducible. Notion credential state fluctuates and sometimes reports the existing unlock requirement.
- Added undo/redo for removing an item from a manual collection, preserving its previous item index. Build succeeded `/tmp/comic-roadmap-undo.log`, app installed with backup `.local-backups/ux-dashboard-20261215-233152`. MCP PID35444 is showing the Local Library grid with 670 comics and completed scan; capture shows covers rendered, zero recent errors. `Recently Added` home snapshot is not ready on the immediately launched second process yet (expected to warm asynchronously). No tests run. Remaining roadmap documented in the audit; user explicitly expects continued work.
- Implemented saved user-authored Smart Collections in `SmartCollections.swift` and `Collections.swift`: title/series/credits contains text and progress status filters, persisted in UserDefaults, dynamic against current Library, create/edit/delete, cards/results view, and toolbar rule options. Build succeeded `/tmp/comic-roadmap-smart-collections.log`; signed install backup `.local-backups/ux-dashboard-20261215-233612`; MCP PID35918 route Local, 670 comics, scan complete, zero recent errors. Home snapshot is not yet warmed on immediate startup. No tests run. Roadmap updated; remaining tasks: compact history layout, deeper context-menu consistency/series reconciliation, keyboard cover navigation/previews, and safe fuzzy matching.
- Finished the current batch: duplicate filtering now also matches issue numbers when normalized series names agree (zero padding ignored), with the library identity index rebuilt only when library content changes. Library → All Comics arrow keys navigate and scroll focused cover into view; focused card gets a visible outline; Enter opens/toggles it. Text inputs keep native arrow keys. Empty Collections view now offers Smart Collection creation. Build succeeded `/tmp/comic-roadmap-final-batch.log`; installed with backup `.local-backups/ux-dashboard-20261215-234218`. MCP PID36809, Local route, scan complete, 670 comics, zero recent errors. No tests run. Remaining: compact history layout, context-menu/series identity refinements, and a hover preview for keyboard-focused cards.
- Continued the roadmap with keyboard-focused hover metadata previews, narrow-toolbar history controls (buttons collapse to a history menu), conservative normalized Library Series identity (case/accent/punctuation/whitespace), normalized series search, and consistent grouped context menu sections across collections and reading lists. Reader menus already have named action groups. Signed app rebuilt and installed with backup `.local-backups/ux-dashboard-20261215-234855`. MCP confirms PID38469 on Local, 670 comics, scan complete, Notion connected, zero recent errors. Build succeeded (`/tmp/comic-roadmap-menu-consistency.log`); only existing Collections trailing-closure and standard App Intents metadata warnings. Roadmap status updated: `audits/ui-ux-roadmap-2026-12-14.md`. No tests run.
- Continued Phase 1 collections modularization. Persistence now writes proposed state before publishing for create, rename, pin, special role, custom cover, add/remove, reorder, reading lists, undo restore, and reconciliation. Delete publishes only after file removal. Failed legacy migration retains its source and can retry. Store persistence errors surface on the Collections screen and failed create sheets. New collection item batches are written in one file operation. Added failure/retry tests for create, rename, delete, and migration. macOS full suite passed 376 tests, 2 skipped, 0 failures before the last structure-only moves. After moves, focused HomeRecommendation and LibraryOrganization suites passed 27 tests. Extracted CollectionStore.swift, CollectionModels.swift, CollectionCoverViews.swift, and ReadingListViews.swift. Collections.swift reduced from 1,650 to 1,084 lines. Changes pushed in commits fc2c172, 093d152, 3d43519, ef690df. Current migration test logs `/tmp/phase1-home-persistence-tests.log`; full suite `/tmp/phase1-full-tests-final.log`. Roadmap updated at audits/modularization-roadmap-2026-12-16.md. The Collections screen file still owns routing/selection/layout and some save callers beyond that screen don't yet present write failures.
- Continued Phase 1: added `CollectionPersistence.swift` for file IO, migration verification and relocation rollback. RootView now shows collection persistence issues regardless of which screen triggered them. Corrupt JSON reload keeps the last good observable data and reports the filename; regression test added. Focused suites passed 28 tests; full macOS suite passed 377 tests, 2 skipped, 0 failures (`/tmp/phase1-full-tests-final2.log` not yet copied; source result at `build/desktop-signed/Logs/Test/Test-ComicViewer-2026.12.16_14-58-47-+0900.xcresult`). Pending code/docs not yet committed.
- Follow-up persistence work: batch additions now commit once and report failure to drag/drop; tests cover all-or-nothing behavior. Reading-list classification is included in initial creation, preventing a two-write partial setup. Migration retry preserves any valid already-migrated collection. Added multi-file relocation rollback regression. Focused persistence/organization suites now pass 30 tests. Commit `125a008` is pushed; current follow-up still needs commit/push. Scheme and MEMORY.md diffs are generated/local-only and should not be included.
- Completed Phase 1 exit checks: undo/redo restores collection item order after reload, failed remove registers no undo, multi-file relocation rollback keeps disk/memory aligned, and all relevant callers compile. Extracted shared download overlay to `Sources/DownloadOverlay.swift`, shared FSEvents utility to `Sources/DirectoryWatcher.swift`, and server-used link resolution to `Sources/CollectionOpening.swift`; `Collections.swift` is now 811 lines. Focused Home/Organization tests pass 31; final full suite passes 380 tests, 2 skipped, 0 failures. Build succeeds. Phase 1 is complete. Follow-up code, tests and roadmap still need committing/pushing. Existing mobile scheme diff and MEMORY.md remain local only.
- Phase 1 changes completed and pushed in `125a008`, `0a92521`, and `a0c3543`; only existing `ComicViewerMobile.xcscheme` and this private MEMORY.md remain uncommitted. Started roadmap Phase 2 with pure `ReadingStatus`: completed when a known page count is reached, else in-progress after page 1 (including unknown totals), else unread. Applied to Library filter, built-in and saved Smart Collections, Home snapshot, series completion counts and badges. Continue Reading retains its deliberate 3-page minimum. Added status table and smart-filter agreement test. HomeRecommendationTests 9/9 passes; full suite is running. Changes not committed yet.
- Phase 2 tests now also persist unique fixture progress so the asynchronous Home snapshot and built-in unread/completed shelves are verified against saved Smart Collection filters. HomeRecommendationTests passes 9/9. Full suite result: 379 passed, 2 skipped, 0 failures. Code and roadmap still need commit/push; no behavior changes since the full suite.

- Phase 2 was committed and pushed as `ff09f0c` (one shared reading status); the full suite passed 379 tests, 2 skipped, 0 failures. Phase 3 is now implemented in `LibraryResultSet.swift` and `OnlineSearchView.swift`: unified local result snapshots, revision-scoped cancellation, off-main derivation, and accurate visible counts. Focused tests passed 5/5; full macOS suite passed 386/386 with zero failures or skips.

- Phase 3 committed and pushed as `7f66ec1`; full suite 386 passed, 0 skipped/failures. Began Phase 4: moved PluginComicOpener to its own source file and replaced AppRouter internal LibraryModel.shared access with the injected navigationLibrary. Focused reader-navigation and saved-collection-open tests are running.

- Phase 4 in progress: extracted PluginComicOpener, removed AppRouter singleton library reads, and threaded injected LibraryModel through collection downloads, reading-list lookup/edit, and bundle screens. Focused navigation/opening tests passed 15/15 including new isolated-library lookup test; full suite passed 385 tests, 2 skipped, 0 failures.

- Phase 4 committed and pushed as `402ab9e`; full suite 385 passed, 2 skipped, 0 failures. Began Phase 5: extracted ReaderShortcut key interpretation into a pure resolver; tests cover LTR/RTL arrow meanings, menu-mapped printable shortcuts, shift rotation, and unknown keys. Focused suite passed 2/2; full suite passed 387 tests, 2 skipped, 0 failures.

- Phase 5 follow-up: menu actions and key bindings now invoke the same `executeReaderCommand` for navigation, chapter markers/grid, rotation, zoom, and captions. Focused shortcut/navigation tests pass after this change; full suite is running.
- Phase 5 menu/key follow-up committed and pushed as `ed81c49`; both dispatch through the shared reader-command executor. Full suite remains green.
- Phase 6 implementation complete locally: shared wire Codable models, same JSON fixtures decoded on Mac and iOS, live Mac API response decoding, shared ServerClient HTTP status validation, and common torrent import/magnet registration. iOS simulator suite 5 passed/1 skipped; full Mac suite 389 passed/2 skipped/0 failures. Phase 6 changes still need commit/push.
- Phase 5 remaining extraction now implemented locally: NativeContinuousComicReader and its AppKit view classes moved to `ContinuousComicReader.swift`; pure viewport/page metrics extracted and tested. Focused layout/navigation suite 11/11; full suite passed 392 tests, 2 skipped, 0 failures.

- Modularization roadmap Phase 5 continuous-reader extraction committed and pushed as `5d63c91`; Phase 6 shared wire contracts committed/pushed as `c0cae66`. Roadmap implementation is complete. Final Mac suite: 392 passed, 2 skipped, 0 failures. Full iOS simulator suite: 5 passed, 1 environment skip, 0 failures. Performance improvement is structural (off-main result building/cancellation); the repo has no automated UI input-to-paint benchmark. Only private MEMORY.md and generated mobile scheme remain uncommitted.
