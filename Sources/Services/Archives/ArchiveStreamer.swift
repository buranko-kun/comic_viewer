import Foundation

/// Streams pages out of a comic archive on demand instead of extracting the whole thing up front.
///
/// Opening a comic extracts only a *priority* set (first page, resume point, chapters) so the
/// reader can show something immediately. The remaining pages are filled in small background
/// batches, yielding between batches so an on-demand page request can take priority. Duplicate
/// requests for the same page coalesce, and all archive extraction is serialized through this actor
/// so background work never competes with an interactive extraction in another 7zz process.
///
/// Only ZIP/CBZ-style archives with cheap random access benefit; AppModel falls back to a full
/// extract when the priority set can't be produced (e.g. solid/RAR archives 7zz can't seek into).
actor ArchiveStreamer {
    let archive: URL
    let dir: URL
    private let checked: ArchiveExtractor.CheckedListing?
    private let entryForURL: [URL: String]
    private let backgroundEntries: [String]

    private var backgroundIndex = 0
    private var backgroundTask: Task<Void, Never>?
    private var interactiveTask: Task<Bool, Never>?
    private var interactiveEntry: String?
    private var interactiveGeneration = 0
    private var backgroundGeneration = 0

    private let backgroundBatchSize = 16
    let demandOnly: Bool
    private var stopped = false
    private var extractedOnDemand = 0
    private var backgroundProcessed = 0
    var activity: (busy: Bool, requested: Int, background: Int) {
        (backgroundTask != nil || interactiveTask != nil, extractedOnDemand, backgroundProcessed)
    }

    static func needsDemandLoading(bytes: Int, pages: Int) -> Bool {
        bytes >= 512 * 1024 * 1024 || pages >= 500
    }

    init(archive: URL, dir: URL, pages: [(url: URL, entry: String)],
         checked: ArchiveExtractor.CheckedListing? = nil) {
        self.checked = checked
        self.demandOnly = Self.needsDemandLoading(bytes: ArchiveExtractor.fileSize(archive), pages: pages.count)
        self.archive = archive
        self.dir = dir
        self.entryForURL = Dictionary(
            pages.map { ($0.url, $0.entry) },
            uniquingKeysWith: { a, _ in a }
        )
        self.backgroundEntries = pages.map(\.entry)
    }

    /// Make sure the file backing a page URL exists.
    ///
    /// If background extraction is active, it is stopped and the current batch is allowed to
    /// finish before the interactive extraction starts. Requests for the same entry coalesce.
    /// Different interactive requests are serialized so there is never more than one 7zz process
    /// writing into this archive's temporary directory.
    func ensure(_ url: URL) async -> Bool {
        guard let entry = entryForURL[url], ArchiveExtractor.containedURL(entry, under: dir) == url.standardizedFileURL.resolvingSymlinksInPath() else { return false }

        while true {
            guard !stopped, !Task.isCancelled else { return false }
            if ArchiveExtractor.containedURL(entry, under: dir, requireFile: true) != nil && ArchiveExtractor.fileSize(url) > 0 {
                return true
            }

            if let interactiveTask {
                if interactiveEntry == entry {
                    return await interactiveTask.value
                }

                let generation = interactiveGeneration
                _ = await interactiveTask.value
                if generation == interactiveGeneration {
                    self.interactiveTask = nil
                    self.interactiveEntry = nil
                }
                continue
            }

            if let backgroundTask {
                let generation = backgroundGeneration
                backgroundTask.cancel()
                await backgroundTask.value
                if generation == backgroundGeneration { self.backgroundTask = nil }
                continue
            }

            let task = Task.detached(priority: .userInitiated) { [archive, dir, checked] in
                ArchiveExtractor.extractEntries(archive, [entry], into: dir, checked: checked)
                return ArchiveExtractor.containedURL(entry, under: dir, requireFile: true) != nil && ArchiveExtractor.fileSize(url) > 0
            }

            interactiveGeneration += 1
            let generation = interactiveGeneration
            interactiveEntry = entry
            interactiveTask = task
            let ok = await task.value
            if ok { extractedOnDemand += 1 }
            if generation == interactiveGeneration {
                interactiveTask = nil
                interactiveEntry = nil
            }

            if backgroundIndex < backgroundEntries.count {
                startBackgroundFill()
            }

            ReaderPerformance.event(
                "archive_stream on_demand entry=\(entry) ok=\(ok)"
            )
            return ok
        }
    }

    /// Start filling the temp dir with the archive's remaining pages in small, restartable batches.
    /// Idempotent while a background worker is already active.
    func startBackgroundFill() {
        guard !demandOnly else { return }
        beginFill()
    }

    private func beginFill() {
        guard !stopped, interactiveTask == nil, backgroundTask == nil, backgroundIndex < backgroundEntries.count else { return }

        backgroundGeneration += 1
        let generation = backgroundGeneration
        backgroundTask = Task { [weak self] in
            await self?.runBackgroundFill(generation: generation)
        }
    }

    /// Wait until the current background batch sequence has completed.
    /// The library uses this when it needs a complete page set, such as chapter resolution.
    func finishBackgroundFill() async {
        // A page jump can interrupt a batch. Resume until all batches have
        // finished before the chapter resolver scans the directory.
        while !stopped && !Task.isCancelled {
            if let task = interactiveTask {
                _ = await task.value
                await Task.yield()
            } else if let task = backgroundTask {
                await task.value
                await Task.yield()
            } else if backgroundIndex < backgroundEntries.count {
                beginFill()
            } else { return }
        }
    }

    private func runBackgroundFill(generation: Int) async {
        while backgroundIndex < backgroundEntries.count {
            guard !stopped, !Task.isCancelled else { break }

            let end = min(
                backgroundIndex + backgroundBatchSize,
                backgroundEntries.count
            )
            let batch = Array(backgroundEntries[backgroundIndex..<end])

            let ok = await Task.detached(priority: .utility) { [archive, dir, checked] in
                autoreleasepool {
                    ArchiveExtractor.extractEntries(archive, batch, into: dir, checked: checked)
                }
            }.value
            backgroundIndex = end
            backgroundProcessed += batch.count

            ReaderPerformance.event(
                "archive_stream background_batch=\(batch.count) ok=\(ok)"
            )

            // Give interactive ensure calls a chance to stop us between 7zz invocations.
            await Task.yield()
        }

        if generation == backgroundGeneration { backgroundTask = nil }
    }

    /// Cancel all extraction work owned by this stream.
    ///
    /// Session eviction calls this before deleting the backing directory so no detached task can
    /// continue writing into a temp directory that no longer belongs to a live session.
    func cancel() async {
        stopped = true
        let background = backgroundTask
        let interactive = interactiveTask

        backgroundGeneration += 1
        interactiveGeneration += 1
        backgroundTask?.cancel()
        interactiveTask?.cancel()
        backgroundTask = nil
        interactiveTask = nil
        interactiveEntry = nil

        // ArchiveExtractor uses synchronous 7zz calls and may not observe task cancellation while
        // inside a process. Wait for every task so the backing directory is safe to delete.
        if let background {
            await background.value
        }
        if let interactive {
            _ = await interactive.value
        }
    }
}
