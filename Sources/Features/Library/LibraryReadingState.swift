import Foundation

/// Per-comic progress and chapter persistence. The live library and reader share
/// the same state URLs. Tests can use a separate directory without changing defaults.
struct LibraryReadingState: Sendable {
    private let files: ComicStateFiles

    init(directory: URL? = nil) {
        files = ComicStateFiles(directory: directory ?? CentralStore.stateDir)
    }

    func url(for key: String) -> URL { files.url(for: key) }
    func load(forKey key: String) -> ComicState? { files.load(forKey: key) }
    func lastReadDate(forKey key: String) -> Date? { files.lastReadDate(forKey: key) }
    func save(_ state: ComicState, forKey key: String) throws { try files.save(state, forKey: key) }

    func reset(_ key: String, removingChapters: Bool) throws {
        try ComicStateFiles.transaction(at: url(for: key)) {
            guard var state = load(forKey: key) else { return }
            if removingChapters && state.horizontalFormat == nil {
                try FileManager.default.removeItem(at: url(for: key))
                return
            }
            if removingChapters {
                state.chapters = []
                state.chapterNames = [:]
            }
            state.lastPage = nil
            state.lastIndex = nil
            state.pageCount = nil
            state.lastReadAt = nil
            state.readingQualified = false
            try save(state, forKey: key)
        }
    }
}
