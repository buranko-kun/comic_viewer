# Disposable downloads and archive work

Interrupted work is discarded, not resumed. Downloads stream directly into hidden staging files
beside their destination, with URL caching disabled. Cancellation and transfer errors close the
writer and delete the staged file. Only a completed response with a supported signature is renamed
to its final filename. The same-volume rename avoids publishing a half-copied file on an external
download volume.

`TemporaryWorkStore` owns a run directory beneath `NSTemporaryDirectory()/ComicViewer-Work`.
Each process holds an exclusive file lease for its run. Startup cleanup skips locked runs and
deletes abandoned runs, including recorded external staging paths. External paths are recorded
atomically before creation and must use the app's UUID staging namespace. Completed filenames are
never recorded for deletion. Cleanup rejects symlink run folders, foreign-owned runs, and invalid
journals. If an external folder is unavailable or deletion fails, the journal remains for retry on
a later launch. Only app-owned work is considered; arbitrary system download temp files are not
swept.

Reader extractions use the managed run directory and retain the existing four-session eviction
behavior. Bundle extraction and offline page downloads use hidden, journaled staging directories
on their destination volume and publish the final folder after completion. Archive conversion
builds and validates a journaled ZIP, checks the original fingerprint, and atomically replaces the
original with `rename`; there is no intermediate backup-only state. Failed conversion leaves the
original intact.

Normal quit cancels all download jobs without pumping the queue. After a crash or forced quit,
the OS releases the run lease and the next launch removes abandoned work. Cleanup cannot execute
after an application has already been forcibly killed; next-launch deletion covers that case.

## Verification — December 9, 2026

29 focused tests passed: real HTTP progress/cancellation, a truncated response leaving no files,
HTTP/HTML failures, offline page validation/removal, lossless archive conversion and original-file
preservation, hidden bundle publication, shared reader sessions, lease-aware abandoned cleanup,
preserving completed books after staging rename, and rejecting unsafe journal/symlink targets.

One-time migration cleanup removed the previously audited incomplete Adventure Time/GetComics
ZIP and 22 legacy extraction directories while ComicViewer was stopped. The ZIP's signature,
entry name, size and modification date were rechecked; open-file checks excluded live work.
Removed: 3,692,719,451 logical bytes across 23 items, with no in-use skips. Completed library files
and unrelated temporary PDFs were preserved. Legacy untracked system temp files are not subject
to a broad automatic deletion rule.

Local verification artifacts:

- `/tmp/comic-temp-cleanup-tests.log`
- `/tmp/comic-incomplete-audit.json`
- `/tmp/comic-leftovers-deletion-report.json`
