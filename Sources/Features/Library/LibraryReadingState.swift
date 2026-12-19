import Foundation

/// Per-comic progress and chapter persistence. The live library and reader share
/// the same state URLs. Tests can use a separate directory without changing defaults.
struct LibraryReadingState: Sendable {
    private let directory: URL?

    init(directory: URL? = nil) {
        self.directory = directory
    }

    func url(for key: String) -> URL {
        guard let directory else { return CentralStore.stateURL(for: key) }
        return directory.appendingPathComponent(CentralStore.sha256(key) + ".json")
    }

    func load(forKey key: String) -> ComicState? {
        guard directory != nil else { return CentralStore.loadState(forKey: key) }
        guard let data = try? Data(contentsOf: url(for: key)) else { return nil }
        return try? JSONDecoder().decode(ComicState.self, from: data)
    }

    func lastReadDate(forKey key: String) -> Date? {
        guard let directory else { return CentralStore.lastReadDate(forKey: key) }
        return CentralStore.lastReadDate(forKey: key, stateDirectory: directory)
    }

    func save(_ state: ComicState, forKey key: String) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(state).write(to: url(for: key), options: .atomic)
    }

    func reset(_ key: String, removingChapters: Bool) throws {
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
