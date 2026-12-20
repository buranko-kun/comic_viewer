import XCTest
@testable import ComicViewer

final class LibraryBoundaryTests: XCTestCase {
    @MainActor
    func testCancelledDirectoryPreparationCannotPublish() async {
        let model = LibraryModel(rootFolders: [])
        let task = Task { @MainActor in await model.prepareDirectoryIndex() }
        task.cancel()
        await task.value
        XCTAssertEqual(model.directoryIndexBuilds, 0)
        await model.prepareDirectoryIndex()
        XCTAssertEqual(model.directoryIndexBuilds, 1)
    }

    @MainActor
    func testReaderFeedbackCancellationHidesBothOverlays() {
        let feedback = ReaderFeedback()
        feedback.toggleCaption()
        feedback.flashToast("Saved")
        XCTAssertEqual(feedback.toastOpacity, 1)
        XCTAssertEqual(feedback.captionOpacity, 1)
        feedback.cancel()
        XCTAssertEqual(feedback.toastOpacity, 0)
        XCTAssertEqual(feedback.captionOpacity, 0)
        XCTAssertTrue(feedback.captionEnabled)
    }

    @MainActor
    func testCollectionRankingReadsEachKeyOnceAndPreservesTies() {
        let items = ["a", "b", "c"].map {
            CollectionItem(library: ReadingListSupport.comic(at: "/tmp/" + $0 + ".cbz"))
        }
        var calls = 0
        let sorted = CollectionSortSupport.ranked(items) { item in
            calls += 1
            return item.path == items[0].path ? 0 : 1
        }
        XCTAssertEqual(calls, items.count)
        XCTAssertEqual(sorted.map { $0.path }, [items[1].path, items[2].path, items[0].path])
    }

    func testResetRetainsOrientationAndOnlyRemovesRequestedMarkers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryReadingState(directory: root)
        let key = "test/Issue.cbz"
        let original = ComicState(chapters: ["2.jpg"], chapterNames: ["2.jpg": "Start"],
                                  lastPage: "3.jpg", lastIndex: 2, pageCount: 5,
                                  horizontalFormat: false, lastReadAt: Date(), readingQualified: true)
        try store.save(original, forKey: key)
        try store.reset(key, removingChapters: false)
        let progressOnly = try XCTUnwrap(store.load(forKey: key))
        XCTAssertNil(progressOnly.lastPage)
        XCTAssertNil(progressOnly.lastIndex)
        XCTAssertNil(progressOnly.pageCount)
        XCTAssertNil(progressOnly.lastReadAt)
        XCTAssertEqual(progressOnly.readingQualified, false)
        XCTAssertEqual(progressOnly.chapterNames, original.chapterNames)
        XCTAssertEqual(progressOnly.chapters, original.chapters)
        try store.reset(key, removingChapters: true)
        let reset = try XCTUnwrap(store.load(forKey: key))
        XCTAssertEqual(reset.horizontalFormat, false)
        XCTAssertTrue(reset.chapters.isEmpty)
        XCTAssertTrue(reset.chapterNames.isEmpty)
        try store.save(ComicState(lastPage: "1.jpg"), forKey: key)
        try store.reset(key, removingChapters: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: key).path))
    }

    @MainActor
    func testIsolatedScanAndProgressUpdateUseSameStoreAndIndex() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? FileManager.default.removeItem(at: root) }
        let series = root.appendingPathComponent("Series", isDirectory: true)
        try FileManager.default.createDirectory(at: series, withIntermediateDirectories: true)
        let issue = series.appendingPathComponent("Issue.cbz")
        try Data().write(to: issue)
        let store = LibraryReadingState(directory: root.appendingPathComponent(".states"))
        let key = CentralStore.key(for: issue)
        try store.save(ComicState(lastPage: "3.jpg", lastIndex: 2, pageCount: 10), forKey: key)
        let snapshot = LibraryScanner(readingState: store).scanLibrary([root, series])
        XCTAssertEqual(snapshot.comics.count, 1)
        XCTAssertEqual(snapshot.comics.first?.progress?.page, 3)
        // macOS may enumerate the temporary directory through /private/var or /var.
        let children = try XCTUnwrap(snapshot.children[root.path])
        XCTAssertEqual(children.map { $0.resolvingSymlinksInPath().path },
                       [series.resolvingSymlinksInPath().path])
        let model = LibraryModel(rootFolders: [], initialComics: snapshot.comics, readingState: store)
        await model.prepareDirectoryIndex()
        try store.save(ComicState(lastPage: "5.jpg", lastIndex: 4, pageCount: 10), forKey: key)
        model.applyReadingState(comicKey: key)
        XCTAssertEqual(model.comic(forReadingKey: key)?.progress?.page, 5)
        XCTAssertEqual(model.entries(at: series).comics.first?.progress?.page, 5)
        XCTAssertEqual(model.directoryIndexBuilds, 1)
    }
}

@MainActor
final class LibraryOrganizationTests: XCTestCase {
    private func onlineCoverItem(id: String = "series", page: String = "https://fixture.invalid/series") -> CollectionItem {
        CollectionItem(remote: RemoteComic(id: "plugin:fixture#" + id, title: "Series", description: nil,
            coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
            sourceID: "fixture", pageString: page, opensCatalog: true))
    }

    func testOnlineCoverPersistsAcrossCardIDsAndCanResetWithoutChangingComic() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("covers.json")
        let item = onlineCoverItem(), original = item
        let store = RemoteCoverArtworkStore(fileURL: file)
        try store.set("chosen.jpg", for: item)
        let reloaded = RemoteCoverArtworkStore(fileURL: file)
        XCTAssertEqual(reloaded.cover(for: onlineCoverItem(id: "another-catalog-id")), "chosen.jpg")
        XCTAssertNil(reloaded.cover(for: onlineCoverItem(page: "https://fixture.invalid/other")))
        try reloaded.set(nil, for: item)
        XCTAssertNil(RemoteCoverArtworkStore(fileURL: file).cover(for: item))
        XCTAssertEqual(item, original)
    }

    func testOnlineCoverPickerLoadsAllIssuePagesAndDeduplicatesWithoutOpeningReader() async throws {
        let page = URL(string: "https://fixture.invalid/series")!
        let second = page.appendingPathComponent("next")
        let plugin = SourcePlugin(id: "fixture", name: "Fixture", version: "1", homepage: "https://fixture.invalid",
            description: nil, tags: nil, capabilities: ["browse", "read"], settings: nil,
            sourceURL: page, fileName: "fixture.js", installedAt: Date(), enabled: true)
        let one = onlineCoverItem(id: "1").remoteComic!
        let two = onlineCoverItem(id: "2").remoteComic!
        var requested: [URL] = []
        let choices = try await CoverPickerCandidate.issueChoices(in: onlineCoverItem(), plugins: [plugin]) { source, url in
            XCTAssertEqual(source.id, "fixture")
            requested.append(url)
            return RemoteCatalog(name: "Series", sourceURL: url, comics: url == page ? [one] : [one, two],
                childCatalogs: [], continuationURL: url == page ? second : nil)
        }
        XCTAssertEqual(requested, [page, second])
        XCTAssertEqual(choices.map(\.item.id), [one.id, two.id])
        var disabled = plugin
        disabled.enabled = false
        do {
            _ = try await CoverPickerCandidate.issueChoices(in: onlineCoverItem(), plugins: [disabled]) { _, _ in
                XCTFail("Disabled sources must not be called")
                return RemoteCatalog(name: "Empty", sourceURL: page, comics: [], childCatalogs: [])
            }
            XCTFail("Expected unavailable source error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Enable")) }
    }

    func testFolderCoverPickerKeepsSeriesSeparateAndShowsOnlyImmediateBooks() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let parent = root.appendingPathComponent("Spawn")
        let sam = parent.appendingPathComponent("Sam and Twitch")
        let spawn = parent.appendingPathComponent("Spawn")
        let paths = [sam.appendingPathComponent("Sam 1.cbz"), sam.appendingPathComponent("Sam 2.cbz"),
            spawn.appendingPathComponent("Spawn 1.cbz"), spawn.appendingPathComponent("Later/Spawn 100.cbz"),
            parent.appendingPathComponent("Standalone.cbz")]
        let comics = paths.map { ReadingListSupport.comic(at: $0.path) }
        let library = LibraryModel(rootFolders: [root], initialComics: comics)
        let first = CoverPickerCandidate.folderContents(at: parent, library: library)
        XCTAssertEqual(Set(first.folders.map(\.url)), Set([sam, spawn]))
        XCTAssertEqual(first.books.map(\.item.path), [paths[4].path])
        let series = CoverPickerCandidate.folderContents(at: spawn, library: library)
        XCTAssertEqual(series.books.map(\.item.path), [paths[2].path])
        XCTAssertEqual(series.folders.map(\.url), [spawn.appendingPathComponent("Later")])
        let other = CoverPickerCandidate.folderContents(at: sam, library: library)
        XCTAssertEqual(other.books.map(\.item.path), [paths[0].path, paths[1].path])
        XCTAssertTrue(other.folders.isEmpty)
    }

    func testReadingListCoverPickerOffersDistinctBooksWithoutChapterSelections() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Stories")
        store.setReadingOrder([
            ReadingListEntry(title: "Chapter One", comicPath: "/tmp/book.cbz", chapterKey: "1.jpg"),
            ReadingListEntry(title: "Chapter Two", comicPath: "/tmp/book.cbz", chapterKey: "2.jpg"),
            ReadingListEntry(title: "Other book", comicPath: "/tmp/other.cbz")], in: id)
        let choices = CoverPickerCandidate.items(in: try XCTUnwrap(store.collection(id)))
        XCTAssertEqual(choices.map(\.item.path), ["/tmp/book.cbz", "/tmp/other.cbz"])
        XCTAssertTrue(choices.allSatisfy { $0.pageKey == nil })
        XCTAssertFalse(choices.map(\.item.title).contains("Chapter One"))
    }

    func testWhatsNewCollectionPersistsRoleAndAlwaysSortsFirstWithoutChangingContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let older = store.create(name: "A collection")
        let target = store.create(name: "New")
        _ = store.create(name: "Z collection")
        let entries = [ReadingListEntry(title: "A story", comicPath: "/tmp/story.cbz", chapterKey: "page.jpg")]
        store.setReadingOrder(entries, in: target)
        try store.setCustomCover("owned.jpg", in: target)
        let original = try XCTUnwrap(store.collection(target))
        try store.makeWhatsNew(target)
        let restarted = CollectionStore(directory: root)
        let special = try XCTUnwrap(restarted.collection(target))
        XCTAssertEqual(special.name, "What's New")
        XCTAssertTrue(special.isWhatsNew)
        XCTAssertEqual(special.items, original.items)
        XCTAssertEqual(special.readingOrder, original.readingOrder)
        XCTAssertEqual(special.customCover, original.customCover)
        XCTAssertEqual(special.created, original.created)
        XCTAssertFalse(try XCTUnwrap(restarted.collection(older)).isWhatsNew)
        XCTAssertEqual(restarted.collections.first?.id, target)
        for order in CollectionOrder.allCases {
            let sorted = CollectionSortSupport.ordered(restarted.collections, by: order)
            XCTAssertEqual(sorted.first?.id, target, "Special collection must lead under \(order)")
            let regular = restarted.collections.filter { !$0.isWhatsNew }
            XCTAssertEqual(Array(sorted.dropFirst()), CollectionSortSupport.ordered(regular, by: order))
        }
        try restarted.rename(target, to: "Later name")
        restarted.reloadFromDisk()
        XCTAssertTrue(try XCTUnwrap(restarted.collection(target)).isWhatsNew, "Special status is independent of its name")
    }

    func testLegacyCollectionsDecodeWithoutSpecialStatus() throws {
        let original = Collection(name: "New")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "specialRole")
        let decoded = try JSONDecoder().decode(Collection.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(decoded.isWhatsNew)
        XCTAssertEqual(decoded.id, original.id)
    }

    func testChoosingCollectionCoverPersistsWithoutReorderingAndCanReset() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Artwork")
        let entries = [ReadingListEntry(title: "Second", comicPath: "/tmp/second.cbz"),
                       ReadingListEntry(title: "First", comicPath: "/tmp/first.cbz")]
        store.setReadingOrder(entries, in: id)
        let items = store.collection(id)?.items
        try store.setCustomCover("owned.jpg", in: id)
        try store.rename(id, to: "Renamed")
        let restarted = CollectionStore(directory: root)
        XCTAssertEqual(restarted.collection(id)?.customCover, "owned.jpg")
        XCTAssertEqual(restarted.collection(id)?.items, items)
        XCTAssertEqual(restarted.collection(id)?.readingOrder, entries)
        try restarted.setCustomCover(nil, in: id)
        restarted.reloadFromDisk()
        XCTAssertNil(restarted.collection(id)?.customCover)
        XCTAssertEqual(restarted.collection(id)?.readingOrder, entries)
    }

    func testNewReadingListTypeIsSavedWithItsInitialCollectionFile() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)

        let id = store.create(name: "Reading order", readingOrder: [])

        XCTAssertFalse(id.isEmpty)
        XCTAssertNotNil(store.collection(id)?.readingOrder)
        XCTAssertNotNil(CollectionStore(directory: root).collection(id)?.readingOrder)
    }

    func testFolderCoverSurvivesRelocationWithoutChangingReadingHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = root.appendingPathComponent("Before"), moved = root.appendingPathComponent("After")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let oldState = CentralStore.stateURL(for: old.path), newState = CentralStore.stateURL(for: moved.path)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: oldState)
            try? FileManager.default.removeItem(at: newState)
        }
        let model = LibraryModel(rootFolders: [])
        var state = ComicState(chapters: ["chapter.jpg"], lastPage: "page.jpg", lastIndex: 4, pageCount: 20, path: old.path)
        state.readingQualified = true
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try JSONEncoder().encode(state).write(to: oldState)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: oldState.path)
        try model.setCustomCover("poster.jpg", for: old)
        XCTAssertEqual(CentralStore.lastReadDate(forKey: old.path), date)
        let staged = try LibraryStateRelocation.stage(from: old, to: moved)
        staged.commit()
        let restored = try XCTUnwrap(CentralStore.loadState(forKey: moved.path))
        XCTAssertEqual(restored.customCover, "poster.jpg")
        XCTAssertEqual(restored.lastIndex, 4)
        XCTAssertEqual(restored.chapters, ["chapter.jpg"])
        XCTAssertEqual(CentralStore.lastReadDate(forKey: moved.path), date)
    }

    func testCoverPickerFindsManualAndEmbeddedChaptersWithoutOpeningReader() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = CentralStore.key(for: folder), stateFile = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: stateFile) }
        for name in ["1.jpg", "2.jpg", "10.jpg"] { try Data().write(to: folder.appendingPathComponent(name)) }
        try Data("<ComicInfo><Pages><Page Image=\"2\" Bookmark=\"Finale\" /></Pages></ComicInfo>".utf8)
            .write(to: folder.appendingPathComponent("ComicInfo.xml"))
        try JSONEncoder().encode(ComicState(chapters: ["2.jpg"], chapterNames: ["2.jpg": "Middle"]))
            .write(to: stateFile)
        let item = CollectionItem(library: ReadingListSupport.comic(at: folder.path))
        let choices = await CoverPickerCandidate.chapters(in: item)
        XCTAssertEqual(choices.map(\.pageKey), ["2.jpg", "10.jpg"])
        XCTAssertEqual(choices.map { $0.item.title }, ["Middle", "Finale"])
        XCTAssertEqual(CentralStore.loadState(forKey: key)?.lastPage, nil)
    }

    func testArchiveCoverPickerResolvesNestedChapterKeys() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pages = root.appendingPathComponent("pages"), archive = root.appendingPathComponent("issue.cbz")
        try fm.createDirectory(at: pages.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: pages.appendingPathComponent("01.jpg"))
        try Data([2]).write(to: pages.appendingPathComponent("nested/02.jpg"))
        try Data("<ComicInfo><Pages><Page Image=\"1\" Bookmark=\"Second chapter\" /></Pages></ComicInfo>".utf8)
            .write(to: pages.appendingPathComponent("ComicInfo.xml"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = pages
        zip.arguments = ["-q", "-r", archive.path, "."]
        try zip.run(); zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        let choices = await CoverPickerCandidate.chapters(in: CollectionItem(library: ReadingListSupport.comic(at: archive.path)))
        XCTAssertEqual(choices.map(\.pageKey), ["nested/02.jpg"])
        XCTAssertEqual(choices.first?.item.title, "Second chapter")
        XCTAssertNil(CentralStore.loadState(forKey: CentralStore.key(for: archive)))
    }

    func testIdentityRetainsLegacyFormatIncludingSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("comic.cbz")
        let link = root.appendingPathComponent("link.cbz")
        try Data([1]).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        for url in [root, file, link] {
            let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .creationDateKey])
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let inode = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
            let volume = try XCTUnwrap(values.volumeUUIDString)
            let created = try XCTUnwrap(values.creationDate)
            XCTAssertEqual(LibraryLocationIndex.identity(url), "\(volume)|\(inode.uint64Value)|\(created.timeIntervalSinceReferenceDate)")
        }
    }

    func testRedundantWrapperFoldersExposeContentsBeforeAndAfterIndexPreparation() async {
        let root = URL(fileURLWithPath: "/wrapper-fixture")
        let outer = root.appendingPathComponent("Grimjack (Collection)")
        let inner = outer.appendingPathComponent("Grimjack (Capital - First)")
        let deeper = inner.appendingPathComponent("Download wrapper")
        let paths = [deeper.appendingPathComponent("Demon Knight.cbr"),
            deeper.appendingPathComponent("v1/Issue 1.cbz"), deeper.appendingPathComponent("Casefiles/Book 1.cbz")]
        let comics = paths.map { ReadingListSupport.comic(at: $0.path) }
        let library = LibraryModel(rootFolders: [root], initialComics: comics)
        for prepared in [false, true] {
            if prepared { await library.prepareDirectoryIndex() }
            let listing = library.entries(at: outer)
            XCTAssertEqual(Set(listing.groups.map(\.url)), Set([deeper.appendingPathComponent("v1"), deeper.appendingPathComponent("Casefiles")]))
            XCTAssertEqual(listing.comics.map(\.url), [paths[0]])
            XCTAssertEqual(library.entries(at: nil).groups.map(\.url), [outer])
            XCTAssertEqual(library.entries(at: root).groups.map(\.url), [outer], "Configured roots keep their series tiles")
            let filtered = library.entries(at: outer, matching: [comics[1]])
            XCTAssertEqual(filtered.groups.map(\.url), [deeper.appendingPathComponent("v1")])
            XCTAssertTrue(filtered.comics.isEmpty)
            XCTAssertEqual(library.entries(at: deeper.appendingPathComponent("v1")).comics.map(\.url), [paths[1]], "A single book stays a selectable book")
        }
        XCTAssertEqual(library.comics.map(\.url), paths, "Presentation does not relocate comics")
    }

    func testSoleComicNavigationSkipsWrapperChainsButUsesCompleteContents() async {
        let root = URL(fileURLWithPath: "/single-book-navigation-fixture")
        let single = root.appendingPathComponent("The World to Come")
        let wrapped = root.appendingPathComponent("Download/Wrapper/Book.cbz")
        let one = ReadingListSupport.comic(at: single.appendingPathComponent("Book.cbz").path)
        let two = ReadingListSupport.comic(at: root.appendingPathComponent("Series/1.cbz").path)
        let three = ReadingListSupport.comic(at: root.appendingPathComponent("Series/2.cbz").path)
        let nested = ReadingListSupport.comic(at: wrapped.path)
        let library = LibraryModel(rootFolders: [root], initialComics: [one, two, three, nested])
        for prepared in [false, true] {
            if prepared { await library.prepareDirectoryIndex() }
            XCTAssertEqual(library.soleComic(in: single)?.url, one.url)
            XCTAssertEqual(library.soleComic(in: root.appendingPathComponent("Download"))?.url, wrapped)
            XCTAssertNil(library.soleComic(in: root))
            XCTAssertNil(library.soleComic(in: root.appendingPathComponent("Missing")))
            XCTAssertEqual(library.entries(at: root.appendingPathComponent("Series"), matching: [two]).comics.count, 1)
            XCTAssertNil(library.soleComic(in: root.appendingPathComponent("Series")), "Filtering to one issue must not skip a series listing")
        }
    }

    func testSingleBookFolderKeepsParentContextAndChapterNavigation() {
        let root = URL(fileURLWithPath: "/single-book-router-fixture")
        let folder = root.appendingPathComponent("Book")
        let comic = Comic(url: folder.appendingPathComponent("Book.cbz"), series: "Book",
            isArchive: true, coverURL: nil, pageCount: 20, progress: nil,
            chapterCount: 2, metaTitle: nil, tooltip: nil)
        let library = LibraryModel(rootFolders: [root], initialComics: [comic])
        let router = AppRouter(model: AppModel(), library: library)
        router.route = .local
        router.path = [root]
        router.localQuery = "Book"
        router.openGroup(LibraryGroup(url: folder, coverURL: nil, coverArchive: nil, count: 1))
        XCTAssertEqual(router.selectedComic?.url, comic.url, "Open the sole book's chapters directly")
        XCTAssertEqual(router.path, [root], "Do not insert the redundant folder into navigation")
        XCTAssertEqual(router.selectedComicOrigin, .local)
        XCTAssertTrue(router.escapeBack())
        XCTAssertNil(router.selectedComic)
        XCTAssertEqual(router.route, .local)
        XCTAssertEqual(router.path, [root])
        XCTAssertEqual(router.localQuery, "Book")
    }

    func testFilteringDoesNotCollapseIndependentSeriesOrDirectComicFolders() async {
        let root = URL(fileURLWithPath: "/wrapper-filter-fixture")
        let parent = root.appendingPathComponent("Spawn")
        let paths = [parent.appendingPathComponent("Spawn/Issue 1.cbz"), parent.appendingPathComponent("Sam and Twitch/Issue 1.cbz")]
        let comics = paths.map { ReadingListSupport.comic(at: $0.path) }
        let library = LibraryModel(rootFolders: [root], initialComics: comics)
        for prepared in [false, true] {
            if prepared { await library.prepareDirectoryIndex() }
            XCTAssertEqual(library.entries(at: parent).groups.count, 2)
            let filtered = library.entries(at: parent, matching: [comics[0]], hideEmptyFolders: true)
            XCTAssertEqual(filtered.groups.map(\.url), [parent.appendingPathComponent("Spawn")])
            XCTAssertTrue(filtered.comics.isEmpty, "A search matching one series must not flatten that series")
        }
    }

    func testEmptyFoldersAppearWithoutFlatteningTheHierarchy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(rootFolders: [])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let parent = try model.createSubfolder(named: "Parent", in: root)
        let child = try model.createSubfolder(named: "Child", in: parent)
        XCTAssertEqual(model.entries(at: root, matching: []).groups.map(\.url), [parent.standardizedFileURL])
        XCTAssertEqual(model.entries(at: parent, matching: []).groups.map(\.url), [child.standardizedFileURL])
        XCTAssertThrowsError(try model.createSubfolder(named: "Parent", in: root))
        XCTAssertThrowsError(try model.createSubfolder(named: "../outside", in: root))
    }

    func testHideEmptyFoldersLeavesFilesAndCachedListingsIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let series = root.appendingPathComponent("Series")
        try FileManager.default.createDirectory(at: series, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let comic = Comic(url: series.appendingPathComponent("Issue.cbz"), series: "Series", isArchive: true,
                          coverURL: nil, pageCount: 0, progress: nil, chapterCount: 0, metaTitle: nil, tooltip: nil)
        let model = LibraryModel(rootFolders: [root], initialComics: [comic])
        // Keep the injected comic snapshot stable while the index builds. Creating
        // folders through the UI action would rescan and discard the synthetic comic.
        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        let containingEmpty = root.appendingPathComponent("Nested empty", isDirectory: true)
        for folder in [empty, containingEmpty, containingEmpty.appendingPathComponent("Child", isDirectory: true)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            model.recordCreatedFolder(folder)
        }
        XCTAssertEqual(model.entries(at: root).groups.count, 3)
        XCTAssertEqual(model.entries(at: root, hideEmptyFolders: true).groups.map(\.name), ["Series"])
        XCTAssertEqual(model.entries(at: root).groups.count, 3)
        await model.prepareDirectoryIndex()
        XCTAssertEqual(model.entries(at: root).groups.count, 3)
        XCTAssertEqual(model.entries(at: root, hideEmptyFolders: true).groups.map(\.name), ["Series"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: empty.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: containingEmpty.path))
    }

    func testMovePreservesSavedStateAndRejectsCollisionsAndCycles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("old.cbz")
        let destination = root.appendingPathComponent("new.cbz")
        try Data("comic".utf8).write(to: source)
        let oldState = CentralStore.stateURL(for: source.path)
        let newState = CentralStore.stateURL(for: destination.path)
        defer { try? fm.removeItem(at: oldState); try? fm.removeItem(at: newState) }
        let state = ComicState(chapters: ["2.jpg"], chapterNames: ["2.jpg": "Story"], lastPage: "3.jpg", lastIndex: 2, pageCount: 10, path: source.path, lastReadAt: Date(timeIntervalSince1970: 500))
        try JSONEncoder().encode(state).write(to: oldState)
        let model = LibraryModel(rootFolders: [])
        try model.relocate(source, to: destination)
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data("comic".utf8))
        let moved = CentralStore.loadState(forKey: destination.path)
        XCTAssertEqual(moved?.lastIndex, 2)
        XCTAssertEqual(moved?.chapterNames, state.chapterNames)
        XCTAssertEqual(moved?.path, destination.path)
        XCTAssertEqual(moved?.lastReadAt, state.lastReadAt)
        XCTAssertFalse(fm.fileExists(atPath: oldState.path))
        try Data().write(to: source)
        XCTAssertThrowsError(try model.relocate(source, to: destination))
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        XCTAssertThrowsError(try model.relocate(root, to: root.appendingPathComponent("nested")))
    }

    func testMoveRemapsCollectionItemsAndReadingListReferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let old = URL(fileURLWithPath: "/tmp/original")
        let new = URL(fileURLWithPath: "/tmp/renamed")
        let comic = ReadingListSupport.comic(at: old.appendingPathComponent("issue.cbz").path)
        let id = store.create(name: "Collection")
        store.add(CollectionItem(library: comic), to: id)
        let list = store.create(name: "List")
        store.setReadingOrder([ReadingListEntry(title: "Story", comicPath: comic.url.path, chapterKey: "2.jpg")], in: list)
        try store.relocateReferences(from: old, to: new)
        XCTAssertEqual(store.collection(id)?.items.first?.path, "/tmp/renamed/issue.cbz")
        XCTAssertEqual(store.collection(list)?.readingOrder?.first?.comicPath, "/tmp/renamed/issue.cbz")
        XCTAssertEqual(store.collection(list)?.readingOrder?.first?.chapterKey, "2.jpg")
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.first?.id, "/tmp/renamed/issue.cbz")
        XCTAssertNil(LibraryModel.relocatedPath("/tmp/original-other/a", from: old.path, to: new.path))
    }

    func testFailedCollectionReferenceRelocationRollsBackEarlierFilesAndMemory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let old = URL(fileURLWithPath: "/tmp/original")
        let new = URL(fileURLWithPath: "/tmp/renamed")
        for name in ["First", "Second"] {
            let id = store.create(name: name)
            let comic = ReadingListSupport.comic(at: old.appendingPathComponent(name + ".cbz").path)
            store.add(CollectionItem(library: comic), to: id)
        }
        let ordered = store.collections
        let firstFile = root.appendingPathComponent(ordered[0].id + ".json")
        let blockedFile = root.appendingPathComponent(ordered[1].id + ".json")
        try FileManager.default.removeItem(at: blockedFile)
        try FileManager.default.createDirectory(at: blockedFile, withIntermediateDirectories: false)

        XCTAssertThrowsError(try store.relocateReferences(from: old, to: new))

        XCTAssertEqual(store.collection(ordered[0].id)?.items.first?.path, "/tmp/original/First.cbz")
        XCTAssertEqual(store.collection(ordered[1].id)?.items.first?.path, "/tmp/original/Second.cbz")
        let restored = try JSONDecoder().decode(Collection.self, from: Data(contentsOf: firstFile))
        XCTAssertEqual(restored.items.first?.path, "/tmp/original/First.cbz")
        XCTAssertNotNil(store.persistenceError)
    }

    func testCollectionDragRoundTripAndOrdering() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let first = CollectionItem(library: ReadingListSupport.comic(at: "/tmp/first.cbz"))
        let second = CollectionItem(library: ReadingListSupport.comic(at: "/tmp/second.cbz"))
        XCTAssertEqual(CollectionItem.fromDrag(first.dragValue), first)
        XCTAssertNil(CollectionItem.fromDrag("unrelated text"))
        let id = store.create(name: "Order")
        store.add(first, to: id); store.add(second, to: id)
        store.reorder(second.id, before: first.id, in: id)
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [second.id, first.id])
    }

    func testCollectionRemoveUndoAndRedoPersistInTheSameOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Undo")
        let first = CollectionItem(library: ReadingListSupport.comic(at: "/tmp/first.cbz"))
        let second = CollectionItem(library: ReadingListSupport.comic(at: "/tmp/second.cbz"))
        store.add([first, second], to: id)
        let undoManager = UndoManager()

        store.removeWithUndo(first.id, from: id, undoManager: undoManager)
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [second.id])
        undoManager.undo()
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [first.id, second.id])
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [first.id, second.id])

        undoManager.redo()
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [second.id])
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [second.id])

        let file = root.appendingPathComponent(id + ".json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let failedUndoManager = UndoManager()
        store.removeWithUndo(second.id, from: id, undoManager: failedUndoManager)
        XCTAssertTrue(failedUndoManager.canUndo == false, "A failed removal must not register an undo action")
        XCTAssertEqual(store.collection(id)?.items.map(\.id), [second.id])
    }
}

@MainActor
final class LibraryRelocationRegressionTests: XCTestCase {
    private func scan(_ model: LibraryModel) async throws {
        model.scan()
        for _ in 0..<300 {
            if !model.isScanning { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Library scan did not finish")
    }

    func testFinderFolderRenameSurvivesRestartAndPreservesNestedData() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let series = root.appendingPathComponent("Series")
        let volume = series.appendingPathComponent("Volume")
        let old = volume.appendingPathComponent("Issue.cbz")
        let renamed = root.appendingPathComponent("Renamed")
        let new = renamed.appendingPathComponent("Volume/Issue.cbz")
        let indexURL = root.appendingPathComponent("locations.json")
        try fm.createDirectory(at: volume, withIntermediateDirectories: true)
        try Data("archive fixture".utf8).write(to: old)
        let info = Data("<ComicInfo><Title>Original title</Title></ComicInfo>".utf8)
        try info.write(to: ComicInfo.sidecarURL(forArchive: old))
        let oldState = CentralStore.stateURL(for: old.path), newState = CentralStore.stateURL(for: new.path)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: oldState); try? fm.removeItem(at: newState) }
        let state = ComicState(chapters: ["2.jpg"], chapterNames: ["2.jpg": "Bookmark"], lastPage: "4.jpg", lastIndex: 3,
                               pageCount: 60, manualRotate: true, path: old.path, lastReadAt: Date(timeIntervalSince1970: 123), readingQualified: true)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["futureMetadata"] = ["rating": 5]
        try JSONSerialization.data(withJSONObject: object).write(to: oldState)
        let store = CollectionStore(directory: root.appendingPathComponent("collections"))
        let collection = store.create(name: "Saved")
        store.add(CollectionItem(library: ReadingListSupport.comic(at: old.path)), to: collection)
        let list = store.create(name: "Stories")
        store.setReadingOrder([ReadingListEntry(title: "Bookmark", comicPath: old.path, chapterKey: "2.jpg", completed: true, resumePageKey: "4.jpg", lastIndex: 3)], in: list)
        var model: LibraryModel? = LibraryModel(rootFolders: [root], locationIndexURL: indexURL, collectionStore: store)
        try await scan(try XCTUnwrap(model))
        XCTAssertNotNil(LibraryLocationIndex.load(indexURL).locations[LibraryModel.canonicalPath(series.path)])
        model = nil
        try fm.moveItem(at: series, to: renamed)
        let restarted = LibraryModel(rootFolders: [root], locationIndexURL: indexURL, collectionStore: store)
        try await scan(restarted)
        let saved = try XCTUnwrap(CentralStore.loadState(forKey: new.path))
        XCTAssertEqual(saved.lastIndex, 3)
        XCTAssertEqual(saved.pageCount, 60)
        XCTAssertEqual(saved.chapterNames, state.chapterNames)
        XCTAssertEqual(saved.manualRotate, true)
        XCTAssertEqual(saved.lastReadAt, state.lastReadAt)
        XCTAssertEqual(saved.readingQualified, true)
        XCTAssertFalse(fm.fileExists(atPath: oldState.path))
        let migrated = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: newState)) as? [String: Any])
        XCTAssertEqual((migrated["futureMetadata"] as? [String: Int])?["rating"], 5)
        XCTAssertEqual(try Data(contentsOf: ComicInfo.sidecarURL(forArchive: new)), info)
        XCTAssertEqual(store.collection(collection)?.items.first?.path.map(LibraryModel.canonicalPath), LibraryModel.canonicalPath(new.path))
        XCTAssertEqual(store.collection(list)?.readingOrder?.first?.comicPath.map(LibraryModel.canonicalPath), LibraryModel.canonicalPath(new.path))
        XCTAssertEqual(store.collection(list)?.readingOrder?.first?.resumePageKey, "4.jpg")
        XCTAssertEqual(store.collection(list)?.readingOrder?.first?.completed, true)
        XCTAssertEqual(restarted.comics.first(where: { $0.url.standardizedFileURL == new.standardizedFileURL })?.progress?.page, 4)
        XCTAssertEqual(restarted.comics.first(where: { $0.url.standardizedFileURL == new.standardizedFileURL })?.chapterCount, 1)
    }

    func testRootBookmarkFollowsExternalMoveAndArchiveRenameMovesSidecar() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Old Root"), movedRoot = base.appendingPathComponent("New Root")
        let old = root.appendingPathComponent("Old.cbz"), moved = movedRoot.appendingPathComponent("Old.cbz"), renamed = movedRoot.appendingPathComponent("New.cbz")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("archive".utf8).write(to: old)
        try Data("metadata".utf8).write(to: ComicInfo.sidecarURL(forArchive: old))
        let keys = [old, moved, renamed].map { CentralStore.stateURL(for: $0.path) }
        defer { try? fm.removeItem(at: base); for key in keys { try? fm.removeItem(at: key) } }
        try JSONEncoder().encode(ComicState(chapters: ["1.jpg"], lastPage: "2.jpg", lastIndex: 1, pageCount: 10, path: old.path)).write(to: keys[0])
        let index = base.appendingPathComponent("locations.json")
        var model: LibraryModel? = LibraryModel(rootFolders: [root], locationIndexURL: index)
        try await scan(try XCTUnwrap(model))
        model = nil
        try fm.moveItem(at: root, to: movedRoot)
        let restarted = LibraryModel(rootFolders: [root], locationIndexURL: index)
        try await scan(restarted)
        XCTAssertEqual(restarted.folders.map(\.path), [movedRoot.path])
        XCTAssertEqual(restarted.comics.first?.url.standardizedFileURL, moved.standardizedFileURL)
        XCTAssertEqual(CentralStore.loadState(forKey: moved.path)?.lastIndex, 1)
        try fm.moveItem(at: moved, to: renamed)
        try await scan(restarted)
        XCTAssertEqual(CentralStore.loadState(forKey: renamed.path)?.chapters, ["1.jpg"])
        XCTAssertEqual(try Data(contentsOf: ComicInfo.sidecarURL(forArchive: renamed)), Data("metadata".utf8))
        XCTAssertFalse(fm.fileExists(atPath: ComicInfo.sidecarURL(forArchive: moved).path))
    }

    func testCopiesDoNotStealOriginalStateAndStateConflictsRetainBoth() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("Original.cbz"), copy = root.appendingPathComponent("Copy.cbz"), renamed = root.appendingPathComponent("Renamed.cbz")
        let states = [old, copy, renamed].map { CentralStore.stateURL(for: $0.path) }
        defer { try? fm.removeItem(at: root); for state in states { try? fm.removeItem(at: state) } }
        try Data("same content".utf8).write(to: old)
        try JSONEncoder().encode(ComicState(lastPage: "2.jpg", lastIndex: 1, pageCount: 10, path: old.path)).write(to: states[0])
        let model = LibraryModel(rootFolders: [root], locationIndexURL: root.appendingPathComponent("index.json"))
        try await scan(model)
        try fm.copyItem(at: old, to: copy)
        try await scan(model)
        XCTAssertNil(CentralStore.loadState(forKey: copy.path))
        XCTAssertNotNil(CentralStore.loadState(forKey: old.path))
        let conflict = try JSONEncoder().encode(ComicState(lastPage: "8.jpg", lastIndex: 7, pageCount: 10, path: renamed.path))
        try conflict.write(to: states[2])
        XCTAssertThrowsError(try model.relocate(old, to: renamed))
        XCTAssertTrue(fm.fileExists(atPath: old.path))
        XCTAssertFalse(fm.fileExists(atPath: renamed.path))
        XCTAssertEqual(try Data(contentsOf: states[2]), conflict)
        XCTAssertEqual(CentralStore.loadState(forKey: old.path)?.lastIndex, 1)
    }

    func testLegacyStatePreservesTimestampAndAbsolutePageBookmarks() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let source = URL(fileURLWithPath: "/fixture/old"), destination = URL(fileURLWithPath: "/fixture/new")
        let oldPath = source.appendingPathComponent("issue").path, newPath = destination.appendingPathComponent("issue").path
        let old = base.appendingPathComponent(CentralStore.sha256(oldPath) + ".json")
        let page = source.appendingPathComponent("issue/2.jpg").absoluteString
        let data = try JSONEncoder().encode(ComicState(chapters: [page], chapterNames: [page: "Name"], lastPage: page))
        try data.write(to: old)
        let date = Date(timeIntervalSince1970: 100)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: old.path)
        let staged = try LibraryStateRelocation.stage(from: source, to: destination, knownPaths: [oldPath], directory: base)
        let new = base.appendingPathComponent(CentralStore.sha256(newPath) + ".json")
        let state = try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: new))
        XCTAssertEqual(state.path, newPath)
        let newPage = destination.appendingPathComponent("issue/2.jpg").absoluteString
        XCTAssertEqual(state.lastPage, newPage)
        XCTAssertEqual(state.chapterNames[newPage], "Name")
        XCTAssertEqual(try fm.attributesOfItem(atPath: new.path)[.modificationDate] as? Date, date)
        staged.rollback()
        XCTAssertTrue(fm.fileExists(atPath: old.path))
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }
    func testRootIndexRecognizesAnAliasAfterTheOldFolderDisappears() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = base.appendingPathComponent("Old"), new = base.appendingPathComponent("New")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        var index = LibraryLocationIndex()
        let physicalOld = URL(fileURLWithPath: LibraryModel.canonicalPath(old.path))
        index.register(physicalOld, root: true)
        try fm.moveItem(at: old, to: new)
        XCTAssertEqual(LibraryModel.canonicalPath(index.resolvedRoot(physicalOld).path), LibraryModel.canonicalPath(new.path))
        XCTAssertEqual(LibraryModel.relocatedViewKey("library:folder:/Comics/Another", from: "/Comics/A", to: "/Comics/B"), "library:folder:/Comics/Another")
        XCTAssertEqual(LibraryModel.relocatedViewKey("library:folder:/Comics/A/Volume", from: "/Comics/A", to: "/Comics/B"), "library:folder:/Comics/B/Volume")
    }

    func testReplacementAtTheOldPathDoesNotReceiveTheRenamedOriginalsProgress() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("Original.cbz"), new = root.appendingPathComponent("Renamed.cbz")
        let oldState = CentralStore.stateURL(for: CentralStore.key(for: old)), newState = CentralStore.stateURL(for: CentralStore.key(for: new))
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: oldState); try? fm.removeItem(at: newState) }
        try Data("original".utf8).write(to: old)
        try JSONEncoder().encode(ComicState(lastPage: "4.jpg", lastIndex: 3, pageCount: 10, path: old.path)).write(to: oldState)
        let model = LibraryModel(rootFolders: [root], locationIndexURL: root.appendingPathComponent("index.json"))
        try await scan(model)
        try fm.moveItem(at: old, to: new)
        try Data("replacement".utf8).write(to: old)
        try await scan(model)
        XCTAssertEqual(CentralStore.loadState(forKey: CentralStore.key(for: new))?.lastIndex, 3)
        XCTAssertNil(CentralStore.loadState(forKey: CentralStore.key(for: old)))
        XCTAssertNil(model.comics.first(where: { $0.url.standardizedFileURL == old.standardizedFileURL })?.progress)
        XCTAssertEqual(model.comics.first(where: { $0.url.standardizedFileURL == new.standardizedFileURL })?.progress?.page, 4)
    }

}


@MainActor
final class OnlineServerLibraryTests: XCTestCase {
    private func fixture() -> (CollectionItem, SourcePlugin, RemoteComic) {
        let page = "https://fixture.invalid/series/" + UUID().uuidString
        let source = SourcePlugin(id: "phone-fixture", name: "Phone Fixture", version: "1", homepage: "https://fixture.invalid",
            description: nil, tags: nil, capabilities: ["browse", "read"], settings: nil,
            sourceURL: URL(string: page)!, fileName: "fixture.js", installedAt: Date(), enabled: true)
        let series = RemoteComic(id: "series", title: "The Series", description: nil, coverString: nil, series: nil,
            mirrors: [], format: nil, metadata: [:], sourceName: source.name, sourceID: source.id,
            pageString: page, opensCatalog: true)
        let issue = RemoteComic(id: "issue-1", title: "Issue 1", description: nil, coverString: nil, series: "The Series",
            mirrors: [], format: nil, metadata: [:], sourceName: source.name, sourceID: source.id,
            pageString: page + "/1", canRead: true)
        return (CollectionItem(remote: series), source, issue)
    }
    func testPhoneSeriesListsIssuesAndCoalescesPageRequestsWithoutOpeningDesktopReader() async throws {
        let (item, source, comic) = fixture()
        let collection = Collection(name: "Saved", items: [item])
        var pageLoads = 0
        let resources = ["1.jpg", "2.jpg"].map { PluginResourceRequest(url: URL(string: "https://fixture.invalid/" + $0)!,
            referrer: comic.pageURL, useBrowserCookies: true, pluginID: source.id) }
        let service = OnlineServerLibrary(collections: { [collection] }, plugins: { [source] }, catalog: { _, url in
            RemoteCatalog(name: "Series", sourceURL: url, comics: [comic], childCatalogs: [])
        }, pages: { _, _ in
            pageLoads += 1
            try await Task.sleep(for: .milliseconds(30))
            return resources
        })
        let root = try XCTUnwrap(service.address(for: item))
        let json = try await service.listing(root)
        let rows = try XCTUnwrap(json["comics"] as? [[String: Any]])
        let issueID = try XCTUnwrap(rows.first?["id"] as? String)
        XCTAssertTrue(issueID.hasPrefix("online-i-"))
        XCTAssertEqual(rows.first?["title"] as? String, "Issue 1")
        XCTAssertEqual(rows.first?["opensCatalog"] as? Bool, false)
        XCTAssertNil(rows.first?["pageString"], "Source URLs and cookie contexts stay on the Mac")
        async let first = service.pageInfo(issueID)
        async let second = service.pageInfo(issueID)
        let results = try await [first, second]
        XCTAssertEqual(results.compactMap { $0["count"] as? Int }, [2, 2])
        XCTAssertEqual(pageLoads, 1)
        let loaded = try await service.resources(issueID)
        XCTAssertEqual(loaded.1, resources)
        XCTAssertNil(CentralStore.loadState(forKey: CentralStore.key(for: comic.pageURL!)), "Browsing must not count as reading")
    }
    func testOnlinePhoneIDsRequireSavedMembershipAndEnabledReadableSource() async throws {
        let (item, source, comic) = fixture()
        var saved = [Collection(name: "Saved", items: [item])]
        var enabled = source
        let service = OnlineServerLibrary(collections: { saved }, plugins: { [enabled] }, catalog: { _, url in
            RemoteCatalog(name: "Series", sourceURL: url, comics: [comic], childCatalogs: [])
        }, pages: { _, _ in [PluginResourceRequest(url: URL(string: "https://fixture.invalid/1.jpg")!)] })
        let id = try XCTUnwrap(service.address(for: item))
        let list = try await service.listing(id)
        let issue = try XCTUnwrap((list["comics"] as? [[String: Any]])?.first?["id"] as? String)
        _ = try await service.pageInfo(issue)
        enabled.enabled = false
        XCTAssertNil(service.address(for: item))
        do { _ = try await service.pageInfo(issue); XCTFail("Disabled source must not serve cached pages") }
        catch OnlineServerLibrary.Failure.unsupported { }
        enabled.enabled = true
        saved = []
        do { _ = try await service.pageInfo(issue); XCTFail("Removing collection membership must revoke issued ids") }
        catch OnlineServerLibrary.Failure.unavailable { }
        do { _ = try await service.listing("online-https://unrelated.invalid/"); XCTFail("Arbitrary URLs cannot be proxied") }
        catch OnlineServerLibrary.Failure.unavailable { }
    }
    func testPhoneOnlineProgressPreservesBookmarksAndDoesNotQualifyBriefPreviews() async throws {
        let (item, source, comic) = fixture()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = RemoteReadingHistory(fileURL: folder.appendingPathComponent("history.json"))
        let key = comic.readingKey, file = CentralStore.stateURL(for: key)
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: file) }
        var initial = ComicState(chapters: ["bookmark"], chapterNames: ["bookmark": "Favorite"])
        initial.customCover = "chosen.jpg"; initial.readingQualified = false
        try JSONEncoder().encode(initial).write(to: file)
        let service = OnlineServerLibrary(collections: { [Collection(name: "Saved", items: [item])] }, plugins: { [source] }, catalog: { _, url in
            RemoteCatalog(name: "Series", sourceURL: url, comics: [comic], childCatalogs: [])
        }, pages: { _, _ in [PluginResourceRequest(url: URL(string: "https://fixture.invalid/1.jpg")!),
                            PluginResourceRequest(url: URL(string: "https://fixture.invalid/2.jpg")!)] }, history: history)
        let list = try await service.listing(try XCTUnwrap(service.address(for: item)))
        let id = try XCTUnwrap((list["comics"] as? [[String: Any]])?.first?["id"] as? String)
        try await service.saveProgress(id, index: 1, seconds: 3, visited: 1)
        let preview = try XCTUnwrap(CentralStore.loadState(forKey: key))
        XCTAssertEqual(preview.lastIndex, 1)
        XCTAssertEqual(preview.readingQualified, false)
        XCTAssertEqual(preview.chapters, initial.chapters)
        XCTAssertEqual(preview.chapterNames, initial.chapterNames)
        XCTAssertEqual(preview.customCover, "chosen.jpg")
        XCTAssertEqual(history.issues.first?.key, comic.pageURL?.absoluteString)
        try await service.saveProgress(id, index: 1, seconds: 31, visited: 1)
        XCTAssertEqual(CentralStore.loadState(forKey: key)?.readingQualified, true)
        let info = try await service.pageInfo(id)
        XCTAssertEqual((info["progress"] as? [String: Int])?["index"], 1)
        do { try await service.saveProgress(id, index: 2); XCTFail("Out-of-range progress must be rejected") }
        catch OnlineServerLibrary.Failure.invalidPage { }
    }
}
