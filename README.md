# ComicViewer

A native **macOS** comic reader with an **iOS** companion, built in SwiftUI.

## Features

- **Reader** — paged or continuous vertical reading, pinch/scroll zoom & pan, Horizontal/Vertical view
  (rotate portrait pages), content-aware fit-to-width, user-created named chapters, resume.
- Choose **Reading mode → Continuous scroll** to stack upright pages vertically: right-click
  a page on the Mac, or use the reader's mode button on iPhone. The Mac also offers this under
  **Settings → Reader → Reading mode**. Switching
  modes keeps the current page; scrolling updates the same saved reading progress. The mode is
  remembered on each device, and page images load as needed.
- **Library** — folders and archives (`.cbz`/`.cbr`/`.zip`/`.rar`/`.7z`), Continue Reading,
  Collections, `ComicInfo.xml` metadata + on-demand fetch from ComicVine.
- **Online sources** — a generic runtime for user-installed JavaScript plugins and configurable
  catalogue feeds. No website-specific integrations are distributed in this repository.
- **LAN sharing** — an opt-in Wi-Fi server (pairing code + Bonjour) exposing:
  - a **JSON API** consumed by the native iOS client (`iOS/`), and
  - an **OPDS catalog** any reader (KOReader, Panels, Chunky, …) can browse and download from.
  Large archives stream page-by-page (no full extraction).

## Organizing and navigating

- Hold a comic cover to arrange thumbnails, then drag it before another cover. Choose **Done**
  to finish. The Library sort menu includes **Custom Order**.
- Drag a comic onto a folder to move it on disk. Drop one comic onto another outside arrangement
  mode to create a folder containing both. Folder and comic context menus offer rename and move
  actions; the folder toolbar can create subfolders. Moves preserve reading state and collection links.
- Drag cards onto collection tiles to add them, onto another collection item to create a new
  collection, or onto **Collections** in the sidebar to create a collection from another section.
- Saved online collection cards reopen through their installed source, including older favorites
  without saved reader actions. Series show their issues inside the app; readable issues open the
  reader. Missing or disabled sources show a source error rather than launching a browser.
- Comic Details can save fetched metadata for online comics locally in the app's data directory.
  Local comics continue to use ComicInfo.xml folders or archive sidecars.
- **Recently Added** groups files sharing a folder into one entry with an item count, including
  series folders configured as library roots. Opening a group shows its files; single-file entries
  open normally. Group recency follows its newest member, and searching also matches member titles.
- Opening a folder with one comic goes straight to that comic (or its chapters), with Back returning
  to the parent view. This uses the full folder contents, independently of search filters.
- Covers and chapter thumbnails use the same portrait **2:3** tile. Wide images keep their right edge, cropping excess from the left
  to fill the tile while keeping their proportions; source images are unchanged.
- For a landscape-format issue, right-click its cover or an open page and check **Horizontal comic**.
  It opens horizontally regardless of the global rotation default. Its wide cover and chapter
  thumbnails turn counterclockwise and fill the portrait cards, cropping centrally as needed to
  remove empty sides. Portrait variant covers stay upright and also fill their cards. Uncheck it to restore the normal behavior. The preference
  follows that issue's saved state, survives reading resets and backups, and leaves image files untouched.
- For an entire local series, right-click its folder → **Horizontal comics**, or right-click any
  issue → **Series → Horizontal comics**. This applies to all current issues, including nested
  folders, and newly added issues inherit the saved default. Individual issues can opt out with
  their own **Horizontal comic** setting. Applying the series choice again clears existing issue
  exceptions. Folder renames and reading-state backups preserve the series default.
- The special **What's New** collection stays first under every collection sort and has a subtle
  warm neon backlight behind its cover. Its special status is saved independently of its name.
- Right-click a collection, reading list, local series folder, or online comic/series and choose **Choose cover…**.
  Browse subfolders to choose a contained book cover. The picker shows one folder level at a time;
  chapter thumbnails are not offered as cover choices.
  Online series offer their issue covers; **Choose image…** also accepts an image from your Mac.
  Online artwork is shared between Collections and its source catalog.
  **Use automatic cover** restores the default. Chosen artwork is saved independently of list
  order and follows folder renames; browsing the picker does not count as reading.
- Browsing skips redundant wrapper folders that contain only one populated subfolder and no
  direct comics. Meaningful branches and library roots remain visible; files stay in place.
- Renaming or moving local content preserves progress, named chapter bookmarks, metadata sidecars,
  collection links, reading-list entries, and navigation references. A persistent location index
  recognizes later Finder renames/moves by filesystem identity; bookmarks follow renamed library
  roots after relaunch. Tracking starts with the first scan of this version. For moves across
  volumes, use the app's Move action: external copy/delete operations can change filesystem identity.
  Conflicting saved states are retained rather than overwritten.
- **Cmd+R** refreshes the active section, window, or queue panel. Reader Escape returns to its
  opening context; **Cmd+[ / Cmd+]** navigate browsing history. Local folders, searches, collection
  views, and scroll positions are remembered.
- In the reader, type a chapter number using the number row or keypad. Each keypress jumps
  immediately. Digits combine for one second after each press: **1**, then **2**, jumps
  first to chapter **1**, then to **12** if it exists, otherwise **2**. Enter clears the prefix, Backspace edits it, and Escape
  clears an active prefix. Shift + arrows still changes chapters.
- When the current issue has no chapters, numbers select sibling issues in natural filename order
  (Issue 1, Issue 2, Issue 10). This fallback checks that the folder's comics have no saved or embedded
  chapters. Shared library roots and the standalone **Comics** folder are excluded. Selecting an
  issue opens its first page, preserves the one-second prefix, and keeps the reader's return context.
- **O / P** jumps to the comic's first / last page; **Q / W** jumps to the current chapter's first /
  last page. Command shortcuts such as Cmd+Q, Cmd+W, and Cmd+O keep their normal behavior.
- **Settings → Appearance** enables a plain-text clock only while reading, at the top left,
  center, or right relative to the reading rotation.
- Quick previews retain their resume position. Recently Read updates after 30 seconds of active
  reading, or 10 seconds with activity on at least three pages. Existing reading history is retained.

## Library responsiveness

Home prepares its shelves in the background and reuses them until library or reading data changes.
Section changes reuse folder listings; filesystem watchers keep local content current, and Cmd+R
still requests an explicit scan. Covers load on demand rather than extracting every archive during
library scans. Standard 200 × 300 point cards request 400 × 600 pixel covers on a Retina display;
new disk thumbnails use JPEG quality 0.78. Original comic images are unchanged. Decoded cover caches
have separate 96 MiB local and 64 MiB remote budgets; these are cache limits, not total app memory.

## Streaming online pages on macOS

In paged mode the reader prepares 12–15 pages ahead and one behind. Faster
turns increase concurrency from two to four. Issues of up to 48 pages can
continue downloading in the reading direction one page at a time after
nearby work finishes. This can use extra bandwidth. Original image bytes
use up to 96 MiB of temporary disk per open comic, cleared on reader close.
512-pixel previews and fallback bytes share a 24 MiB allowance within the
128 MiB remote cache budget. Files are unencrypted in the private work
directory. Abandoned runs are removed at the next launch.

For progressive JPEGs, the reader can show a 768-pixel preview as soon as the
first scan arrives, then replace it with the normal display-resolution page.
This uses one transfer. The source controls the encoding, so ordinary JPEGs
and other formats still need the complete download. In the performance logs,
compare `reader_page_preview` with `reader_page_ready` for the same page.
If the full transfer fails, use Retry full quality in the paged reader.

Memory recordings include cumulative counts of full cache hits, prepared pages,
in-progress requests, cold loads, decoded progressive scans, previews shown
and visible paged loads. Divide the change in page_visible_total_ms by the
change in page_visible for mean time to the first displayed image.
The recording also counts disk hits without a prepared preview, visible loads
under 50 ms and at least 500 ms, and the longest wait in milliseconds.

Full quality gets a 50 ms head start before an available preview appears.
In paged mode turns less than 350 ms apart can show a preview immediately.
The final image always replaces the preview as soon as it is ready.

Launch with `--memory-log --compare-previews` for a single-session comparison
in the online paged reader. The first page of each book is excluded from
the comparison columns. Within each speed group, successive pairs randomly
assign one turn to adaptive display and the other to full quality only.
Both prepare the same images. Compare the final `adaptive_*` and
`no_preview_*` totals. Divide visible and full times by their respective
counts. A turn interrupted before completion contributes only to stages
it reached. Times end when the reader publishes the image, before screen
refresh. Without the comparison flag all turns use adaptive display.

## Recording memory on macOS

Choose **Help → Start Memory Recording** in a Debug or Release build. To include
launch, quit the app first and run `open ~/Applications/ComicViewer.app --args --memory-log`.
Leave the library idle for 30 seconds, read the large comic, return to the library
for 30 seconds, then repeat with a smaller book. Choose **Help → Stop Memory
Recording and Show File** to reveal the CSV in Finder.

Remote page caches close when the reader session ends. Large catalogs (5,000+
entries) use temporary SQLite storage with up to 128 decoded records per database.
The original manifest or saved snapshot remains the source for future launches.
The CSV reports live SQLite rows and cached records across databases, plus cumulative
record reads since launch. These counts exclude the title summaries retained for browsing.

Recording is off by default. Samples are written locally every two seconds for
up to 900 samples in `~/Library/Logs/ComicViewer/`. Files remain until you delete
them. They include section names, page numbers, dimensions and counts, without
comic names, paths, URLs or credentials. Nothing is uploaded.

Compare changes in `footprint_mib` with the heap and individual cache columns.
These measurements overlap. The current bitmap may also be in the page cache.
Archive entries count indexed pages, not bytes of extracted files. Short spikes
between samples and individual owners of graphics allocations require Instruments.

The extra CSV columns track catalog rows, merged rows, pending loads, retained
search indexes and registered plugin resources. Archive counters report activity
across currently cached sessions, so they can decrease after eviction. Live image
bytes estimate bitmaps referenced by DisplayImage values, including cached images.
They exclude graphics surfaces and other owners of the same bitmap. Compressed
memory is part of process accounting. Do not add it to the footprint.

To compare runs, spend at least 30 seconds each in Home, Online, Home again,
the large CBZ and Home after closing it. Record which Online source you used
separately. Browse loads the selected source, while unified search loads all.
After 10 seconds away from Online, idle catalog data and search indexes can
be released. Streamed ZIP comics of at least 512 MiB or 500 pages load on
demand unless a feature explicitly requests the whole archive.

## Build

The Xcode project is generated with [XcodeGen](https://github.com/yonasstephen/xcodegen) from
`project.yml`.

Local builds use an Apple Development certificate so Keychain can recognize the app across
updates. Put `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the git-ignored `LocalSigning.xcconfig` and
use the same signing team for Debug and Release. `Signing.xcconfig` includes this local setting.
Machines without a signing certificate can explicitly pass `CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=`
for ad-hoc builds; those builds have a different Keychain identity after code changes.
Do not launch a test product built with `CODE_SIGNING_ALLOWED=NO` as the everyday app: its
linker signature does not preserve the app's Keychain identity. Rebuild and launch with the
configured developer certificate after running unsigned test builds.

Background Notion sync never authorizes a Keychain dialog. Silent reads disable interaction for
the legacy login Keychain as well as requesting noninteractive SecItem access. If macOS denies
access, queued readings remain intact and Settings → Notion offers **Unlock Notion and sync**.
Only explicit Settings actions may request authorization, and denied requests are not retried
in the background. Signing alone does not grant access to an existing Keychain item: macOS may
need a one-time **Always Allow** for the signed app to sync automatically across launches.
The legacy guard uses Apple's
[Keychain interaction control](https://developer.apple.com/documentation/security/seckeychainsetuserinteractionallowed(_:)).

```bash
xcodegen generate                                   # regenerate ComicViewer.xcodeproj after edits
xcodebuild -scheme ComicViewer -configuration Debug build   # macOS app
```

Targets: `ComicViewer` (macOS), `ComicViewerMobile` (iOS), `ComicViewerTests`, and `ComicViewerMobileTests`.
Reading-state backup format 2 preserves online identity migrations and reset markers. Earlier
format 1 backups can still be imported.
The project uses generic example bundle identifiers. Replace them and configure your signing team
in Xcode before distributing an app build.

### iPhone companion

The iPhone app has Library and Collections tabs, nearby-Mac discovery, and manual pairing through
**Settings → Sharing** on the Mac. Keep both devices on the same Wi-Fi. Sharing uses HTTPS.
On first connection, compare the fingerprint shown by the phone with the Mac's Sharing settings,
then trust the Mac and enter its five-minute pairing code. Paired-device credentials and certificate
pins are stored in Keychain. The Mac lists paired devices for individual revocation.

External OPDS readers use the HTTPS `/opds` address and the separate read-only password shown in
Sharing settings. They must support trusting a self-signed certificate. Use **Export sharing
certificate…** if the reader needs a certificate file. The OPDS credential cannot authorize progress
writes or the companion API.

- Browse compact folder cards and portrait covers; search the current folder, sort comics, or pull
  down to refresh. Continue Reading shows in-progress books in the current folder.
- Collections are supplied by the Mac. Local books and saved online comics from enabled,
  readable source plugins open in the phone reader. Online series first show their issues.
  The Mac resolves and streams source images using its existing source session; source login or
  verification must be completed on the Mac. Website-only links remain unavailable for reading.
- Swipe pages, pinch or double-tap to zoom, and tap once to hide reader controls. The page slider
  and previous/next buttons also navigate. Progress updates the library immediately and saves to
  the Mac, including when closing the reader or backgrounding the app. The latest unacknowledged
  position remains on the phone and retries after reconnecting. A delayed older request cannot
  overwrite a newer acknowledged position. A pending-sync message appears in the reader if needed.
- The Mac button opens connection details; disconnecting returns to the pairing screen.

Simulator build (no device signing required):

```bash
xcodebuild -project ComicViewer.xcodeproj -scheme ComicViewerMobile -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/MobileUI CODE_SIGNING_ALLOWED=NO build
```

### iOS device install

```bash
xcodebuild -project ComicViewer.xcodeproj -scheme ComicViewerMobile -configuration Debug \
  -destination 'platform=iOS,id=<device-udid>' -allowProvisioningUpdates build
xcrun devicectl device install app --device <device-udid> \
  "<derived-data>/Build/Products/Debug-iphoneos/Comic Viewer.app"
```

## Headless self-tests

The app runs headless test harnesses via CLI flags, e.g.:

```bash
ComicViewer --readcomicstest   # connector parser tests
ComicViewer --chaptertest <folder>
```


### Reader performance diagnostics

The app includes measurement-only instrumentation under the unified logging subsystem
`org.example.comicviewer`, category `Performance`. It records first-visible-page latency,
per-page load signposts, image decode time, cache hits/misses, archive preparation/extraction time,
and remote page probing/loading time.

To inspect the numeric logs from Terminal:

```bash
log show --style compact --info \
  --predicate 'subsystem == "org.example.comicviewer" AND category == "Performance"'
```

For interactive timing, open Instruments → Points of Interest and select the ComicViewer process.
The `Reader Page Load` signposts can then be compared against cache/decode/archive/network events.


## Source plugins

The macOS Online browser supports installable JavaScript source plugins. A plugin can own its URL
rules and DOM scraper, so new comic sites can be added without modifying or forking the app.

See [SOURCE_PLUGINS.md](SOURCE_PLUGINS.md) and [examples/source-plugin-template.js](examples/source-plugin-template.js).


## Torrent sharing

The macOS app can create BitTorrent v1 torrents from comics, folders, or series, seed them directly
from the original files, copy magnet links, and download `.torrent` files or magnets. See
[TORRENTS.md](TORRENTS.md).

Local library folder listings are prepared off the main thread and reused between section visits.
Local cover grids and Home shelves recycle native cells, keeping image work near the visible
viewport. Streamed archives prepare the cover/resume/next pages first and resolve other chapter
images on demand. See [UI_PERFORMANCE_RESULTS.md](UI_PERFORMANCE_RESULTS.md) for measured
fixtures, Release baseline results, and the limits of the current live comparison.

Online catalog ordering supports **Title A–Z**, **Date: oldest first**, and **Date: newest first**.
Choosing an order turns shuffle off and browses the full loaded catalog. The shuffle button toggles
random browsing on/off; right-click it for **Shuffle again**. Each catalog remembers its sort and
shuffle choice across launches. Dates use publication metadata and issue titles/filenames where
available; year-only entries follow precisely dated issues within that year, and undated entries
come last in both directions. Large catalogs still render in a window rather than loading all covers.

## Notion reading tracker

Settings → Notion connects to an existing Comics Tracker database. Create an internal Notion
connection with read, insert, and update content capabilities, grant it access to the database,
and paste its secret into the secure field in the app. See [Notion's connection setup guide](https://developers.notion.com/guides/connections-and-tokens/internal-connections).
The app validates the schema before connecting and stores the secret in macOS Keychain.
The tracker requires a title property, a `Status` status property containing `In progress` and
`Done`, and a `Date Finished` date property. It does not alter the database schema.

After connection, new qualified reading sessions sync automatically. Reading qualifies after
30 active seconds, or 10 active seconds across at least three pages. Brief previews do not queue
updates. Reaching the final page during qualified reading records `Done` and a completion date.
Earlier reading history is not imported automatically. Use Sync pending readings to retry queued
updates; disabling automatic sync pauses capture and background retries.

Only status and the first completion date are updated on existing entries. Existing finished
entries, creator credits, and relations are preserved. New entries receive the comic title and
reading fields. Exact-title matches are reused; ambiguous titles and entries already linked to a
different comic stop with an explanatory message. Local entry links and the retry queue are
stored in `notion-tracker.json` in the app's Application Support directory, without the secret.
No HTTP request runs on the reader's main actor. Repeated page saves do not enqueue repeated
status writes. Pending events survive restarts and are retried while automatic sync is enabled.

Settings → Notion also shows a native comic activity list. Each entry displays its reading
status and whether it is Ready to sync, Syncing, Synced, or Needs retry. Successful results stay
visible after the queue empties; errors and retry results appear beside the affected comic.
The latest 500 completed updates are retained across restarts, alongside every pending update.
Previously saved page links are restored as synced entries when upgrading; their unknown sync
timestamps are left blank. The list records the app's sync results, rather than continuously
polling Notion for manual changes made elsewhere.

### Notion metadata

New reading updates automatically include available embedded `ComicInfo.xml` metadata.
Settings → Notion → Fill missing metadata backfills linked comics. A Metadata… button beside
each comic opens a native form for reviewing credits, series, issue/collection range, publisher,
and source references. It also offers Comic Vine volume/edition search using the API key already
supported by the app. Exact issue credits are fetched for the selected issue; an unspecified
multi-issue volume supplies only series/publisher information, while a single-issue collected
edition is unambiguous. Search results are reviewed before applying.

Only empty Writer, Artist, Publisher, Series, and Issues fields are filled. Existing values,
titles, reading status, finish dates, and relations are preserved. Publisher names are matched
against existing Notion select options (for example DC Comics → DC); no options or schema are
created. Reviewed metadata and source references are retained in the app's local tracker cache.
Keychain reads/writes/deletes run on a utility task so macOS authorization cannot block the UI.

### Browsing and organization

Home shows Continue Reading, Recently Added and Recently Read. Use See All to browse a shelf, the sliders menu to hide or show shelves, and Browse Library for the full collection. Library's view menu switches between Folders and All Comics. Searching from the Library root displays matching issues directly. Series pages show completion counts and a reading shortcut. The folder title menu provides access to parent folders.

Online has Discover, Must Read and All Comics sections, remembered separately for each catalog. Sorting and catalog actions have separate menus. The dropdown beside Refresh offers Check for Updates and, for incremental sources, Rebuild full catalog. Opening a curated series displays all its issues.

The remaining UI/UX roadmap is documented in [the December 14 plan](audits/ui-ux-roadmap-2026-12-14.md).
