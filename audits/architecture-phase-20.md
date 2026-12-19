# Comic Viewer architecture review

The reader, library, catalog and download workflows now have identifiable owners within the macOS application target. The largest remaining risk is cross-feature access to mutable state. Prioritize isolating the server's view of the library and testing multi-window interactions before making more file splits.

## Scope and inventory

Run `node tools/audit-architecture.mjs` with Node 22 and Git. The tool reads tracked Swift sources from the working tree. It excludes test targets and counts physical lines, including comments. The folders are organizational boundaries. Swift still compiles the macOS features together.

| Target or shared source | Swift files | Lines | Task.detached matches | @unchecked Sendable matches |
| --- | ---: | ---: | ---: | ---: |
| macOS | 158 | 32,596 | 58 | 11 |
| iOS | 8 | 1,632 | 0 | 2 |
| Shared | 2 | 97 | 0 | 0 |

The largest macOS source is `LibraryView.swift` at 864 lines. The nine-store count fell from 181 at commit `1d5e597` to 89. The remaining matches include 30 for LibraryModel, 18 for SourcePluginStore and 14 for AppModel. This is a text search for explicit type names followed by `.shared`. It can include comments and misses shorthand references. Counts of detached tasks and unchecked conformances identify code to inspect, not confirmed defects.

## What the boundaries protect

| Responsibility | Owner | Regression coverage |
| --- | --- | --- |
| Screen transitions, reading-list activation | AppRouter, ReadingListCoordinator, ReaderCoordinator | ReaderNavigationTests checks delayed entry invalidation, ranges and return destinations |
| Progress files and legacy state | ComicStateFiles, ReaderStateStore, LibraryReadingState | ReaderStateStoreTests checks relocation, format preservation and failed migrations |
| Downloads and offline copies | DownloadManager, FileDownloadService, CompletedDownloadStore, OfflineComicStore | PluginResourceTests exercises mirror fallback, cancellation, incomplete files and offline opening |
| Reading activity and page positions | Shared/ReadingActivity.swift | SharingContractTests, ReaderStateStoreTests and server progress tests |
| Sync retries and acknowledgements | ServerConnection | ProgressSyncTests covers disconnects, newer positions, retry ownership and server changes |

## Native reader profile

Run the macOS test scheme on a Mac after generating the project. The following command selects only the native profile.

```sh
xcodegen generate
xcodebuild test -scheme ComicViewer -destination 'platform=macOS' \
  -only-testing:ComicViewerTests/ReaderProfileTests CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

The test generates a stored ZIP with twenty distinct 1,600 × 2,400 JPEG patterns, opens it as a CBZ and drives the continuous reader through all pages in an 800 × 900 point AppKit window. Each sample waits for page loads and overscan before timing layout and bitmap capture. The first-page timer starts after fixture generation and ends when the reader has a decoded image. RSS is sampled for the whole test process before opening, after the first page and after each draw.

| CI run | First page | Median draw | P95 draw | Starting RSS | Highest sampled RSS | Maximum hosted pages |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [Phase 18](https://github.com/buranko-kun/comic_viewer/actions/runs/50504665674) | 325.6 ms | 12.8 ms | 18.1 ms | 355.8 MiB | 609.0 MiB | 3 |
| [Phase 19](https://github.com/buranko-kun/comic_viewer/actions/runs/50504880830) | 229.3 ms | 17.1 ms | 29.3 ms | 351.1 MiB | 642.3 MiB | 3 |

The second run reached the first page sooner but spent longer drawing and recorded higher RSS. Two separate hosted runs cannot establish a performance trend. Both kept the number of mounted page views bounded. The second run also verified that teardown cancels pending loads and removes the views. Its macOS suite passed all 433 tests. The iOS simulator passed nine tests and skipped live pairing.

The 256 MiB decoded cache budget covers one cache. Other process memory includes AppKit, decoded images still referenced by views, archive buffers and earlier tests. RSS samples cannot establish a leak or the true peak. Bitmap capture excludes display presentation and cannot establish frame rate. For a device baseline, repeat with a user-owned large CBZ and a solid archive on the target Mac, recording physical footprint and frame intervals in Instruments through open, scroll, reverse, close and reopen.

## Remaining work in priority order

1. **Server and storage dependencies.** `ComicServerAPI`, `OPDSServer` and `StorageUtility` access live library state directly. Supply a read-only library snapshot and explicit progress update operations. Verify isolated server requests cannot mutate another library.
2. **Prefetch ownership.** The remote page cache shares a scheduler across sessions. Replacing the target can displace another window's queued prefetch. Test two readers with different page ranges before scoping scheduling per session. Preserve coalescing for the same in-flight resource.
3. **Persistence coordination.** Atomic replacement prevents partially written files. Independent read-modify-write operations can still lose concurrent field updates. Test interleaved mobile progress, cover changes and local chapter edits before introducing per-key serialization.
4. **Lifetime coverage.** Review the plugin, torrent and server types that use unchecked sendability with Thread Sanitizer on a Mac. The review in Phase 19 focused on download callbacks, continuous-reader teardown and iOS sync. Live pairing requires an isolated Mac fixture and is skipped when unavailable.
