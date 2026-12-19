import Foundation

/// File layout and encoding shared by the reader, library, archive editor and sync API.
/// Callers own merge policy and decide whether an unreadable file can be ignored.
struct ComicStateFiles: Sendable {
    let directory: URL

    init(directory: URL = CentralStore.stateDir) {
        self.directory = directory
    }

    func url(for key: String) -> URL {
        directory.appendingPathComponent(CentralStore.sha256(key) + ".json")
    }

    // A bounded set of process-local locks shared by all stores. Nested writes
    // re-enter the same lock. Keep transactions synchronous and confined to one file.
    private static let locks = (0..<64).map { _ in NSRecursiveLock() }

    static func transaction<T>(at url: URL, _ body: () throws -> T) rethrows -> T {
        let lock = locks[url.standardizedFileURL.path.hashValue & 63]
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    static func existing(at url: URL) throws -> ComicState? {
        do { return try read(at: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func read(at url: URL) throws -> ComicState {
        try decode(Data(contentsOf: url))
    }

    static func decode(_ data: Data) throws -> ComicState {
        try JSONDecoder().decode(ComicState.self, from: data)
    }

    static func write(_ state: ComicState, to url: URL) throws {
        try transaction(at: url) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: url, options: .atomic)
        }
    }

    func load(forKey key: String) -> ComicState? {
        try? Self.read(at: url(for: key))
    }

    func save(_ state: ComicState, forKey key: String) throws {
        try Self.write(state, to: url(for: key))
    }

    func lastReadDate(forKey key: String) -> Date? {
        if let state = load(forKey: key) {
            if state.readingQualified == false { return nil }
            if let date = state.lastReadAt { return date }
        }
        return (try? FileManager.default.attributesOfItem(atPath: url(for: key).path))?[.modificationDate] as? Date
    }
}
