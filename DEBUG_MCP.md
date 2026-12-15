# Local app inspection

Debug builds include an opt-in inspection bridge. Ordinary Release builds contain no bridge.
An optimized diagnostic build can explicitly enable it with `PERFORMANCE_DIAGNOSTICS`;
it still requires `--debug-bridge` at launch.
The server uses Python 3's standard library and requires no package installation.

Start the built app with the bridge enabled (replace the build path as needed):

```sh
open /path/to/ComicViewer.app --args --debug-bridge
```

Quit an already-running instance first: macOS does not deliver new launch arguments
to an existing process. The connection stays active until that instance quits.

Register the MCP server in Codex:

```sh
codex mcp add comic-viewer -- python3 /absolute/path/to/comic_viewer/tools/comic-viewer-mcp.py
```

Reconnect MCP servers or start a new Codex session after registration.
Registration follows the [official Codex MCP instructions](https://developers.openai.com/codex/mcp).

## Tools

- `get_state`: current route, comic/page, opening/loading flags, timeline preferences,
  download jobs and percentage, app notices, visible window dimensions, library scan/count,
  and Home snapshot readiness, shelf count, Recently Added entry count, build count, and last build duration.
- `get_recent_errors`: bounded in-memory history of observed reader, download, and
  plugin errors. Errors are sampled every 200 ms; brief errors may be missed. No
  historical log file is created.
- `capture_window`: PNG of the active ComicViewer window's content using AppKit.
  No desktop capture, mouse control, or access to other applications. It does not
  capture the native title bar. External compositor surfaces such as embedded browser
  video and SwiftUI scroll-view contents may not render in the snapshot. A blank captured
  scroll area does not establish that the on-screen view is blank; corroborate with native
  accessibility/layout checks or an authorized compositor capture.

Snapshots are requested on demand, not recorded continuously. The same tools can
be used directly while diagnosing MCP connectivity:

```sh
python3 tools/comic-viewer-mcp.py --call get_state
python3 tools/comic-viewer-mcp.py --call get_recent_errors
python3 tools/comic-viewer-mcp.py --call capture_window --output /tmp/comic-window.png
```

## Connection and scope

The app polls requests in `/tmp/comicviewer-debug-<uid>`, owned by the current user
with mode 0700. Each launch has a session identifier so stale requests cannot target
a new session. Only one app instance owns the connection; a newer instance takes over.
The MCP process communicates with its client over standard input/output. No HTTP
port, credentials, browser cookies, plugin settings, or plugin payloads are exposed.
URLs in error messages have their query, fragment, and authentication values redacted.
Returned state and screenshots can contain the names/content currently visible in
the app, as expected for local debugging.

Run protocol/IPC tests with:

```sh
python3 -m unittest discover -s Tests -p test_debug_mcp.py
```


## Optimized performance measurements

Build an optimized app with local inspection enabled while retaining package flags:

```sh
xcodebuild -project ComicViewer.xcodeproj -scheme ComicViewer -configuration Release \
  -derivedDataPath build/Performance \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PERFORMANCE_DIAGNOSTICS' \
  ONLY_ACTIVE_ARCH=YES build
```

The state includes prepared directory-index build counts/time and native cover hosting-view
creation/configuration counts. Repeated navigation should reuse unchanged model data; scroll
configurations may increase while hosting views are recycled. These counters are process-wide,
not per-screen memory measurements.

`tools/profile_ui.py --label NAME --native-menu --output /tmp/ui-profile.json` switches
Collections → Library → Home → Library → Home. It requires Accessibility access. It writes
partial results with `complete: false` if interrupted. Acknowledgement includes AppleScript
and bridge polling overhead; use an Instruments Animation Hitches recording for rendering
measurements. Wait for `libraryScanning: false` and matching library/window state before
comparing runs. An empty/incomplete library is not a comparable workload.

`get_state` includes `keyWindow`, the title of the current key window (empty while the app is
inactive). When testing Settings, activate and raise **Comic Viewer Settings**, then verify this
field before and after the replay. Inspecting a background window through Accessibility does
not establish that global scroll events were delivered to it.


## Sharing integration fixture

Debug builds accept `--sharing-fixture OUTPUT.json` when `CFFIXED_USER_HOME` points to an isolated
profile and the output file is inside that profile. The fixture creates a generated one-page book,
starts an in-memory credential store and an HTTPS server, and writes its temporary connection
parameters with owner-only file permissions. It expires after ten minutes. This does not expose
the running user's pairing credentials through MCP.

The iOS test `ProgressSyncTests/testLiveMacPairingImagesAndAcknowledgedProgress` accepts
`CV_SHARING_HOST`, `CV_SHARING_PIN`, and `CV_SHARING_CODE` in its test environment. It verifies
the certificate, pairs, loads an authenticated page, posts progress, and checks the saved position.
Without the fixture environment, that one integration test skips. The other iOS tests cover
persisted retry, delayed acknowledgements, and server isolation with an injected transport.
