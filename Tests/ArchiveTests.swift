import XCTest
import CoreGraphics
import ImageIO
@testable import ComicViewer

@MainActor
final class ReaderArchiveEditorTests: XCTestCase {
    private let original = URL(fileURLWithPath: "/fixture/Book.cbr")
    private let output = URL(fileURLWithPath: "/fixture/Book.cbz")
    private let pages = ["cover", "keep", "next"].map { URL(fileURLWithPath: "/fixture/" + $0) }
    private enum Failure: Error { case trim, save }
    private var events: [String] = []
    private var saved: ComicState?
    private var opened: URL?
    private var position: Int?

    private func editor(paths: [String] = ["cover", "keep"], cover: Bool = true,
                        failure: Failure? = nil) -> ReaderArchiveEditor {
        ReaderArchiveEditor(
            paths: { pages, archive in
                self.events.append("map")
                XCTAssertEqual(pages, Array(self.pages.prefix(2)))
                XCTAssertEqual(archive, self.original)
                return paths
            },
            preserveCover: { _ in self.events.append("cover"); return cover },
            closeSession: { _ in
                self.events.append("close")
                return ComicState(chapters: ["cover", "keep"], chapterNames: ["cover": "A", "keep": "B"],
                                  manualRotate: true)
            },
            trim: { _, removed in
                self.events.append("trim")
                XCTAssertEqual(removed, Set(["cover"]))
                if failure == .trim { throw Failure.trim }
                return .init(archiveURL: self.output, retainedOriginalURL: nil,
                             removedPageCount: 1, remainingPageCount: 2)
            },
            copyCover: { from, to in
                self.events.append("copy")
                XCTAssertEqual(from, self.original)
                XCTAssertEqual(to, self.output)
            },
            save: { state, key in
                self.events.append("save")
                XCTAssertEqual(key, self.output.path)
                if failure == .save { throw Failure.save }
                self.saved = state
            },
            rescan: { self.events.append("scan") },
            open: { url, index in
                self.events.append("open")
                self.opened = url
                self.position = index
            })
    }

    private func request() throws -> ReaderArchiveEditor.Request {
        try XCTUnwrap(.init(key: original.path, index: 1, pages: pages))
    }

    func testPreparationFailuresLeaveSessionOpen() async throws {
        XCTAssertNil(ReaderArchiveEditor.Request(key: original.path, index: 0, pages: pages))
        XCTAssertNil(ReaderArchiveEditor.Request(key: original.path, index: pages.count, pages: pages))
        XCTAssertNil(ReaderArchiveEditor.Request(key: "/fixture/file.pdf", index: 1, pages: pages))
        for service in [editor(paths: []), editor(paths: ["keep", "keep"]), editor(cover: false)] {
            do {
                _ = try await service.deletePrevious(request())
                XCTFail("Invalid preparation should stop before closing the session")
            } catch is ReaderArchiveEditor.PreparationError { }
        }
        XCTAssertEqual(events, ["map", "map", "map", "cover"])
    }

    func testVerifiedOutputRetainsChaptersAndResumeState() async throws {
        let completion = try await editor().deletePrevious(request())
        XCTAssertNil(completion.stateWarning)
        XCTAssertEqual(events, ["map", "cover", "close", "trim", "copy", "save", "scan", "open"])
        let state = try XCTUnwrap(saved)
        XCTAssertEqual(state.chapters, ["keep"])
        XCTAssertEqual(state.chapterNames, ["keep": "B"])
        XCTAssertEqual(state.lastPage, "keep")
        XCTAssertEqual(state.lastIndex, 0)
        XCTAssertEqual(state.pageCount, 2)
        XCTAssertEqual(state.path, output.path)
        XCTAssertEqual(state.manualRotate, true)
        XCTAssertEqual(opened, output)
        XCTAssertEqual(position, 0)
    }

    func testTrimFailureRestoresOriginalPosition() async throws {
        do {
            _ = try await editor(failure: .trim).deletePrevious(request())
            XCTFail("Trim error must reach the reader")
        } catch Failure.trim { }
        XCTAssertEqual(events, ["map", "cover", "close", "trim", "open"])
        XCTAssertEqual(opened, original)
        XCTAssertEqual(position, 1)
    }

    func testSaveFailureStillOpensVerifiedOutput() async throws {
        let completion = try await editor(failure: .save).deletePrevious(request())
        XCTAssertNotNil(completion.stateWarning)
        XCTAssertEqual(opened, output)
        XCTAssertEqual(position, 0)
        XCTAssertEqual(events.suffix(2), ["scan", "open"])
    }
}

final class TemporaryWorkStoreTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("TemporaryWorkTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testCleanupDeletesAbandonedWorkButSkipsLiveLeaseAndCompletedBooks() throws {
        let root = directory.appendingPathComponent("work")
        let library = directory.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let completed = library.appendingPathComponent("Finished.cbz")
        try Data("finished book".utf8).write(to: completed)
        var owner: TemporaryWorkStore? = TemporaryWorkStore(root: root)
        let extraction = try owner!.makeURL(directory: true)
        try Data("page".utf8).write(to: extraction.appendingPathComponent("001.jpg"))
        let partial = try owner!.makeURL(beside: library, extension: "part")
        try Data("incomplete".utf8).write(to: partial)
        let bundle = try owner!.makeURL(beside: library, directory: true)
        try Data("partial extraction".utf8).write(to: bundle.appendingPathComponent("book.cbz"))
        let cleaner = TemporaryWorkStore(root: root)
        XCTAssertEqual(cleaner.removeAbandoned(), 0, "A different live app instance owns these files")
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        owner = nil // Simulate process termination: the OS lease is released; work is abandoned.
        XCTAssertEqual(cleaner.removeAbandoned(), 1)
        for url in [partial, extraction, bundle] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: completed), Data("finished book".utf8))
        XCTAssertEqual(cleaner.removeAbandoned(), 0, "Repeated startup cleanup is safe")
    }

    func testCompletedStagingRenameIsPreservedByLaterCleanup() throws {
        let root = directory.appendingPathComponent("work")
        var owner: TemporaryWorkStore? = TemporaryWorkStore(root: root)
        let stage = try owner!.makeURL(beside: directory, extension: "part")
        try Data("complete".utf8).write(to: stage)
        let final = directory.appendingPathComponent("Book.cbz")
        try FileManager.default.moveItem(at: stage, to: final)
        owner = nil
        XCTAssertEqual(TemporaryWorkStore(root: root).removeAbandoned(), 1)
        XCTAssertEqual(try Data(contentsOf: final), Data("complete".utf8))
    }

    func testCleanupRejectsJournalPointingAtFinishedBookAndDoesNotFollowSessionSymlink() throws {
        let root = directory.appendingPathComponent("work")
        var owner: TemporaryWorkStore? = TemporaryWorkStore(root: root)
        let temp = try owner!.makeURL()
        let session = temp.deletingLastPathComponent()
        let finished = directory.appendingPathComponent("Book.cbz")
        try Data("keep".utf8).write(to: finished)
        try JSONEncoder().encode([finished]).write(to: session.appendingPathComponent("external.json"))
        owner = nil
        XCTAssertEqual(TemporaryWorkStore(root: root).removeAbandoned(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(UUID().uuidString), withDestinationURL: directory)
        XCTAssertEqual(TemporaryWorkStore(root: root).removeAbandoned(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
    }
}

/// Safety net for the archive layer — the code that streams pages out of comics and, crucially,
/// **rewrites comic files on disk** (`normalizeToZip`). These tests build throwaway archives in a
/// temp dir (never touching a real library) and assert the lossless / on-demand guarantees hold.
///
/// The archive tools (`7zz`/`unar`) are required; tests skip cleanly on a machine without them.
final class ArchiveTests: XCTestCase {
    func testLinkedArchiveIsRejectedBeforeExtraction() throws {
        let source = tmp.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let external = tmp.appendingPathComponent("external.jpg")
        try Data([1, 2, 3]).write(to: external)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("page.jpg"), withDestinationURL: external)
        let archive = tmp.appendingPathComponent("linked.cbz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-y", archive.path, "page.jpg"]
        process.currentDirectoryURL = source
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertNil(ArchiveExtractor.list(archive))
        XCTAssertNil(ArchiveExtractor.extract(archive))
        XCTAssertEqual(try Data(contentsOf: external), Data([1, 2, 3]))
    }

    func testMemberContainmentRejectsTraversalAndFilesystemLinks() throws {
        for entry in ["../page.jpg", "/page.jpg", "chapter/../../page.jpg", "C:\\page.jpg", "chapter\\page.jpg"] {
            XCTAssertFalse(ArchiveExtractor.safeEntry(entry))
        }
        let root = tmp.appendingPathComponent("contained")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let outside = tmp.appendingPathComponent("outside.jpg")
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.jpg"), withDestinationURL: outside)
        XCTAssertNil(ArchiveExtractor.containedURL("link.jpg", under: root, requireFile: true))
        XCTAssertNil(ArchiveExtractor.containedURL("../outside.jpg", under: root))
        XCTAssertNotNil(ArchiveExtractor.containedURL("chapter/01.jpg", under: root))
        try FileManager.default.linkItem(at: outside, to: root.appendingPathComponent("hard.jpg"))
        XCTAssertNil(ArchiveExtractor.containedURL("hard.jpg", under: root, requireFile: true))
        XCTAssertTrue(FileScanner.scanRecursive(root).isEmpty)
    }

    private var tmp: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(ArchiveExtractor.sevenz == nil, "7zz not available on this machine")
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
    }

    func testAutoConversionBaselinesExistingLibraryAndRemembersNewFilesAcrossLaunches() throws {
        let suite = "AutoZipTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existing = tmp.appendingPathComponent("existing.cbr")
        let added = tmp.appendingPathComponent("new.cbr")
        XCTAssertTrue(AutoZipDiscovery.newArchives([existing], defaults: defaults).isEmpty)
        let relaunched = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(AutoZipDiscovery.newArchives([existing, added], defaults: relaunched), [added])
        XCTAssertTrue(AutoZipDiscovery.newArchives([existing, added], defaults: defaults).isEmpty,
                      "A conversion rescan must not enqueue the same comic again")
    }

    func testAutoConversionDoesNotCatchUpFilesDiscoveredWhileDisabled() throws {
        let suite = "AutoZipTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = tmp.appendingPathComponent("added-while-off.cbr")
        _ = AutoZipDiscovery.newArchives([], defaults: defaults)
        // Discovery is recorded while off; its returned candidates are simply not queued.
        _ = AutoZipDiscovery.newArchives([url], defaults: defaults)
        XCTAssertTrue(AutoZipDiscovery.newArchives([url], defaults: defaults).isEmpty)
        _ = AutoZipDiscovery.newArchives([], defaults: defaults)
        XCTAssertEqual(AutoZipDiscovery.newArchives([url], defaults: defaults), [url],
                       "Removing and readding a comic makes it a new addition")
    }

    func testServerArchiveReplacementAndConcurrentNestedPages() async throws {
        let source = tmp.appendingPathComponent("server-source")
        _ = try writePages(source, names: ["001.jpg"])
        let archive = tmp.appendingPathComponent("server.cbz")
        makeArchive(from: source, out: archive, type: "zip")
        let index = PageIndex()
        XCTAssertEqual(index.pageCount(forComicPath: archive.path, isArchive: true), 1)
        let first = try XCTUnwrap(index.pageFile(forComicPath: archive.path, isArchive: true, index: 0))
        try FileManager.default.removeItem(at: archive)
        let a = source.appendingPathComponent("a")
        let b = source.appendingPathComponent("b")
        _ = try writePages(a, names: ["same.jpg"])
        _ = try writePages(b, names: ["same.jpg"])
        try Data("second nested page".utf8).write(to: b.appendingPathComponent("same.jpg"))
        makeArchive(from: source, out: archive, type: "zip")
        XCTAssertEqual(index.pageCount(forComicPath: archive.path, isArchive: true), 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        let path = archive.path
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<12 {
                group.addTask {
                    let page = n % 3
                    let data = index.withPageFile(forComicPath: path, isArchive: true, index: page) { try? Data(contentsOf: $0) }
                    XCTAssertNotNil(data)
                    if page == 2 { XCTAssertEqual(data, Data("second nested page".utf8)) }
                }
            }
        }
        let alive = index.withPageFile(forComicPath: path, isArchive: true, index: 2) { file -> Bool? in
            index.clear()
            return FileManager.default.fileExists(atPath: file.path)
        }
        XCTAssertEqual(alive, true, "Clearing the cache must not remove an active request's generation")
        XCTAssertEqual(index.pageCount(forComicPath: path, isArchive: true), 3)
    }

    func testServerNeverPublishesFailedExtractionOutput() throws {
        let source = tmp.appendingPathComponent("broken-server-source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let marker = Data("UNIQUE-STORED-PAGE-CONTENT-FOR-CRC-FAILURE".utf8)
        try marker.write(to: source.appendingPathComponent("001.jpg"))
        let archive = tmp.appendingPathComponent("broken-server.cbz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = source
        process.arguments = ["-0", "-q", archive.path, "001.jpg"]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        var bytes = try Data(contentsOf: archive)
        let content = try XCTUnwrap(bytes.range(of: marker))
        bytes[content.lowerBound] ^= 0xff
        try bytes.write(to: archive)
        XCTAssertNotNil(ArchiveExtractor.list(archive), "Directory remains readable despite a corrupt page")
        let index = PageIndex()
        XCTAssertEqual(index.pageCount(forComicPath: archive.path, isArchive: true), 1)
        for _ in 0..<2 {
            XCTAssertNil(index.pageFile(forComicPath: archive.path, isArchive: true, index: 0))
            XCTAssertTrue(index.allPageFiles(forComicPath: archive.path, isArchive: true).isEmpty)
        }
    }

    func testOPDSRebuildsChangedFolderAndRetainsLeasedPackage() throws {
        let source = tmp.appendingPathComponent("opds-source")
        _ = try writePages(source, names: ["001.jpg"])
        let builder = CBZBuilder()
        let original = try XCTUnwrap(builder.cbz(forComicPath: source.path, isArchive: false))
        let bytes = try Data(contentsOf: original.url)
        try Data("replacement page, different bytes".utf8).write(to: source.appendingPathComponent("001.jpg"))
        let changed = try XCTUnwrap(builder.cbz(forComicPath: source.path, isArchive: false))
        XCTAssertNotEqual(original.url, changed.url)
        XCTAssertNotEqual(try Data(contentsOf: changed.url), bytes)
        builder.clear()
        XCTAssertEqual(try Data(contentsOf: original.url), bytes, "Active download retains its package after cache clear")
        XCTAssertTrue(FileManager.default.fileExists(atPath: changed.url.path))
    }

    func testTrimAtomicallyReplacesCBZAndRejectsConcurrentSourceChange() async throws {
        let source = tmp.appendingPathComponent("trim-source")
        _ = try writePages(source, names: ["001.jpg", "002.jpg", "003.jpg"])
        let archive = tmp.appendingPathComponent("trim.cbz")
        makeArchive(from: source, out: archive, type: "zip")
        let original = try Data(contentsOf: archive)
        do {
            _ = try await ArchiveChapterEditor.trim(archive: archive, removing: ["001.jpg"]) {
                throw CocoaError(.userCancelled)
            }
            XCTFail("Interrupted commit should throw")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: archive), original)
        let changed = Data("another writer's replacement".utf8)
        do {
            _ = try await ArchiveChapterEditor.trim(archive: archive, removing: ["001.jpg"]) {
                try changed.write(to: archive, options: .atomic)
            }
            XCTFail("Concurrent changes must not be overwritten")
        } catch ArchiveChapterEditor.EditError.sourceChanged { }
        XCTAssertEqual(try Data(contentsOf: archive), changed)
        try original.write(to: archive, options: .atomic)
        let result = try await ArchiveChapterEditor.trim(archive: archive, removing: ["001.jpg"])
        XCTAssertEqual(result.archiveURL, archive)
        XCTAssertNil(result.retainedOriginalURL)
        XCTAssertEqual(Set(try XCTUnwrap(ArchiveExtractor.list(archive)).entries), ["002.jpg", "003.jpg"])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tmp.path)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix(".ComicViewer-work-") || $0.hasSuffix(".backup") })
    }

    func testTrimCBRPublishesVerifiedSiblingBeforeRemovingSource() async throws {
        let source = tmp.appendingPathComponent("cbr-trim-source")
        _ = try writePages(source, names: ["001.jpg", "002.jpg"])
        let archive = tmp.appendingPathComponent("trim.cbr")
        makeArchive(from: source, out: archive, type: "7z")
        let result = try await ArchiveChapterEditor.trim(archive: archive, removing: ["001.jpg"])
        XCTAssertNotEqual(result.archiveURL, archive)
        XCTAssertEqual(result.archiveURL.pathExtension, "cbz")
        XCTAssertEqual(try XCTUnwrap(ArchiveExtractor.list(result.archiveURL)).entries, ["002.jpg"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertEqual(result.remainingPageCount, 1)
    }

    // MARK: - normalizeToZip (destructive — the most important to cover)

    func testBundleExtractionPublishesCompleteDirectoryAndDiscardsFailedStaging() throws {
        let src = tmp.appendingPathComponent("bundle-src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let bytes = Data("nested complete comic".utf8)
        try bytes.write(to: src.appendingPathComponent("Book.cbz"))
        let archive = tmp.appendingPathComponent("bundle.zip")
        makeArchive(from: src, out: archive, type: "zip")
        let folder = try XCTUnwrap(ArchiveExtractor.extractInto(archive, preferred: tmp.appendingPathComponent("Published")))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Book.cbz")), bytes)
        let broken = tmp.appendingPathComponent("broken.zip")
        try Data("incomplete archive".utf8).write(to: broken)
        let failed = tmp.appendingPathComponent("Failed")
        XCTAssertNil(ArchiveExtractor.extractInto(broken, preferred: failed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: tmp.path).contains { $0.hasPrefix(".ComicViewer-work-") })
        XCTAssertEqual(try Data(contentsOf: broken), Data("incomplete archive".utf8))
    }

    func testNormalizeConvertsNonZipToZipLosslessly() throws {
        let src = tmp.appendingPathComponent("src")
        let names = ["001.jpg", "002.jpg", "003.jpg"]
        let original = try writePages(src, names: names)
        try "<ComicInfo/>".write(to: src.appendingPathComponent("ComicInfo.xml"),
                                 atomically: true, encoding: .utf8)
        // A .cbz whose *contents* are 7z (like the RAR-in-.cbz files in the wild). 7z is used
        // because `7zz` can create it; the conversion path (any non-zip → zip) is identical.
        let archive = tmp.appendingPathComponent("comic.cbz")
        makeArchive(from: src, out: archive, type: "7z")
        XCTAssertEqual(ArchiveExtractor.list(archive)?.type.lowercased(), "7z")

        XCTAssertTrue(ArchiveExtractor.normalizeToZip(archive))

        let listing = try XCTUnwrap(ArchiveExtractor.list(archive))
        XCTAssertEqual(listing.type.lowercased(), "zip", "file is now a ZIP")
        let imageBasenames = Set(listing.entries
            .filter { $0.lowercased().hasSuffix(".jpg") }
            .map { ($0 as NSString).lastPathComponent })
        XCTAssertEqual(imageBasenames, Set(names), "every page survived, none added")
        XCTAssertTrue(listing.entries.contains { $0.lowercased().hasSuffix("comicinfo.xml") },
                      "ComicInfo.xml preserved")

        // Lossless: every page's bytes are byte-for-byte identical to the originals.
        let out = tmp.appendingPathComponent("verify")
        XCTAssertTrue(ArchiveExtractor.extractAllInto(archive, dir: out))
        for n in names {
            let data = try Data(contentsOf: out.appendingPathComponent(n))
            XCTAssertEqual(data, original[n], "page \(n) bytes unchanged by repackaging")
        }
    }

    func testNormalizeLeavesAnAlreadyZipFileUntouched() throws {
        let src = tmp.appendingPathComponent("src")
        _ = try writePages(src, names: ["a.jpg", "b.jpg"])
        let archive = tmp.appendingPathComponent("z.cbz")
        makeArchive(from: src, out: archive, type: "zip")
        let before = try Data(contentsOf: archive)

        XCTAssertTrue(ArchiveExtractor.normalizeToZip(archive), "no-op still reports success")

        XCTAssertEqual(try Data(contentsOf: archive), before,
                       "an already-ZIP file is not rewritten")
    }

    func testNormalizeFailsSafelyAndLeavesOriginalIntact() throws {
        let archive = tmp.appendingPathComponent("bad.cbz")
        let garbage = Data("this is not an archive".utf8)
        try garbage.write(to: archive)

        XCTAssertFalse(ArchiveExtractor.normalizeToZip(archive), "unreadable archive → failure")

        XCTAssertEqual(try Data(contentsOf: archive), garbage,
                       "the original file must survive a failed conversion")
    }

    // MARK: - listing / ordering / selective extraction

    func testListPagesSortNaturally() throws {
        let src = tmp.appendingPathComponent("src")
        // Deliberately out of lexical order: p10 must land after p2, not after p1.
        _ = try writePages(src, names: ["p1.jpg", "p2.jpg", "p10.jpg", "p11.jpg", "p20.jpg"])
        let archive = tmp.appendingPathComponent("order.cbz")
        makeArchive(from: src, out: archive, type: "zip")

        let ordered = try XCTUnwrap(ArchiveExtractor.list(archive)).entries
            .filter { $0.lowercased().hasSuffix(".jpg") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        XCTAssertEqual(ordered, ["p1.jpg", "p2.jpg", "p10.jpg", "p11.jpg", "p20.jpg"])
    }

    func testCheckedListingRejectsReplacementAndUnknownEntries() throws {
        let src = tmp.appendingPathComponent("snapshot")
        _ = try writePages(src, names: ["001.jpg"])
        let archive = tmp.appendingPathComponent("snapshot.cbz")
        makeArchive(from: src, out: archive, type: "zip")
        let listing = try XCTUnwrap(ArchiveExtractor.CheckedListing(archive))
        let dest = tmp.appendingPathComponent("out")
        XCTAssertFalse(ArchiveExtractor.extractEntries(archive, ["other.jpg"], into: dest, checked: listing))
        XCTAssertTrue(ArchiveExtractor.extractEntries(archive, ["001.jpg"], into: dest, checked: listing))
        let contents = try Data(contentsOf: archive)
        try contents.write(to: archive, options: .atomic)
        XCTAssertFalse(listing.matches(archive))
        XCTAssertFalse(ArchiveExtractor.extractEntries(archive, ["001.jpg"], into: dest, checked: listing))
    }

    func testExtractEntriesPullsOnlyRequestedPages() throws {
        let src = tmp.appendingPathComponent("src")
        let original = try writePages(src, names: ["001.jpg", "002.jpg", "003.jpg"])
        let archive = tmp.appendingPathComponent("e.cbz")
        makeArchive(from: src, out: archive, type: "zip")
        let dest = tmp.appendingPathComponent("dest")

        XCTAssertTrue(ArchiveExtractor.extractEntries(archive, ["002.jpg"], into: dest))

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("002.jpg").path))
        XCTAssertFalse(fm.fileExists(atPath: dest.appendingPathComponent("001.jpg").path),
                       "unrequested pages are not extracted")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("002.jpg")),
                       original["002.jpg"])
    }

    // MARK: - Performance baselines

    func testMeasureArchiveListingPerformance() throws {
        let src = tmp.appendingPathComponent("benchmark-list-src")
        _ = try writeBenchmarkPages(src, count: 128)

        let archive = tmp.appendingPathComponent("benchmark-list.cbz")
        makeArchive(from: src, out: archive, type: "zip")

        measure(metrics: [XCTClockMetric()]) {
            _ = ArchiveExtractor.list(archive)
        }
    }

    func testMeasureSelectiveExtractionPerformance() throws {
        let src = tmp.appendingPathComponent("benchmark-extract-src")
        _ = try writeBenchmarkPages(src, count: 128)

        let archive = tmp.appendingPathComponent("benchmark-extract.cbz")
        makeArchive(from: src, out: archive, type: "zip")
        let entries = (1...8).map { String(format: "%03d.jpg", $0) }

        measure(metrics: [XCTClockMetric()]) {
            let dest = tmp.appendingPathComponent("measure-\(UUID().uuidString)")
            _ = ArchiveExtractor.extractEntries(
                archive,
                entries,
                into: dest
            )
            try? FileManager.default.removeItem(at: dest)
        }
    }

    // MARK: - ArchiveStreamer (on-demand page extraction)

    func testLargeStreamStaysSparseUntilFullListingRequired() async throws {
        XCTAssertTrue(ArchiveStreamer.needsDemandLoading(bytes: 512 * 1024 * 1024, pages: 12))
        XCTAssertFalse(ArchiveStreamer.needsDemandLoading(bytes: 1024, pages: 499))
        let src = tmp.appendingPathComponent("many")
        let names = (0..<500).map { String(format: "%04d.jpg", $0) }
        _ = try writePages(src, names: names)
        let archive = tmp.appendingPathComponent("large.cbz")
        makeArchive(from: src, out: archive, type: "zip")
        let dir = tmp.appendingPathComponent("sparse")
        let pages = names.map { (url: dir.appendingPathComponent($0), entry: $0) }
        let stream = ArchiveStreamer(archive: archive, dir: dir, pages: pages,
                                     checked: ArchiveExtractor.CheckedListing(archive))
        await stream.startBackgroundFill()
        let ready = await stream.ensure(pages[317].url)
        XCTAssertTrue(ready)
        let activity = await stream.activity
        XCTAssertFalse(activity.busy)
        XCTAssertEqual(activity.background, 0)
        XCTAssertEqual(activity.requested, 1)
        XCTAssertEqual(FileScanner.scanRecursive(dir).count, 1)
        await stream.finishBackgroundFill()
        XCTAssertEqual(FileScanner.scanRecursive(dir).count, names.count)
        await stream.cancel()
    }

    func testStreamerEnsureExtractsPageOnDemand() async throws {
        let src = tmp.appendingPathComponent("src")
        let original = try writePages(src, names: ["001.jpg", "002.jpg"])
        let archive = tmp.appendingPathComponent("s.cbz")
        makeArchive(from: src, out: archive, type: "zip")

        let dir = tmp.appendingPathComponent("stream")
        let pages = ["001.jpg", "002.jpg"].map { (url: dir.appendingPathComponent($0), entry: $0) }
        let streamer = ArchiveStreamer(archive: archive, dir: dir, pages: pages)

        let target = pages[1].url
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "not extracted yet")

        let ok = await streamer.ensure(target)
        XCTAssertTrue(ok)
        XCTAssertEqual(try Data(contentsOf: target), original["002.jpg"],
                       "the requested page is extracted with correct bytes")

        // A second call is a cheap no-op success (already on disk).
        let again = await streamer.ensure(target)
        XCTAssertTrue(again)
    }

    func testRefreshReplacesCachedAndPreservedCoversAfterFirstPageRemoval() async throws {
        let src = tmp.appendingPathComponent("cover-src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try writeCover(src.appendingPathComponent("001.png"), red: 1, blue: 0)
        try writeCover(src.appendingPathComponent("002.png"), red: 0, blue: 1)
        let archive = tmp.appendingPathComponent("cover.cbz")
        let cache = tmp.appendingPathComponent("covers")
        makeArchive(from: src, out: archive, type: "zip")
        let oldCover = try XCTUnwrap(ArchiveCover.makeSync(for: archive, cacheDirectory: cache))
        let oldBytes = try Data(contentsOf: oldCover)
        let preserved = await ArchiveCover.preserveThumbnail(for: archive, cacheDirectory: cache)
        XCTAssertTrue(preserved)
        let preservedURL = try XCTUnwrap(ArchiveCover.makeSync(for: archive, cacheDirectory: cache))
        let preservedBytes = try Data(contentsOf: preservedURL)

        try FileManager.default.removeItem(at: src.appendingPathComponent("001.png"))
        try FileManager.default.removeItem(at: archive)
        makeArchive(from: src, out: archive, type: "zip")
        let archiveBytes = try Data(contentsOf: archive)
        // Normal viewing keeps the saved cover; only an explicit reset replaces it.
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(ArchiveCover.makeSync(for: archive, cacheDirectory: cache))), preservedBytes)
        let refreshed = try XCTUnwrap(ArchiveCover.refreshSync(for: archive, cacheDirectory: cache))
        XCTAssertEqual(refreshed, preservedURL)
        XCTAssertNotEqual(try Data(contentsOf: refreshed), preservedBytes)
        XCTAssertNotEqual(try Data(contentsOf: oldCover), oldBytes)
        XCTAssertEqual(try Data(contentsOf: oldCover), try Data(contentsOf: src.appendingPathComponent("002.png")))
        XCTAssertEqual(try Data(contentsOf: archive), archiveBytes, "refresh never rewrites the comic")
    }

    func testFailedRefreshKeepsSavedCover() throws {
        let src = tmp.appendingPathComponent("cover-src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try writeCover(src.appendingPathComponent("001.png"), red: 1, blue: 0)
        let archive = tmp.appendingPathComponent("cover.cbz")
        let cache = tmp.appendingPathComponent("covers")
        makeArchive(from: src, out: archive, type: "zip")
        let cover = try XCTUnwrap(ArchiveCover.makeSync(for: archive, cacheDirectory: cache))
        let saved = try Data(contentsOf: cover)
        try Data("not an archive".utf8).write(to: archive)
        XCTAssertNil(ArchiveCover.refreshSync(for: archive, cacheDirectory: cache))
        XCTAssertEqual(try Data(contentsOf: cover), saved)
        XCTAssertEqual(ArchiveCover.makeSync(for: archive, cacheDirectory: cache), cover)
    }

    func testThumbnailInvalidationClearsMemoryAndDiskAfterCoverReplacement() async throws {
        let image = tmp.appendingPathComponent("cover.png")
        let disk = tmp.appendingPathComponent("thumbs")
        let cache = ThumbnailCache(cacheDirectory: disk)
        try writeCover(image, red: 1, blue: 0)
        let firstResult = await cache.thumbnail(for: image, maxPixel: 100)
        let first = try XCTUnwrap(firstResult)
        let diskFiles = try FileManager.default.contentsOfDirectory(at: disk, includingPropertiesForKeys: nil)
        XCTAssertEqual(diskFiles.count, 1)
        try writeCover(image, red: 0, blue: 1)
        await cache.invalidate(image)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: disk, includingPropertiesForKeys: nil).isEmpty)
        let nextResult = await cache.thumbnail(for: image, maxPixel: 100)
        let next = try XCTUnwrap(nextResult)
        XCTAssertNotEqual(first.dataProvider?.data as Data?, next.dataProvider?.data as Data?)
    }

    private func writeCover(_ url: URL, red: CGFloat, blue: CGFloat) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: red, green: 0, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
    }

    func testStreamedOpeningDoesNotExtractEveryManualAndEmbeddedChapter() async throws {
        let source = tmp.appendingPathComponent("chapter-fixture")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 24, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let names = (1...60).map { String(format: "%03d.png", $0) }
        for name in names { try (data as Data).write(to: source.appendingPathComponent(name)) }
        let bookmarks = (0..<60).map { "<Page Image=\"\($0)\" Bookmark=\"Chapter \($0 + 1)\"/>" }.joined()
        try "<ComicInfo><Pages>\(bookmarks)</Pages></ComicInfo>".write(to: source.appendingPathComponent("ComicInfo.xml"), atomically: true, encoding: .utf8)
        let archive = tmp.appendingPathComponent("chapters.cbz")
        makeArchive(from: source, out: archive, type: "zip")
        let stateURL = CentralStore.stateURL(for: CentralStore.key(for: archive))
        defer { try? FileManager.default.removeItem(at: stateURL) }
        try JSONEncoder().encode(ComicState(chapters: names, lastPage: names[40], lastIndex: 40, pageCount: 60, path: archive.path)).write(to: stateURL)
        let started = ReaderPerformance.now()
        let plan = try XCTUnwrap(ArchiveOpener.planStreamedArchive(archive, startIndex: 40))
        defer { try? FileManager.default.removeItem(at: plan.dir) }
        let extracted = FileScanner.scanRecursive(plan.dir)
        XCTAssertEqual(plan.pages.count, 60)
        XCTAssertEqual(plan.startIndex, 40)
        XCTAssertLessThanOrEqual(extracted.count, 3)
        XCTAssertEqual(ComicInfo.load(fromFolder: plan.dir)?.bookmarks.count, 60)
        print("ARCHIVE_FIRST_PAGE_PLAN chapters=60 extracted=\(extracted.count) duration_ms=\(ReaderPerformance.milliseconds(since: started))")
        let streamer = ArchiveStreamer(archive: archive, dir: plan.dir, pages: plan.pages)
        _ = await ArchiveSessionManager.shared.register(.init(archive: archive, dir: plan.dir, items: plan.pages.map(\.url), streamer: streamer))
        let cache = ThumbnailCache(cacheDirectory: tmp.appendingPathComponent("thumbs"))
        let thumbnail = await cache.thumbnail(for: plan.pages[59].url, maxPixel: 64)
        XCTAssertNotNil(thumbnail, "Unextracted chapter previews must load on demand")
        await ArchiveSessionManager.shared.remove(archive)
    }

    // MARK: - helpers

    /// Write `names` into `dir` as files of unique random bytes; return name → bytes for comparison.
    private func writePages(_ dir: URL, names: [String]) throws -> [String: Data] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var bytes: [String: Data] = [:]
        for n in names {
            let data = Data((0..<128).map { _ in UInt8.random(in: 0...255) })
            try data.write(to: dir.appendingPathComponent(n))
            bytes[n] = data
        }
        return bytes
    }

    private func writeBenchmarkPages(_ dir: URL, count: Int) throws -> [String: Data] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var bytes: [String: Data] = [:]
        let payload = Data(repeating: 0x41, count: 4096)
        for n in 1...count {
            let name = String(format: "%03d.jpg", n)
            try payload.write(to: dir.appendingPathComponent(name))
            bytes[name] = payload
        }
        return bytes
    }

    /// Archive `dir`'s contents (relative paths preserved) into `out` as `type` (e.g. "zip", "7z").
    private func makeArchive(from dir: URL, out: URL, type: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ArchiveExtractor.sevenz!)
        p.arguments = ["a", "-t\(type)", "--", out.path, "."]
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "creating \(type) archive")
    }
}
