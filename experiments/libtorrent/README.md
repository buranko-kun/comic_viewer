# Swift / libtorrent feasibility probe

This standalone command-line experiment tests a Swift caller using a small C ABI
wrapper around libtorrent's C++ API. It does not change ComicViewer's torrent backend
or Xcode project.

## Run

Requires Xcode command-line tools, Homebrew, and `pkg-config`:

```sh
brew install libtorrent-rasterbar pkgconf
bash experiments/libtorrent/run.sh
```

The script compiles into a unique temporary directory and deletes that directory
on exit. Transfers use a generated 8 MiB file and explicit loopback peers. DHT,
local discovery, UPnP, NAT-PMP, and uTP are disabled; no public tracker is used.
Each wait has a timeout. Failure exits nonzero with an explanation.

## Verified on 2026-10-13

Apple Silicon, macOS 26.3, libtorrent 2.1.2, C++20, and Swift:

- Swift calls C++ through the C bridge and receives JSON progress callbacks.
- A local seeder transfers data to a second session.
- Pausing retains a partial download and stops its verified byte count advancing.
- Resume metadata is written to disk; a fresh session restores saved progress.
- The restored download finishes and matches the generated source byte for byte.

This verifies session restart recovery in one process. It does not yet verify
application relaunch recovery, public trackers, magnet metadata discovery, DHT,
multiple downloads, malformed resume files, or interoperability with other clients.
The synchronous probe must not be called on the app's UI thread.

## Integration sequence

1. Package libtorrent and its dependencies for the app's supported macOS versions
   and architectures. The proof links Homebrew's dylibs, including OpenSSL; those
   absolute paths are not a distributable app dependency. Check bundled library
   paths, signing, dependency licenses, and launch on a machine without Homebrew.
2. Put an opaque engine/session handle behind a C ABI with start, pause, resume,
   remove, snapshot, save checkpoint, and shutdown operations. Run engine operations
   and alert collection away from the main thread; publish UI updates on MainActor.
3. Adapt TorrentManager to that engine while retaining its SwiftUI-facing models.
   Map verified bytes, total bytes, speeds, peers, errors, and download/seeding states.
   Support pausing seeds as well as downloads through the same engine.
4. Persist a manifest and per-torrent resume metadata atomically. Restore paths,
   priorities, paused state, and download/seed jobs on launch. Handle missing files,
   invalid checkpoints, disk errors, and checkpoint saving during shutdown.
5. Test two separate processes and an actual application relaunch, magnet metadata,
   tracker/DHT behavior, multi-file selection, cancellation, removal semantics,
   offline restart, and transfer interoperability before replacing SwiftTorrent
   and the custom seed server.

The bridge and probe are original code. No third-party torrent application's UI or
source code is copied into this experiment.
