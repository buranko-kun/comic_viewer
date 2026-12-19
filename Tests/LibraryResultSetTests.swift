import XCTest
@testable import ComicViewer

final class LibraryResultSetTests: XCTestCase {
    private func comic(_ name: String, progress: ComicProgress? = nil, chapters: Int = 0) -> Comic {
        Comic(url: URL(fileURLWithPath: "/fixture/Library/\(name).cbz"), series: "Fixture",
              isArchive: true, coverURL: nil, pageCount: 0, progress: progress,
              chapterCount: chapters, metaTitle: nil, tooltip: nil)
    }

    func testSeriesGroupingUsesFilteredIssuesAndKeepsTheirSortOrder() throws {
        func issue(_ title: String, _ series: String, remote: Bool = false) -> Comic {
            Comic(url: URL(fileURLWithPath: "/fixture/\(title).cbz"), series: series, isArchive: true,
                  coverURL: nil, pageCount: 0, progress: nil, chapterCount: 0, metaTitle: title,
                  tooltip: nil, remotePages: remote ? [] : nil)
        }
        let input = [issue("Issue 10", "  Café Noir "), issue("Issue 2", "Cafe-Noir"),
                     issue("Alpha", " "), issue("Remote", "Online", remote: true),
                     comic("Finished", progress: ComicProgress(page: 3, count: 3))]
        var request = LocalLibraryResultRequest(libraryRevision: 1, query: "", filter: .unread, sort: .title)
        let flat = try LocalLibraryResultBuilder.build(input, request: request)
        XCTAssertTrue(flat.series.isEmpty)
        request.groupBySeries = true
        let grouped = try LocalLibraryResultBuilder.build(input, request: request)
        XCTAssertNotEqual(flat.request.token, grouped.request.token)
        XCTAssertEqual(grouped.ids, flat.ids)
        XCTAssertEqual(grouped.series.map(\.id), ["alpha", "cafe noir"])
        XCTAssertEqual(grouped.series.last?.issues.map(\.title), ["Issue 2", "Issue 10"])
    }

    func testGridFocusAndBatchSelectionSurviveFiltering() {
        let request = LocalLibraryResultRequest(libraryRevision: 1, query: "", filter: .all, sort: .title)
        let issues = [comic("One"), comic("Two"), comic("Three")]
        let results = LocalLibraryResultSet(request: request, comics: issues)
        var selection = LibraryGridSelection()
        XCTAssertEqual(selection.activate(issues[0]), issues[0])
        XCTAssertFalse(selection.move(keyCode: 49, columns: 2, in: results))
        XCTAssertTrue(selection.move(keyCode: 124, columns: 2, in: results))
        XCTAssertTrue(selection.move(keyCode: 125, columns: 2, in: results))
        XCTAssertEqual(selection.focusedIndex(in: results), 2)
        XCTAssertTrue(selection.move(keyCode: 124, columns: 2, in: results))
        XCTAssertEqual(selection.focusedIndex(in: results), 2)
        selection.setSelecting(true)
        let before = selection.revision
        XCTAssertNil(selection.activate(issues[2]))
        XCTAssertNotEqual(selection.revision, before)
        let filtered = LocalLibraryResultSet(request: request, comics: [issues[0]])
        XCTAssertNil(selection.focusedIndex(in: filtered))
        XCTAssertTrue(selection.ids.contains(issues[2].id))
        XCTAssertNil(selection.activate(issues[2]))
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertNil(selection.activate(issues[0]))
        selection.setSelecting(false)
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertFalse(selection.isSelecting)
    }

    @MainActor
    func testFailedGroupingRestoresFirstFileAndRemovesOnlyEmptyFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("First.cbz")
        let target = root.appendingPathComponent("Second.cbz")
        let folder = root.appendingPathComponent("Group", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: source)
        try Data([2]).write(to: target)
        for keepOtherFile in [false, true] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let other = folder.appendingPathComponent("Other.cbz")
            XCTAssertThrowsError(try LibraryFileActions.group(source, target, inNewFolder: folder) { from, to in
                if from == target {
                    if keepOtherFile { try Data([3]).write(to: other) }
                    throw CocoaError(.fileWriteNoPermission)
                }
                try fm.moveItem(at: from, to: to)
            })
            XCTAssertEqual(try Data(contentsOf: source), Data([1]))
            XCTAssertEqual(try Data(contentsOf: target), Data([2]))
            XCTAssertEqual(fm.fileExists(atPath: folder.path), keepOtherFile)
            if keepOtherFile { XCTAssertEqual(try Data(contentsOf: other), Data([3])) }
        }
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
