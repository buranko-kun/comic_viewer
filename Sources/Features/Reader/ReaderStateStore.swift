import Foundation
import os

/// Owns per-comic persistence for the reader: central state files, legacy migration, atomic writes
/// and debounced saves. The reader remains responsible for interpreting page keys and state fields.
@MainActor
final class ReaderStateStore {
    struct LoadResult: Sendable {
        let state: ComicState?
        let migratedFromLegacy: Bool
        var modified: Date? = nil
    }

    struct SaveResult {
        let succeeded: Bool
        let removedEmptyState: Bool
    }

    private let files: ComicStateFiles

    init(files: ComicStateFiles = ComicStateFiles()) {
        self.files = files
    }

    private var comicKey: String?
    private var stateURL: URL?
    private var legacyStateURLs: [URL] = []
    private var saveTask: Task<Void, Never>?
    private var pendingState: ComicState?
    private var activity = ReadingActivity()
    private var lastLocalState: ComicState?
    private var previousReadAt: Date?
    private var previouslyQualified = false

    func recordActivity(seconds: TimeInterval, page: Int) {
        activity.record(seconds: seconds, page: page)
    }

    var qualifiesAsReading: Bool {
        activity.qualifies
    }

    /// Flush the previous comic before switching destinations, so rapid navigation is not lost.
    @discardableResult
    func configure(comicKey: String?, legacyStateURLs: [URL], prepared: LoadResult? = nil) -> LoadResult {
        flush()
        self.comicKey = comicKey
        stateURL = comicKey.map { files.url(for: $0) }
        self.legacyStateURLs = legacyStateURLs
        activity = ReadingActivity()
        let loaded = prepared ?? load()
        let previous = loaded.state
        lastLocalState = previous
        previousReadAt = previous?.lastReadAt
        if previous?.readingQualified == nil { previousReadAt = previousReadAt ?? loaded.modified }
        previouslyQualified = previous?.readingQualified ?? (previous?.lastPage != nil)
        return loaded
    }

    func load() -> LoadResult {
        Self.read(stateURL, legacyStateURLs)
    }

    nonisolated static func read(_ stateURL: URL?, _ legacyStateURLs: [URL]) -> LoadResult {
        guard let stateURL else {
            return LoadResult(state: nil, migratedFromLegacy: false)
        }

        var data = try? Data(contentsOf: stateURL)
        var migrated = false

        if data == nil {
            for legacy in legacyStateURLs {
                if let legacyData = try? Data(contentsOf: legacy) {
                    data = legacyData
                    migrated = true
                    break
                }
            }
        }

        guard let data,
              let state = try? ComicStateFiles.decode(data)
        else {
            return LoadResult(state: nil, migratedFromLegacy: false)
        }

        var result = LoadResult(state: state, migratedFromLegacy: migrated)
        if state.readingQualified == nil && state.lastReadAt == nil {
            result.modified = (try? FileManager.default.attributesOfItem(atPath: stateURL.path))?[.modificationDate] as? Date
        }
        return result
    }

    func scheduleSave(_ state: ComicState) {
        saveTask?.cancel()
        revision &+= 1
        pendingState = state
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, let self else { return }
            if let prior = self.writing {
                await withCheckedContinuation { continuation in
                    prior.done.notify(queue: .main) { continuation.resume() }
                }
                guard !Task.isCancelled else { return }
                self.finishWrite()
            }
            guard let write = self.snapshot(state) else { return }
            let job = WriteJob(write, revision: self.revision)
            self.writing = job
            DispatchQueue.global(qos: .utility).async {
                let result = job.write.commit()
                job.result.withLock { $0 = result }
                job.done.leave()
                Task { @MainActor [weak self] in
                    guard let self, self.writing === job else { return }
                    self.finishWrite()
                }
            }
        }
    }

    private typealias Outcome = (state: ComicState, removed: Bool)
    private final class WriteJob: Sendable {
        let result = OSAllocatedUnfairLock<Outcome?>(initialState: nil)
        let done = DispatchGroup()
        let write: Write
        let revision: Int
        init(_ write: Write, revision: Int) {
            self.write = write
            self.revision = revision
            done.enter()
        }
    }
    private var writing: WriteJob?
    private var revision = 0

    // Explicit flush/reset/relocation must observe the previous transaction before
    // changing the destination. The worker never waits for the main actor.
    private func finishWrite() {
        guard let job = writing else { return }
        job.done.wait()
        writing = nil
        if let outcome = job.result.withLock({ $0 }) {
            _ = didSave(job.write.input, outcome, revision: job.revision, qualified: job.write.qualifiesAsReading)
        }
    }

    private struct Write: Sendable {
        let input: ComicState
        let stateURL: URL
        let legacy: [URL]
        let lastLocalState: ComicState?
        let previouslyQualified: Bool
        let qualifiesAsReading: Bool
        let previousReadAt: Date?

        func commit() -> Outcome? {
            var state = input
            state.readingQualified = previouslyQualified || qualifiesAsReading
            state.lastReadAt = qualifiesAsReading ? Date() : previousReadAt
            do {
                let removed = try ComicStateFiles.transaction(at: stateURL) {
                    let stored = try ComicStateFiles.existing(at: stateURL) ?? ReaderStateStore.read(stateURL, legacy).state
                    state.customCover = stored?.customCover
                    state.progressVersions = stored?.progressVersions
                    state.horizontalFormat = stored?.horizontalFormat
                    if input.lastPage != nil, stored?.readingQualified == true, !qualifiesAsReading {
                        state.readingQualified = true
                        state.lastReadAt = stored?.lastReadAt ?? state.lastReadAt
                    }
                    // A metadata-only desktop save must not undo newer phone progress.
                    if let stored, input.lastPage != nil,
                       stored.progressVersions != lastLocalState?.progressVersions,
                       input.lastPage == lastLocalState?.lastPage, input.lastIndex == lastLocalState?.lastIndex {
                        state.lastPage = stored.lastPage
                        state.lastIndex = stored.lastIndex
                        state.pageCount = stored.pageCount
                        state.lastReadAt = stored.lastReadAt
                        state.readingQualified = stored.readingQualified
                    }
                    if let stored, input.lastPage != nil, input.chapters == lastLocalState?.chapters,
                       input.chapterNames == lastLocalState?.chapterNames {
                        state.chapters = stored.chapters
                        state.chapterNames = stored.chapterNames
                    }
                    if state.chapters.isEmpty && state.lastPage == nil && state.customCover == nil && state.horizontalFormat == nil {
                        if FileManager.default.fileExists(atPath: stateURL.path) {
                            try FileManager.default.removeItem(at: stateURL)
                        }
                        return true
                    }
                    try ComicStateFiles.write(state, to: stateURL)
                    return false
                }
                return (state, removed)
            } catch { return nil }
        }
    }

    private func snapshot(_ state: ComicState) -> Write? {
        guard let stateURL else { return nil }
        return Write(input: state, stateURL: stateURL, legacy: legacyStateURLs,
                     lastLocalState: lastLocalState, previouslyQualified: previouslyQualified,
                     qualifiesAsReading: qualifiesAsReading, previousReadAt: previousReadAt)
    }

    @discardableResult
    func save(_ input: ComicState) -> SaveResult {
        cancelScheduledSave()
        guard let write = snapshot(input), let outcome = write.commit() else {
            pendingState = input
            return SaveResult(succeeded: false, removedEmptyState: false)
        }
        return didSave(input, outcome, revision: revision, qualified: write.qualifiesAsReading)
    }

    private func didSave(_ input: ComicState, _ outcome: Outcome, revision: Int, qualified: Bool) -> SaveResult {
        let (state, removed) = outcome
        if input.lastPage != lastLocalState?.lastPage || input.lastIndex != lastLocalState?.lastIndex {
            lastLocalState = input
            lastLocalState?.progressVersions = state.progressVersions
        } else {
            lastLocalState?.chapters = input.chapters
            lastLocalState?.chapterNames = input.chapterNames
        }
        if revision == self.revision { pendingState = nil }
        ReadingStateRevision.shared.changed()
        #if ENABLE_NOTION
        if !removed, qualified, let comicKey, !AppRuntime.isTestHost { NotionTracker.shared.capture(key: comicKey, state: state) }
        #endif
        return SaveResult(succeeded: true, removedEmptyState: removed)
    }

    func relocateDestination(to key: String) {
        cancelScheduledSave()
        pendingState = nil
        comicKey = key
        stateURL = files.url(for: key)
        legacyStateURLs = []
        lastLocalState = load().state
    }

    func removeLegacyStateFiles() {
        for legacy in legacyStateURLs {
            try? FileManager.default.removeItem(at: legacy)
        }
    }

    func flush() {
        cancelScheduledSave()
        if let pendingState { save(pendingState) }
    }

    func cancel() { flush() }

    func close() {
        flush()
        // A failed save still needs its destination and merge context for a retry.
        guard pendingState == nil else { return }
        comicKey = nil
        stateURL = nil
        legacyStateURLs = []
        activity = ReadingActivity()
        lastLocalState = nil
        previousReadAt = nil
        previouslyQualified = false
    }

    /// Drop pending progress and restart reading qualification for an explicit reset.
    func resetReading(_ input: ComicState) {
        cancelScheduledSave()
        pendingState = nil
        activity = ReadingActivity()
        previousReadAt = nil
        previouslyQualified = false
        var state = input
        state.lastPage = nil
        state.lastIndex = nil
        state.pageCount = nil
        state.lastReadAt = nil
        state.readingQualified = false
        let result = save(state)
        if result.succeeded { removeLegacyStateFiles() }
    }

    private func cancelScheduledSave() {
        saveTask?.cancel()
        saveTask = nil
        finishWrite()
    }
}

/// Invalidates prepared library data after a successful save, without rebuilding hidden views.
@MainActor
@Observable
final class ReadingStateRevision {
    static let shared = ReadingStateRevision()
    private(set) var value = 0
    func changed() { value &+= 1 }
}
