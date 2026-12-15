import XCTest

@testable import ComicViewer

final class LibrarySortTests: XCTestCase {
    func testRecentlyAddedOrdersNewestFirstAndMissingDatesLast() {
        let newest = comic("Newest", path: "/library/newest.cbz")
        let older = comic("Older", path: "/library/older.cbz")
        let unknown = comic("Unknown", path: "/library/unknown.cbz")
        let dates = [newest.id: date(300), older.id: date(100)]
        var calls: [String: Int] = [:]

        let sorted = LibraryComicSort.ordered([older, unknown, newest], mode: .recentlyAdded) {
            calls[$0.id, default: 0] += 1
            return dates[$0.id]
        }

        XCTAssertEqual(sorted.map(\.id), [newest.id, older.id, unknown.id])
        XCTAssertEqual(calls, [newest.id: 1, older.id: 1, unknown.id: 1])
    }

    func testRecentlyAddedUsesTitleThenPathForEqualDatesAndIsRepeatable() {
        let beta = comic("Beta", path: "/library/m.cbz")
        let alphaZ = comic("Alpha", path: "/library/z.cbz")
        let alphaA = comic("Alpha", path: "/library/a.cbz")
        let comics = [beta, alphaZ, alphaA]
        let sorted = LibraryComicSort.ordered(comics, mode: .recentlyAdded) { _ in date(200) }

        XCTAssertEqual(sorted.map(\.id), [alphaA.id, alphaZ.id, beta.id])
        XCTAssertEqual(LibraryComicSort.ordered(comics, mode: .recentlyAdded) { _ in date(200) }.map(\.id),
                       sorted.map(\.id))
    }

    func testLastReadHandlesMissingStateAndRefreshesAfterReading() throws {
        let stateDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibrarySortTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDirectory) }

        let firstRead = comic("First", path: "/library/first.cbz")
        let secondRead = comic("Second", path: "/library/second.cbz")
        let neverRead = comic("Never", path: "/library/never.cbz")
        var calls: [String: Int] = [:]
        let resolve: (Comic) -> Date? = { candidate in
            calls[candidate.id, default: 0] += 1
            return CentralStore.lastReadDate(forKey: CentralStore.key(for: candidate.url),
                                             stateDirectory: stateDirectory)
        }

        let missing = LibraryComicSort.ordered([firstRead, neverRead, secondRead],
                                                mode: .lastRead, dateForComic: resolve)
        XCTAssertEqual(missing.map(\.id), [firstRead.id, neverRead.id, secondRead.id])
        XCTAssertNil(CentralStore.lastReadDate(forKey: CentralStore.key(for: neverRead.url),
                                               stateDirectory: stateDirectory))
        XCTAssertEqual(calls, [firstRead.id: 1, secondRead.id: 1, neverRead.id: 1])

        try saveReadDate(date(100), for: firstRead, in: stateDirectory)
        try saveReadDate(date(200), for: secondRead, in: stateDirectory)
        let beforeNextRead = LibraryComicSort.ordered([firstRead, neverRead, secondRead],
                                                      mode: .lastRead, dateForComic: resolve)
        XCTAssertEqual(beforeNextRead.map(\.id), [secondRead.id, firstRead.id, neverRead.id])

        // Simulate the next successful reading-state save. A fresh derivation sees the new date;
        // the sort helper keeps no stale metadata cache between operations.
        try saveReadDate(date(300), for: firstRead, in: stateDirectory)
        let afterNextRead = LibraryComicSort.ordered([firstRead, neverRead, secondRead],
                                                     mode: .lastRead, dateForComic: resolve)
        XCTAssertEqual(afterNextRead.map(\.id), [firstRead.id, secondRead.id, neverRead.id])
        XCTAssertEqual(calls, [firstRead.id: 3, secondRead.id: 3, neverRead.id: 3])
    }

    private func comic(_ title: String, path: String) -> Comic {
        Comic(url: URL(fileURLWithPath: path), series: "Fixture", isArchive: true,
              coverURL: nil, pageCount: 0, progress: nil, chapterCount: 0,
              metaTitle: title, tooltip: nil)
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func saveReadDate(_ date: Date, for comic: Comic, in directory: URL) throws {
        var state = ComicState()
        state.lastReadAt = date
        let file = directory.appendingPathComponent(CentralStore.sha256(CentralStore.key(for: comic.url)) + ".json")
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}
