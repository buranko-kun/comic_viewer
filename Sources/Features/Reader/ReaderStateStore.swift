import Foundation

/// Owns per-comic persistence for the reader: central state files, legacy migration, atomic writes
/// and debounced saves. The reader remains responsible for interpreting page keys and state fields.
@MainActor
final class ReaderStateStore {
    struct LoadResult {
        let state: ComicState?
        let migratedFromLegacy: Bool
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
    func configure(comicKey: String?, legacyStateURLs: [URL]) {
        flush()
        self.comicKey = comicKey
        stateURL = comicKey.map { files.url(for: $0) }
        self.legacyStateURLs = legacyStateURLs
        activity = ReadingActivity()
        let previous = load().state
        lastLocalState = previous
        previousReadAt = previous?.lastReadAt
        if previous?.readingQualified == nil, let stateURL {
            previousReadAt = previousReadAt ?? ((try? FileManager.default.attributesOfItem(atPath: stateURL.path))?[.modificationDate] as? Date)
        }
        previouslyQualified = previous?.readingQualified ?? (previous?.lastPage != nil)

    }

    func load() -> LoadResult {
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

        return LoadResult(state: state, migratedFromLegacy: migrated)
    }

    func scheduleSave(_ state: ComicState) {
        saveTask?.cancel()
        pendingState = state
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, let self else { return }
            self.save(state)
        }
    }

    @discardableResult
    func save(_ input: ComicState) -> SaveResult {
        cancelScheduledSave()
        var state = input
        state.readingQualified = previouslyQualified || qualifiesAsReading
        state.lastReadAt = qualifiesAsReading ? Date() : previousReadAt
        guard let stateURL else { return SaveResult(succeeded: false, removedEmptyState: false) }
        do {
            let removed = try ComicStateFiles.transaction(at: stateURL) {
                let stored = try ComicStateFiles.existing(at: stateURL) ?? load().state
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
            if input.lastPage != lastLocalState?.lastPage || input.lastIndex != lastLocalState?.lastIndex {
                lastLocalState = input
                lastLocalState?.progressVersions = state.progressVersions
            } else {
                lastLocalState?.chapters = input.chapters
                lastLocalState?.chapterNames = input.chapterNames
            }
            pendingState = nil
            ReadingStateRevision.shared.changed()
            if !removed, qualifiesAsReading, let comicKey, !NotionTracker.isTestHost { NotionTracker.shared.capture(key: comicKey, state: state) }
            return SaveResult(succeeded: true, removedEmptyState: removed)
        } catch {
            pendingState = input
            return SaveResult(succeeded: false, removedEmptyState: false)
        }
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
