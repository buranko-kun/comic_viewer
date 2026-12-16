import XCTest
@testable import ComicViewer

final class LibraryResultSetTests: XCTestCase {
    private func comic(_ name: String, progress: ComicProgress? = nil, chapters: Int = 0) -> Comic {
        Comic(url: URL(fileURLWithPath: "/fixture/Library/\(name).cbz"), series: "Fixture",
              isArchive: true, coverURL: nil, pageCount: 0, progress: progress,
              chapterCount: chapters, metaTitle: nil, tooltip: nil)
    }

    func testResultSetFiltersSortsAndPublishesConsistentIDsIndexAndCount() throws {
        let comics = [comic("Thor 2", progress: ComicProgress(page: 2, count: 20)),
                      comic("Thor 10", progress: ComicProgress(page: 20, count: 20)),
                      comic("Other", chapters: 2)]
        let request = LocalLibraryResultRequest(libraryRevision: 7, query: "thor", filter: .inProgress, sort: .title)

        let results = try LocalLibraryResultBuilder.build(comics, request: request)

        XCTAssertEqual(results.comics.map(\.title), ["Thor 2"])
        XCTAssertEqual(results.ids, results.comics.map(\.id))
        XCTAssertEqual(results.count, results.ids.count)
        XCTAssertEqual(Set(results.byID.keys), Set(results.ids))
        XCTAssertEqual(results.byID[results.ids[0]]?.title, "Thor 2")
        XCTAssertEqual(results.indexByID[results.ids[0]], 0)
        XCTAssertEqual(results.request, request)
    }

    func testAvailabilityFilterDistinguishesExistingAndMissingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let availableURL = root.appendingPathComponent("Available.cbz")
        try Data("comic".utf8).write(to: availableURL)
        let available = Comic(url: availableURL, series: "Fixture", isArchive: true, coverURL: nil,
                              pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        let missingURL = root.appendingPathComponent("Missing.cbz")
        let missing = Comic(url: missingURL, series: "Fixture", isArchive: true, coverURL: nil,
                            pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)

        let availableResults = try LocalLibraryResultBuilder.build([available, missing], request: .init(
            libraryRevision: 1, query: "", filter: .available, sort: .title))
        let missingResults = try LocalLibraryResultBuilder.build([available, missing], request: .init(
            libraryRevision: 1, query: "", filter: .missing, sort: .title))

        XCTAssertEqual(availableResults.comics.map(\.id), [available.id])
        XCTAssertEqual(missingResults.comics.map(\.id), [missing.id])
    }

    func testRequestSeparatesQueryAndLibraryRevisionsAndCancelledBuildStopsEarly() async throws {
        let first = LocalLibraryResultRequest(libraryRevision: 1, query: "thor", filter: .all, sort: .title)
        let changedLibrary = LocalLibraryResultRequest(libraryRevision: 2, query: "thor", filter: .all, sort: .title)
        let changedQuery = LocalLibraryResultRequest(libraryRevision: 1, query: "hulk", filter: .all, sort: .title)
        XCTAssertNotEqual(first, changedLibrary)
        XCTAssertNotEqual(first, changedQuery)

        let comics = (0..<10_000).map { comic("Issue \($0)") }
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LocalLibraryResultBuilder.build(comics, request: first)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled result derivation should stop")
        } catch is CancellationError { }
    }
}
