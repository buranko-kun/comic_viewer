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
    private var activeSeconds: TimeInterval = 0
    private var visitedPages: Set<Int> = []
    private var previousReadAt: Date?
    private var previouslyQualified = false

    func recordActivity(seconds: TimeInterval, page: Int) {
        activeSeconds += max(0, min(seconds, 1))
        visitedPages.insert(page)
    }

    var qualifiesAsReading: Bool {
        activeSeconds >= 30 || (activeSeconds >= 10 && visitedPages.count >= 3)
    }

    /// Flush the previous comic before switching destinations, so rapid navigation is not lost.
    func configure(comicKey: String?, legacyStateURLs: [URL]) {
        flush()
        self.comicKey = comicKey
        stateURL = comicKey.map { files.url(for: $0) }
        self.legacyStateURLs = legacyStateURLs
        activeSeconds = 0
        visitedPages = []
        let previous = load().state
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
        // Reader navigation doesn't own the user's chosen artwork.
        let stored = load().state
        state.customCover = stored?.customCover
        state.progressVersions = stored?.progressVersions
        state.horizontalFormat = stored?.horizontalFormat

        if state.chapters.isEmpty && state.lastPage == nil && state.customCover == nil && state.horizontalFormat == nil {
            do {
                if FileManager.default.fileExists(atPath: stateURL.path) {
                    try FileManager.default.removeItem(at: stateURL)
                }
                pendingState = nil
                ReadingStateRevision.shared.changed()
                return SaveResult(succeeded: true, removedEmptyState: true)
            } catch {
                pendingState = input
                return SaveResult(succeeded: false, removedEmptyState: false)
            }
        }

        do {
            try ComicStateFiles.write(state, to: stateURL)
            pendingState = nil
            ReadingStateRevision.shared.changed()
            if qualifiesAsReading, let comicKey, !NotionTracker.isTestHost { NotionTracker.shared.capture(key: comicKey, state: state) }
            return SaveResult(succeeded: true, removedEmptyState: false)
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

    /// Drop pending progress and restart reading qualification for an explicit reset.
    func resetReading(_ input: ComicState) {
        cancelScheduledSave()
        pendingState = nil
        activeSeconds = 0
        visitedPages = []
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
