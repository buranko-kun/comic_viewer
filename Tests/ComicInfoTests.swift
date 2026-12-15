import XCTest

@testable import ComicViewer

final class ComicInfoTests: XCTestCase {
    func testExternalSidecarReplacementUpdatesPreviouslyCachedMetadata() throws {
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        let sidecar = ComicInfo.sidecarURL(forArchive: archive)
        defer { try? FileManager.default.removeItem(at: sidecar) }
        var first = ComicInfo(); first.title = "First"
        try Data(first.xmlString().utf8).write(to: sidecar, options: .atomic)
        XCTAssertEqual(ComicInfo.load(fromArchive: archive)?.title, "First")
        var second = ComicInfo(); second.title = "Other"
        // This bypasses save()/clearCache(), exactly as an external importer does.
        try Data(second.xmlString().utf8).write(to: sidecar, options: .atomic)
        XCTAssertEqual(ComicInfo.load(fromArchive: archive)?.title, "Other")
    }

    func testRemoteMetadataSavesLocallyAndKeepsDifferentHostsSeparate() throws {
        let id = UUID().uuidString
        let first = try XCTUnwrap(URL(string: "https://source-one.example/comic/\(id)/2"))
        let second = try XCTUnwrap(URL(string: "https://source-two.example/comic/\(id)/2"))
        let file = ComicInfo.remoteMetadataURL(for: first)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.isFileURL)
        XCTAssertNotEqual(file, ComicInfo.remoteMetadataURL(for: second))
        var info = ComicInfo()
        info.title = "Online issue"
        info.writer = "Test writer"
        info.comicVineVolumeID = 123
        try info.save(forComic: first, isArchive: false)
        XCTAssertEqual(ComicInfo.load(forComic: first, isArchive: false)?.writer, "Test writer")
        XCTAssertEqual(ComicInfo.load(forComic: first, isArchive: false)?.comicVineVolumeID, 123)
        XCTAssertNil(ComicInfo.load(forComic: second, isArchive: false))
    }

    func testLocalSaveFailureIsThrownAndDoesNotFallBackSilently() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("missing")
        XCTAssertThrowsError(try ComicInfo().save(forComic: missing, isArchive: false))
        XCTAssertFalse(ComicInfo().write(forComic: missing, isArchive: false))
    }

    func testArchiveSidecarStillOverridesEmbeddedMetadata() throws {
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        let sidecar = ComicInfo.sidecarURL(forArchive: archive)
        defer { try? FileManager.default.removeItem(at: sidecar) }
        var info = ComicInfo()
        info.title = "Saved locally"
        try info.save(forComic: archive, isArchive: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertEqual(ComicInfo.load(forComic: archive, isArchive: true)?.title, "Saved locally")
    }

    func testComicVineVolumeIDRoundTripsThroughXML() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicInfoTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var info = ComicInfo()
        info.title = "Spider-Man"
        info.series = "Spider-Man"
        info.year = "2018"
        info.publisher = "Marvel"
        info.comicVineVolumeID = 123456

        XCTAssertTrue(info.write(forComic: dir, isArchive: false))

        let loaded = ComicInfo.load(fromFolder: dir)
        XCTAssertEqual(loaded?.title, "Spider-Man")
        XCTAssertEqual(loaded?.series, "Spider-Man")
        XCTAssertEqual(loaded?.comicVineVolumeID, 123456)
    }

    func testComicInfoJSONRoundTripIncludesComicVineVolumeID() throws {
        var info = ComicInfo()
        info.series = "Batman"
        info.comicVineVolumeID = 98765

        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(ComicInfo.self, from: data)

        XCTAssertEqual(decoded, info)
        XCTAssertEqual(decoded.comicVineVolumeID, 98765)
    }
}
