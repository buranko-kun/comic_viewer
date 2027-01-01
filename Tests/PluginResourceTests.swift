import XCTest
import Swifter
@testable import ComicViewer

@MainActor
final class CompletedDownloadOpeningTests: XCTestCase {
    private actor MirrorFixture: FileTransferring {
        var attempts = 0
        func perform(from url: URL, title: String, destinationFolder: URL, referrer: URL?,
                     onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
            attempts += 1
            if attempts == 1 { throw URLError(.cannotConnectToHost) }
            let file = destinationFolder.appendingPathComponent("fixture.pdf")
            try Data("%PDF-".utf8).write(to: file)
            return file
        }
    }

    func testQueueRefillsOldestSlotAndCancelAllDoesNotRestart() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let services = DownloadManager.Services(
            offline: OfflineComicStore(directory: root.appendingPathComponent("offline")),
            destination: DownloadDestinationStore(defaults: defaults),
            libraryFolder: { _ in root }, rescan: {}, removed: { _, _ in },
            notify: { _ in }, resources: { _ in [] }, mirrors: { _ in [] })
        let queue = DownloadManager(defaults: defaults, services: services, transfers: MirrorFixture())
        let books = (1...5).map { item(title: "Issue \($0)") }
        for book in books { queue.download(book) }
        XCTAssertEqual(queue.status(forItem: books[2].id), .queued)
        queue.cancel(books[0].id)
        XCTAssertEqual(queue.status(forItem: books[2].id), .downloading(nil))
        XCTAssertEqual(queue.status(forItem: books[3].id), .queued)
        queue.cancelAll()
        XCTAssertEqual(queue.activeCount, 0)
        XCTAssertTrue(queue.jobs.isEmpty)
    }

    func testQueueRetriesNextMirrorAndPersistsOnlySuccess() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        var rescans = 0
        let services = DownloadManager.Services(
            offline: OfflineComicStore(directory: root.appendingPathComponent("offline")),
            destination: DownloadDestinationStore(defaults: defaults),
            libraryFolder: { _ in root }, rescan: { rescans += 1 }, removed: { _, _ in },
            notify: { _ in }, resources: { _ in [] },
            mirrors: { _ in ["https://one.example/book", "https://two.example/book"] })
        let transfers = MirrorFixture()
        let queue = DownloadManager(defaults: defaults, services: services, transfers: transfers)
        let book = item()
        queue.download(book)
        for _ in 0..<200 where queue.activeCount > 0 { try await Task.sleep(for: .milliseconds(5)) }
        let attempts = await transfers.attempts
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(rescans, 1)
        XCTAssertEqual(queue.status(forItem: book.id), .done)
        let restarted = DownloadManager(defaults: defaults, services: services, transfers: transfers)
        XCTAssertEqual(restarted.downloadedURL(for: book, libraryComics: [])?.lastPathComponent, "fixture.pdf")
    }

    func testRouterUsesInjectedDownloadRecords() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".cbz")
        try Data([0x50, 0x4b, 3, 4]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let manager = DownloadManager(defaults: defaults)
        let router = AppRouter(library: LibraryModel(rootFolders: []), downloads: manager)
        let book = item(title: suite)
        XCTAssertNil(router.downloadedURL(for: book))
        manager.recordCompletedDownload(file, forItem: book.id)
        XCTAssertEqual(router.downloadedURL(for: book)?.resolvingSymlinksInPath().path,
                       file.resolvingSymlinksInPath().path)
    }

    func testExtractedDownloadWrapperOpensItsContainedComic() throws {
        let suite = "CompletedDownloadOpeningTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wrapper = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = wrapper.appendingPathComponent("Book")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: wrapper) }
        let archive = nested.appendingPathComponent("issue.cbz")
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: archive)
        let manager = DownloadManager(defaults: defaults), comic = item()
        manager.recordCompletedDownload(wrapper, forItem: comic.id)
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: [])?.resolvingSymlinksInPath().path,
                       archive.resolvingSymlinksInPath().path)
        XCTAssertEqual(DownloadManager(defaults: defaults).downloadedURL(for: comic, libraryComics: [])?.resolvingSymlinksInPath().path,
                       archive.resolvingSymlinksInPath().path)
        // Real image folders and bundles of multiple books must retain their folder identity.
        let image = wrapper.appendingPathComponent("page.png")
        try Data([0]).write(to: image)
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: [])?.path, wrapper.path)
        try FileManager.default.removeItem(at: image)
        try Data([0]).write(to: nested.appendingPathComponent("another.cbz"))
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: [])?.path, wrapper.path)
    }

    private func item(title: String = "Downloaded fixture") -> CollectionItem {
        CollectionItem(remote: RemoteComic(id: UUID().uuidString, title: title, description: nil,
            coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
            sourceID: "fixture", pageString: "https://fixture.example/download"))
    }

    func testCompletedDestinationSurvivesQueueClearingAndRestartAndRequiresFile() throws {
        let suite = "CompletedDownloadOpeningTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data("%PDF-1.4\n%%EOF".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let manager = DownloadManager(defaults: defaults), comic = item()
        XCTAssertNil(manager.downloadedURL(for: comic, libraryComics: []))
        // A known older copy must not change a currently active download's action.
        manager.recordCompletedDownload(file, forItem: comic.id)
        XCTAssertTrue(manager.hasCompletedDownload(for: comic))
        manager.download(comic)
        XCTAssertFalse(manager.hasCompletedDownload(for: comic))
        XCTAssertEqual(manager.status(forItem: comic.id), .downloading(nil))
        XCTAssertNil(manager.downloadedURL(for: comic, libraryComics: []))
        manager.recordCompletedDownload(file, forItem: comic.id)
        XCTAssertEqual(manager.status(forItem: comic.id), .done)
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: []), file.standardizedFileURL)
        manager.cancel(comic.id)
        manager.clearFinished()
        XCTAssertTrue(manager.hasCompletedDownload(for: comic))
        let restarted = DownloadManager(defaults: defaults)
        XCTAssertTrue(restarted.hasCompletedDownload(for: comic))
        XCTAssertEqual(restarted.downloadedURL(for: comic, libraryComics: []), file.standardizedFileURL)
        var listingCard = comic
        listingCard.remoteComic?.opensCatalog = true
        XCTAssertEqual(restarted.downloadedURL(for: listingCard, libraryComics: []), file.standardizedFileURL)
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(restarted.downloadedURL(for: comic, libraryComics: []))
        XCTAssertTrue(restarted.hasCompletedDownload(for: comic))
        XCTAssertTrue(restarted.isUnavailableDownload(for: comic))
    }

    func testOlderLibraryDownloadsRequireUniqueLocalMatchAndPreserveCatalogActions() throws {
        let suite = "CompletedDownloadOpeningTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.pdf"), b = folder.appendingPathComponent("b.pdf")
        for file in [a, b] { try Data("%PDF-1.4\n%%EOF".utf8).write(to: file) }
        func local(_ url: URL) -> Comic {
            Comic(url: url, series: "Fixture", isArchive: true, coverURL: nil, pageCount: 0,
                  progress: nil, chapterCount: 0, metaTitle: "Downloaded fixture", tooltip: nil)
        }
        let manager = DownloadManager(defaults: defaults), comic = item()
        XCTAssertNil(manager.downloadedURL(for: comic, libraryComics: [local(a), local(b)]))
        var catalog = comic
        catalog.remoteComic?.opensCatalog = true
        XCTAssertNil(manager.downloadedURL(for: catalog, libraryComics: [local(a)]))
        var readable = comic
        readable.remoteComic?.canRead = true
        XCTAssertNil(manager.downloadedURL(for: readable, libraryComics: [local(a)]))
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: [local(a)]), a)
        XCTAssertTrue(manager.hasCompletedDownload(for: comic))
        // Once recovered, the exact destination takes priority over ambiguous future titles.
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: [local(a), local(b)]), a)
    }

    func testMissingDownloadsKeepLocationWhileUnavailable() async throws {
        let suite = "CompletedDownloadOpeningTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let manager = DownloadManager(defaults: defaults), comic = item()
        manager.recordCompletedDownload(file, forItem: comic.id)
        try FileManager.default.removeItem(at: file)
        let restored = DownloadManager(defaults: defaults)
        XCTAssertTrue(restored.hasCompletedDownload(for: comic))
        XCTAssertTrue(restored.isUnavailableDownload(for: comic))
        await manager.refreshCompletedDownloads()
        XCTAssertTrue(manager.hasCompletedDownload(for: comic))
        XCTAssertTrue(manager.isUnavailableDownload(for: comic))
        try Data([0]).write(to: file)
        await manager.refreshCompletedDownloads()
        XCTAssertFalse(manager.isUnavailableDownload(for: comic))
        XCTAssertEqual(manager.downloadedURL(for: comic, libraryComics: []), file.standardizedFileURL)
        manager.forgetCompletedDownload(for: comic)
        XCTAssertFalse(manager.hasCompletedDownload(for: comic))
    }
}

@MainActor
final class OfflineComicStoreTests: XCTestCase {
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=")!

    private func comic() -> RemoteComic {
        RemoteComic(id: UUID().uuidString, title: "Offline fixture", description: nil, coverString: nil,
                    series: "Fixture series", mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
                    sourceID: "fixture", pageString: "https://offline.example/issue/" + UUID().uuidString, canRead: true)
    }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func resources(_ count: Int) -> [PluginResourceRequest] {
        (0..<count).map { PluginResourceRequest(url: URL(string: "https://offline.example/page/\($0).png")!,
            referrer: URL(string: "https://offline.example/issue"), useBrowserCookies: true, pluginID: "fixture") }
    }

    func testPluginOpensThroughInjectedOfflineStoreAndHistory() async throws {
        let directory = root()
        let store = OfflineComicStore(directory: directory.appendingPathComponent("offline"))
        let history = RemoteReadingHistory(fileURL: directory.appendingPathComponent("history.json"))
        let model = AppModel(offlineStore: store, remoteHistory: history)
        let issue = comic(), image = png
        defer {
            model.cleanupTempDirs()
            try? FileManager.default.removeItem(at: CentralStore.stateURL(for: issue.readingKey))
            try? FileManager.default.removeItem(at: directory)
        }
        try await store.download(issue, resources: resources(2), fetch: { _ in image })
        let router = AppRouter(model: model, library: LibraryModel(remoteHistory: history, offlineStore: store, rootFolders: []))
        try await PluginComicOpener.open(issue, router: router, startIndex: 1)
        XCTAssertEqual(router.route, .reader)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(model.items.count, 2)
        XCTAssertEqual(history.issues.first?.readingKey, issue.readingKey)
        for _ in 0..<200 where model.isLoadingPage { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(model.current)
    }

    func testQueueUsesInjectedOfflineStoreAndRemovalEffects() async throws {
        let directory = root()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = OfflineComicStore(directory: directory)
        let issue = comic(), image = png
        try await store.download(issue, resources: resources(1), fetch: { _ in image })
        let entry = try XCTUnwrap(store.entry(for: issue))
        let expected = store.localPages(for: entry)
        var removed: [URL] = []
        var notices: [String] = []
        let services = DownloadManager.Services(
            offline: store, destination: DownloadDestinationStore(),
            libraryFolder: { _ in directory }, rescan: { XCTFail("Unexpected rescan") },
            removed: { item, pages in
                XCTAssertEqual(item.id, entry.id)
                XCTAssertTrue(store.entries.isEmpty)
                removed = pages
            },
            notify: { notices.append($0) },
            resources: { _ in [] }, mirrors: { _ in [] })
        let manager = DownloadManager(defaults: defaults, services: services)
        XCTAssertEqual(manager.jobs.map(\.id), [issue.id])
        manager.removeOffline(entry)
        XCTAssertTrue(manager.jobs.isEmpty)
        XCTAssertEqual(removed, expected)
        XCTAssertEqual(notices.count, 1)
    }

    func testCompleteDownloadPersistsOrderedPagesAndReadsWithoutNetwork() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineComicStore(directory: directory), issue = comic(), pages = resources(5), image = png
        var progress: [Int] = []
        try await store.download(issue, resources: pages, fetch: { request in
            let index = Int(request.url.deletingPathExtension().lastPathComponent)!
            // Finish in reverse-ish order to exercise indexed storage independently of completion.
            try await Task.sleep(for: .milliseconds((5 - index) * 5))
            return image + Data([UInt8(index)])
        }, onProgress: { done, total in XCTAssertEqual(total, 5); progress.append(done) })
        XCTAssertEqual(progress, [0, 1, 2, 3, 4, 5])
        let restarted = OfflineComicStore(directory: directory)
        let entry = try XCTUnwrap(restarted.entry(for: issue))
        XCTAssertEqual(restarted.entries.count, 1)
        let library = LibraryModel(offlineStore: restarted)
        XCTAssertEqual(SmartCollectionKind.offline.comics(in: library).map(\.url), [issue.pageURL!])
        let locals = restarted.localPages(for: entry)
        for index in pages.indices { XCTAssertEqual(try Data(contentsOf: locals[index]), image + Data([UInt8(index)])) }
        let reading = restarted.readingComic(for: entry)
        XCTAssertEqual(reading.url, issue.pageURL)
        XCTAssertEqual(reading.remotePages?.count, 5)
        let aliases = pages.map { PluginResourceRegistry.shared.boundURL(for: $0) }
        let source = ReaderPageSource.offline(pages: Dictionary(uniqueKeysWithValues: zip(aliases, locals)))
        XCTAssertFalse(source.isRemote)
        let loaded = await source.loadVisiblePage(primary: aliases[4], maxPixel: 32, cache: ImageCache())
        XCTAssertNotNil(loaded)
        XCTAssertEqual(source.localURL(for: aliases[4]), locals[4])
        XCTAssertEqual(CentralStore.key(for: reading.url), CentralStore.key(for: issue.pageURL!))
        let key = CentralStore.key(for: reading.url), stateURL = CentralStore.stateURL(for: CentralStore.key(for: reading.url))
        var state = ComicState()
        state.lastIndex = 2; state.lastPage = aliases[2].absoluteString; state.pageCount = 5
        state.chapters = [aliases[0].absoluteString]; state.chapterNames = [aliases[0].absoluteString: "Opening"]
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        let reader = ReaderSession()
        defer { reader.cancel(); try? FileManager.default.removeItem(at: stateURL) }
        reader.prepareForOpen(name: issue.title, remote: false)
        reader.setOfflinePages(Dictionary(uniqueKeysWithValues: zip(aliases, locals)))
        reader.beginComic(items: aliases, folder: nil, comicKey: key)
        XCTAssertEqual(reader.index, 2)
        XCTAssertEqual(reader.chapters, Set(state.chapters))
        XCTAssertEqual(reader.chapterNames, state.chapterNames)
    }

    func testFailureAndCancellationNeverPublishAndCleanPartialPages() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineComicStore(directory: directory), issue = comic()
        do {
            try await store.download(issue, resources: resources(4), fetch: { _ in Data("<html>verification</html>".utf8) })
            XCTFail("A challenge page must not become an offline image")
        } catch OfflineComicStore.StoreError.invalidImage {}
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        do {
            try await store.download(issue, resources: resources(4), fetch: { _ in throw CancellationError() })
            XCTFail("Cancellation must not publish an issue")
        } catch is CancellationError {}
        XCTAssertTrue(OfflineComicStore(directory: directory).entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testRemovalDeletesOnlySelectedIssueAndMissingPagesAreNotReady() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineComicStore(directory: directory), a = comic(), b = comic(), image = png
        for issue in [a, b] { try await store.download(issue, resources: resources(2), fetch: { _ in image }) }
        let first = try XCTUnwrap(store.entry(for: a)), second = try XCTUnwrap(store.entry(for: b))
        let firstFolder = store.folder(for: first), secondFolder = store.folder(for: second)
        try store.remove(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFolder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondFolder.path))
        XCTAssertEqual(OfflineComicStore(directory: directory).entries.map(\.id), [second.id])
        try FileManager.default.removeItem(at: store.localPages(for: second)[0])
        XCTAssertNil(store.entry(for: b))
        XCTAssertTrue(OfflineComicStore(directory: directory).entries.isEmpty)
    }

    func testDisplayAvailabilityRefreshesWithoutWeakeningOpenValidation() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineComicStore(directory: directory), issue = comic(), image = png
        try await store.download(issue, resources: resources(2), fetch: { _ in image })
        let entry = try XCTUnwrap(store.displayEntry(for: issue))
        XCTAssertEqual(store.coverURL(for: entry), store.localPages(for: entry).first)
        XCTAssertEqual(store.displayEntry(for: issue.pageURL!)?.id, entry.id)
        let revision = store.revision
        await store.refreshAvailability()
        XCTAssertEqual(store.revision, revision, "An unchanged availability refresh must not rebuild Home")
        try FileManager.default.removeItem(at: store.localPages(for: entry)[0])
        XCTAssertNil(store.entry(for: issue), "Opening always validates the actual files")
        await store.refreshAvailability()
        XCTAssertNil(store.displayEntry(for: issue))
        XCTAssertNil(store.displayEntry(for: issue.pageURL!))
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testProtectedTransportStoresOriginalImageBytes() async throws {
        let server = HttpServer(), image = png
        server["/page"] = { request in
            guard request.headers["cookie"]?.contains("fixture=allowed") == true,
                  request.headers["referer"]?.contains("/issue") == true else { return .raw(403, "Forbidden", [:], nil) }
            return .raw(200, "OK", ["Content-Type":"image/png"], { try $0.write(image) })
        }
        try server.start(0, forceIPv4: true); defer { server.stop() }
        let base = "http://127.0.0.1:\(try server.port())"
        let cookie = HTTPCookie(properties: [.name:"fixture", .value:"allowed", .domain:"127.0.0.1", .path:"/"])!
        let page = PluginResourceRequest(url: URL(string: base + "/page")!, referrer: URL(string: base + "/issue"), useBrowserCookies: true)
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineComicStore(directory: directory), issue = comic()
        try await store.download(issue, resources: [page], fetch: { try await PluginResourceTransport.data(for: $0, cookies: [cookie]) })
        let entry = try XCTUnwrap(store.entry(for: issue))
        XCTAssertEqual(try Data(contentsOf: store.localPages(for: entry)[0]), image)
        let manifest = try String(contentsOf: store.folder(for: entry).appendingPathComponent("manifest.json"))
        XCTAssertFalse(manifest.contains("allowed"))
    }
}

final class PluginResourceTests: XCTestCase {
    func testLegacyAndContextDecodeRoundTrip() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(PluginResourceRequest.self, from: Data("\"https://cdn.example/page.jpg\"".utf8))
        XCTAssertFalse(legacy.useBrowserCookies)
        let context = PluginResourceRequest(url: legacy.url, referrer: URL(string: "https://example/chapter")!, useBrowserCookies: true, pluginID: "sample")
        XCTAssertEqual(try decoder.decode(PluginResourceRequest.self, from: JSONEncoder().encode(context)), context)
        let minimal = try decoder.decode(PluginResourceRequest.self, from: Data("{\"url\":\"https://cdn.example/page.jpg\"}".utf8))
        XCTAssertEqual(minimal, legacy)
    }

    func testCacheIdentityIncludesSizeContextAndSession() {
        let url = URL(string: "https://cdn.example/page.jpg")!
        let publicRequest = PluginResourceRequest(url: url)
        var privateRequest = PluginResourceRequest(url: url, referrer: URL(string: "https://example/chapter"), useBrowserCookies: true, pluginID: "sample")
        XCTAssertNotEqual(publicRequest.cacheKey(maxPixel: 320), publicRequest.cacheKey(maxPixel: 640))
        XCTAssertNotEqual(publicRequest.cacheKey(maxPixel: 320), privateRequest.cacheKey(maxPixel: 320))
        let before = privateRequest.cacheKey(maxPixel: 320)
        XCTAssertEqual(before, privateRequest.cacheKey(maxPixel: 320))
        PluginResourceRegistry.shared.invalidateSession()
        XCTAssertNotEqual(before, privateRequest.cacheKey(maxPixel: 320))
        let publicBefore = publicRequest.cacheKey(maxPixel: 320)
        PluginResourceRegistry.shared.invalidateSession()
        XCTAssertEqual(publicBefore, publicRequest.cacheKey(maxPixel: 320))
        let firstPlugin = privateRequest.cacheKey(maxPixel: 320)
        privateRequest.pluginID = "other"
        XCTAssertNotEqual(firstPlugin, privateRequest.cacheKey(maxPixel: 320))
    }

    func testCookiesMatchDestinationDomainPathSecureAndExpiry() {
        let cookie = HTTPCookie(properties: [.name: "session", .value: "secret", .domain: ".example.com", .path: "/comic", .secure: "TRUE"])!
        XCTAssertTrue(PluginResourceTransport.cookieMatches(cookie, url: URL(string: "https://cdn.example.com/comic/1")!))
        XCTAssertFalse(PluginResourceTransport.cookieMatches(cookie, url: URL(string: "https://notexample.com/comic/1")!))
        XCTAssertFalse(PluginResourceTransport.cookieMatches(cookie, url: URL(string: "http://example.com/comic/1")!))
        XCTAssertFalse(PluginResourceTransport.cookieMatches(cookie, url: URL(string: "https://example.com/comics")!))
        let expired = HTTPCookie(properties: [.name: "old", .value: "secret", .domain: "example.com", .path: "/", .expires: Date(timeIntervalSince1970: 1)])!
        XCTAssertFalse(PluginResourceTransport.cookieMatches(expired, url: URL(string: "https://example.com/")!))
    }

    func testRequestRebuildNeverForwardsOriginCookieToUnrelatedHost() {
        let cookie = HTTPCookie(properties: [.name: "session", .value: "secret", .domain: "example.com", .path: "/"])!
        let resource = PluginResourceRequest(url: URL(string: "https://example.com/image")!, referrer: URL(string: "https://example.com/chapter?token=private#fragment"), useBrowserCookies: true)
        let transport = PluginResourceTransport(resource: resource, cookies: [cookie])
        XCTAssertNotNil(transport.request(for: resource.url).value(forHTTPHeaderField: "Cookie"))
        let redirect = transport.request(for: URL(string: "https://unrelated.com/image")!)
        XCTAssertNil(redirect.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(redirect.value(forHTTPHeaderField: "Referer"), "https://example.com/")
        XCTAssertNil(transport.request(for: URL(string: "http://example.com/image")!).value(forHTTPHeaderField: "Referer"))
    }

    func testHistoryDecodesOldRowsWithoutResourceContext() throws {
        let data = Data("[{\"key\":\"https://example/comic\",\"series\":\"A\",\"title\":\"B\",\"pages\":[\"https://example/page.jpg\"]}]".utf8)
        let issues = try JSONDecoder().decode([RemoteReadingHistory.ReadIssue].self, from: data)
        XCTAssertNil(issues[0].pageResources)
        XCTAssertEqual(issues[0].pages.count, 1)
    }
    func testRealHTTPImageAuthenticationRedirectAndDecode() async throws {
        let server = HttpServer()
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=")!
        server["/image"] = { request in
            guard request.headers["cookie"]?.contains("fixture=allowed") == true,
                  request.headers["referer"]?.contains("/chapter") == true else { return .raw(403, "Forbidden", [:], nil) }
            return .raw(200, "OK", ["Content-Type": "image/png"], { try $0.write(png) })
        }
        server["/redirect"] = { _ in .movedTemporarily("/image") }
        server["/broken"] = { _ in .raw(200, "OK", ["Content-Type": "image/png"], { try $0.write(Data("broken".utf8)) }) }
        try server.start(0, forceIPv4: true)
        defer { server.stop() }
        let base = "http://127.0.0.1:\(try server.port())"
        let cookie = HTTPCookie(properties: [.name: "fixture", .value: "allowed", .domain: "127.0.0.1", .path: "/"])!
        let request = PluginResourceRequest(url: URL(string: base + "/redirect")!,
            referrer: URL(string: base + "/chapter"), useBrowserCookies: true, pluginID: "fixture")
        let data = try await PluginResourceTransport.data(for: request, cookies: [cookie])
        XCTAssertEqual(data, png)
        do {
            _ = try await PluginResourceTransport.data(for: request, cookies: [])
            XCTFail("Unauthenticated image should fail")
        } catch PluginResourceError.http(let status) { XCTAssertEqual(status, 403) }
        do {
            _ = try await PluginResourceTransport.data(for: PluginResourceRequest(url: URL(string: base + "/broken")!))
            XCTFail("Invalid image should fail")
        } catch PluginResourceError.decode {}
    }

    func testBoundURLsPreserveTwoContextsForSameImage() {
        let url = URL(string: "https://cdn.example/cover.jpg")!
        let a = PluginResourceRequest(url: url, referrer: URL(string: "https://a.example/"), pluginID: "a")
        let b = PluginResourceRequest(url: url, referrer: URL(string: "https://b.example/"), pluginID: "b")
        let aURL = PluginResourceRegistry.shared.boundURL(for: a)
        let bURL = PluginResourceRegistry.shared.boundURL(for: b)
        XCTAssertNotEqual(aURL, bURL)
        XCTAssertEqual(PluginResourceRegistry.shared.request(for: aURL), a)
        XCTAssertEqual(PluginResourceRegistry.shared.request(for: bURL), b)
    }

}

@MainActor
final class DownloadRecoveryTests: XCTestCase {
    func testHTTPTransferReportsProgressBeforeCompletion() async throws {
        let server = HttpServer()
        let chunk = Data(repeating: 32, count: 128 * 1024)
        let prefix = Data("%PDF-1.4\n".utf8)
        let length = prefix.count + chunk.count * 16
        server["/progress"] = { _ in
            .raw(200, "OK", ["Content-Type": "application/pdf", "Content-Length": String(length)], { writer in
                try writer.write(prefix)
                for _ in 0..<16 {
                    try writer.write(chunk)
                    Thread.sleep(forTimeInterval: 0.03)
                }
            })
        }
        try server.start(0, forceIPv4: true)
        defer { server.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let progress = expectation(description: "Intermediate percentage delivered")
        progress.assertForOverFulfill = false
        _ = try await FileDownloadService().perform(from: URL(string: "http://127.0.0.1:\(try server.port())/progress")!,
            title: "Progress", destinationFolder: folder, referrer: nil, onProgress: { fraction in
                if let fraction, fraction > 0, fraction < 1 { progress.fulfill() }
            })
        await fulfillment(of: [progress], timeout: 2)

        let started = expectation(description: "Transfer running before cancellation")
        started.assertForOverFulfill = false
        let transfer = Task {
            try await FileDownloadService().perform(from: URL(string: "http://127.0.0.1:\(try server.port())/progress")!,
                title: "Cancelled", destinationFolder: folder, referrer: nil, onProgress: { fraction in
                    if let fraction, fraction > 0, fraction < 1 { started.fulfill() }
                })
        }
        await fulfillment(of: [started], timeout: 2)
        transfer.cancel()
        do {
            _ = try await transfer.value
            XCTFail("A cancelled transfer must not save a file")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testTruncatedHTTPResponseLeavesNoPartialOrPublishedFile() async throws {
        let server = HttpServer()
        server["/truncated"] = { _ in
            .raw(200, "OK", ["Content-Type": "application/pdf", "Content-Length": "1000000"], { writer in
                try writer.write(Data("%PDF-1.4\ninterrupted".utf8))
            })
        }
        try server.start(0, forceIPv4: true)
        defer { server.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            _ = try await FileDownloadService().perform(from: URL(string: "http://127.0.0.1:\(try server.port())/truncated")!,
                title: "Interrupted", destinationFolder: folder, referrer: nil, onProgress: { _ in })
            XCTFail("A truncated transfer must fail")
        } catch { }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testSignatureRejectsHTMLRegardlessOfSizeAndPreservesRealFormat() throws {
        XCTAssertEqual(try DownloadValidationError.archiveExtension(Data([0x50,0x4b,0x03,0x04] + Array(repeating: 0, count: 18))), "cbz")
        XCTAssertEqual(try DownloadValidationError.archiveExtension(Data([0x52,0x61,0x72,0x21,0x1a,0x07] + Array(repeating: 0, count: 8))), "cbr")
        XCTAssertEqual(try DownloadValidationError.archiveExtension(Data("%PDF-1.4".utf8)), "pdf")
        XCTAssertThrowsError(try DownloadValidationError.archiveExtension(Data(("<!doctype html>" + String(repeating: "x", count: 1_100_000)).utf8))) { error in
            XCTAssertTrue((error as? DownloadValidationError)?.needsBrowser == true)
        }
        XCTAssertThrowsError(try DownloadValidationError.archiveExtension(Data("not an archive".utf8)))
    }

    func testHTTPDownloadsRejectWebpageAndSaveSmallFileUsingDetectedExtension() async throws {
        let server = HttpServer()
        let pdf = Data("%PDF-1.4\n1 0 obj<</Type/Catalog>>endobj\n%%EOF".utf8)
        server["/book"] = { _ in .raw(200, "OK", ["Content-Type":"application/octet-stream"], { try $0.write(pdf) }) }
        server["/gate"] = { _ in .raw(200, "OK", ["Content-Type":"text/html"], { try $0.write(Data("<html>Log in</html>".utf8)) }) }
        server["/denied"] = { _ in .raw(403, "Forbidden", [:], nil) }
        try server.start(0, forceIPv4: true)
        defer { server.stop() }
        let base = "http://127.0.0.1:\(try server.port())"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try await FileDownloadService().perform(from: URL(string: base + "/book")!, title: "Small", destinationFolder: folder, referrer: nil, onProgress: { _ in })
        XCTAssertEqual(saved.pathExtension, "pdf")
        XCTAssertEqual(try Data(contentsOf: saved), pdf)
        for path in ["/gate", "/denied"] {
            do {
                _ = try await FileDownloadService().perform(from: URL(string: base + path)!, title: "Bad", destinationFolder: folder, referrer: nil, onProgress: { _ in })
                XCTFail("Gate must not be saved")
            } catch let error as DownloadValidationError { XCTAssertTrue(error.needsBrowser) }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }
}
