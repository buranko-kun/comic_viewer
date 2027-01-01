import XCTest
import AppKit
import SwiftUI
@testable import ComicViewer

/// JSON catalog decoding (relative-URL resolution, format support, forgiving metadata, child
/// catalogs), provider auto-selection, and `.txt` source parsing.
final class CatalogTests: XCTestCase {
    func testLocalCatalogRefreshReadsUpdatedManifestAndKeepsOriginalIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("catalog.json")
        let first = Data(#"{"name":"Local","comics":[{"title":"Book","cover":"cover.jpg","mirrors":["book.cbz"],"link":"details.html"}]}"#.utf8)
        try first.write(to: source, options: .atomic)
        let loaded = try await CatalogClient.catalog(at: source)
        XCTAssertEqual(loaded.comics, try JSONCatalogProvider.parse(first, sourceURL: source).comics)
        XCTAssertEqual(loaded.comics.first?.id, source.absoluteString + "#Book")
        try Data(#"{"name":"Local","comics":[{"title":"New book","mirrors":["new.cbz"]}]}"#.utf8).write(to: source, options: .atomic)
        let refreshed = try await CatalogClient.catalog(at: source)
        XCTAssertEqual(refreshed.comics.map(\.title), ["New book"])
        XCTAssertEqual(refreshed.sourceURL, source)
    }

    @MainActor
    func testHistoryRowOutsideToolbarAppliesSearchWithoutOutsideDismissal() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let field = SearchOutsideClickArea.AreaView(frame: NSRect(x: 200, y: 350, width: 300, height: 34))
        let regions = SearchDropdownClickRegions()
        field.regions = regions; field.active = true
        var query = "", dismissed = false, historyRequested = false
        field.dismiss = { dismissed = true }
        field.insideFieldClick = { historyRequested = true }
        content.addSubview(field)
        defer { field.stop() }
        let row = SearchDropdownClickRegion.RegionView(frame: NSRect(x: 200, y: 280, width: 300, height: 32))
        row.action = { query = "Batman: Year One" }
        content.addSubview(row)
        regions.views = [row]
        func click(_ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        field.active = false
        XCTAssertNotNil(field.handle(try click(NSPoint(x: 250, y: 365))))
        XCTAssertFalse(historyRequested)
        field.active = true
        XCTAssertNotNil(field.handle(try click(NSPoint(x: 250, y: 365))))
        XCTAssertTrue(historyRequested)
        XCTAssertFalse(dismissed)
        XCTAssertNil(field.handle(try click(NSPoint(x: 250, y: 295))))
        XCTAssertEqual(query, "Batman: Year One")
        XCTAssertFalse(dismissed)
        XCTAssertNotNil(field.handle(try click(NSPoint(x: 100, y: 100))))
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testBrowseBackRestoresNestedSearchAndScrollPosition() {
        let state = BrowseState()
        state.selectedSourceKey = "plugin:fixture"
        state.searchText = "Batman"; state.activeQuery = "Batman"
        state.windowStart = 400; state.windowCount = 800; state.anchorID = "batman-issue"
        state.resultsToken = "root-token"
        state.searchResults = []
        let catalog = RemoteCatalog(name: "Batman", sourceURL: URL(string: "https://fixture.invalid/batman")!,
            sourceID: "fixture", comics: [], childCatalogs: [])
        state.push(catalog)
        XCTAssertEqual(state.searchText, "")
        state.searchText = "Annual"; state.activeQuery = "Annual"; state.anchorID = "annual"
        state.push(catalog)
        XCTAssertNil(state.pop())
        XCTAssertEqual(state.searchText, "Annual")
        XCTAssertEqual(state.anchorID, "annual")
        XCTAssertNil(state.pop())
        XCTAssertEqual(state.searchText, "Batman")
        XCTAssertEqual(state.activeQuery, "Batman")
        XCTAssertEqual(state.resultsToken, "root-token")
        XCTAssertEqual(state.windowStart, 400)
        XCTAssertEqual(state.windowCount, 800)
        XCTAssertEqual(state.anchorID, "batman-issue")
    }

    @MainActor
    func testSavedSeriesReturnsToCollectionAndPreservesOnlineSession() {
        let state = BrowseState()
        state.searchText = "Superman"; state.activeQuery = "Superman"; state.anchorID = "superman"
        let catalog = RemoteCatalog(name: "Batman", sourceURL: URL(string: "https://fixture.invalid/batman")!,
            sourceID: "fixture", comics: [], childCatalogs: [])
        state.beginExternal(catalog, returningTo: .collections)
        XCTAssertEqual(state.selectedSourceKey, "plugin:fixture")
        XCTAssertEqual(state.pop(), .collections)
        XCTAssertEqual(state.searchText, "Superman")
        XCTAssertEqual(state.anchorID, "superman")
        XCTAssertTrue(state.stack.isEmpty)
    }

    func testSavedPluginSeriesRetainsActionAndLegacyFavoriteResolves() throws {
        var comic = RemoteComic(id: "series", title: "Absolute Batman", description: nil,
            coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture")
        comic.sourceID = "fixture"; comic.opensCatalog = true
        comic.pageString = "https://fixture.invalid/batman"
        let saved = CollectionItem(remote: comic)
        let decoded = try JSONDecoder().decode(CollectionItem.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.resolvedRemote(in: [])?.sourceID, "fixture")
        XCTAssertTrue(decoded.resolvedRemote(in: [])?.opensCatalog == true)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        legacy.removeValue(forKey: "remoteComic")
        let old = try JSONDecoder().decode(CollectionItem.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(old.resolvedRemote(in: [comic]), comic)
    }

    @MainActor
    func testSearchHistoryPersistsAndDeduplicates() throws {
        let suite = "ComicViewer.SearchTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = OnlineSearchHistory(defaults: defaults)
        history.record(" Batman "); history.record("Superman"); history.record("batman")
        XCTAssertEqual(history.recent, ["batman", "Superman"])
        XCTAssertEqual(OnlineSearchHistory(defaults: defaults).recent, history.recent)
        history.clear()
        XCTAssertTrue(OnlineSearchHistory(defaults: defaults).recent.isEmpty)
    }

    private let sourceURL = URL(string: "https://server.example/comics/index.json")!

    private let manifest = """
    {
      "name": "Sample Comics",
      "comics": [
        {
          "id": "dp-001",
          "title": "Deadpool 001",
          "description": "First issue.",
          "cover": "covers/dp-001.jpg",
          "series": "Deadpool",
          "mirrors": ["files/dp-001.cbz", "https://mirror.example/dp-001.cbz"],
          "metadata": { "year": 1993, "writer": "Nicieza" }
        },
        {
          "title": "Some Magazine 002",
          "url": "files/mag-002.pdf"
        }
      ],
      "catalogs": [ { "name": "Hulk", "url": "hulk/index.json" }, "spider-man/index.json" ]
    }
    """

    private func parsed() throws -> RemoteCatalog {
        try JSONCatalogProvider.parse(Data(manifest.utf8), sourceURL: sourceURL)
    }

    func testCatalogMetadata() throws {
        let cat = try parsed()
        XCTAssertEqual(cat.name, "Sample Comics")
        XCTAssertEqual(cat.comics.count, 2)
        XCTAssertEqual(cat.childCatalogs.count, 2)
    }

    func testRelativeURLResolutionAndFormat() throws {
        let dp = try parsed().comics[0]
        XCTAssertEqual(dp.title, "Deadpool 001")
        XCTAssertEqual(dp.series, "Deadpool")
        XCTAssertTrue(dp.isSupported)                          // cbz
        XCTAssertEqual(dp.resolvedFormat, "cbz")
        XCTAssertEqual(dp.coverURL?.absoluteString, "https://server.example/comics/covers/dp-001.jpg")
        XCTAssertEqual(dp.mirrors.first?.absoluteString, "https://server.example/comics/files/dp-001.cbz")
        XCTAssertEqual(dp.mirrors.count, 2)
        // Metadata coerces the numeric year to a string.
        XCTAssertEqual(dp.metadata["year"], "1993")
        XCTAssertEqual(dp.metadata["writer"], "Nicieza")
    }

    func testSingleMirrorAliasAndUnsupported() throws {
        let mag = try parsed().comics[1]
        XCTAssertEqual(mag.mirrors.first?.absoluteString, "https://server.example/comics/files/mag-002.pdf")
        XCTAssertFalse(mag.isSupported)                        // pdf
        XCTAssertEqual(mag.resolvedFormat, "pdf")
    }

    func testChildCatalogs() throws {
        let kids = try parsed().childCatalogs
        XCTAssertEqual(kids[0].name, "Hulk")
        XCTAssertEqual(kids[0].url.absoluteString, "https://server.example/comics/hulk/index.json")
        // Bare-string child: name derived from the file/folder.
        XCTAssertEqual(kids[1].url.absoluteString, "https://server.example/comics/spider-man/index.json")
    }

    func testProviderPicksJSONAndOPDS() {
        // A JSON payload routes to the JSON provider (starts with '{').
        XCTAssertTrue(looksLikeJSON("  \n{ \"name\": \"x\" }"))
        // An Atom payload does not.
        XCTAssertFalse(looksLikeJSON("<?xml version=\"1.0\"?><feed></feed>"))
    }

    func testTextSourceParsing() {
        let txt = """
        # my servers
        https://a.example/index.json

        Server B | https://b.example/catalog.json
        not-a-url
        ftp://c.example/x
        """
        let parsed = CatalogSourceStore.parseText(txt)
        XCTAssertEqual(parsed.count, 2)                        // comment/blank/invalid/ftp dropped
        XCTAssertEqual(parsed[0].name, "")
        XCTAssertEqual(parsed[0].url.absoluteString, "https://a.example/index.json")
        XCTAssertEqual(parsed[1].name, "Server B")
        XCTAssertEqual(parsed[1].url.absoluteString, "https://b.example/catalog.json")
    }

    /// Mirror of `CatalogClient.looksLikeJSON` (private) for the routing assertion above.
    private func looksLikeJSON(_ s: String) -> Bool {
        let ws: Set<Character> = [" ", "\t", "\n", "\r"]
        guard let first = s.first(where: { !ws.contains($0) }) else { return false }
        return first == "{" || first == "["
    }
}

@MainActor
final class ProgressiveCatalogTests: XCTestCase {
    func testLargeManifestKeepsStableIDsAndLoadsDetailsOnDemand() throws {
        let url = URL(string: "https://example.org/catalog.json")!
        let catalog = try JSONCatalogProvider.parse(fixture(5001), sourceURL: url)
        let db = try XCTUnwrap(catalog.comics.first?.database)
        XCTAssertEqual(catalog.comics.count, 5001)
        XCTAssertEqual(catalog.childCatalogs.first?.name, "Folder")
        XCTAssertEqual(Set(catalog.comics.map { $0.id }).count, 5001)
        XCTAssertEqual(db.metrics.reads, 0)
        for index in [511, 512, 4096, 5000] {
            let comic = catalog.comics[index]
            XCTAssertTrue(comic.id.hasSuffix("#" + String(index)))
            XCTAssertEqual(comic.metadata["year"], "2026")
            XCTAssertEqual(comic.coverURL?.lastPathComponent, "cover" + String(index) + ".jpg")
            XCTAssertEqual(comic.pageURL?.lastPathComponent, "book" + String(index))
            XCTAssertEqual(comic.mirrors.first?.lastPathComponent, String(index) + ".cbz")
            let saved = try JSONDecoder().decode(RemoteComic.self, from: JSONEncoder().encode(comic))
            XCTAssertNil(saved.database)
            XCTAssertEqual(saved, comic)
            XCTAssertNil(comic.standalone.database)
        }
        XCTAssertEqual(db.metrics.reads, 4)
        for comic in catalog.comics.prefix(256) { XCTAssertFalse(comic.mirrors.isEmpty) }
        XCTAssertEqual(db.metrics.cached, CatalogDatabase.capacity)
    }

    private func fixture(_ count: Int = 4500, titlePrefix: String = "Book") throws -> Data {
        // Metadata deliberately follows the large array. Escaped strings and nested mirrors
        // exercise framing without assuming a particular source's formatting or field order.
        let comics: [[String: Any]] = (0..<count).map { index in
            ["title": "\(titlePrefix) \(index % 19) \\\" [comics] 🦇", "cover": "cover\(index)",
             "link": "book\(index)", "mirrors": ["https://example.org/\(index).cbz?q={x}"],
             "metadata": ["year": 2026, "nested": ["a": [1, 2, 3]]]]
        }
        let body = try JSONSerialization.data(withJSONObject: comics, options: [.sortedKeys])
        var data = Data("{\"comics\":".utf8)
        data.append(body)
        data.append(Data(#", "name":"Streaming", "coverPre":"https://example.org/", "coverSuf":".jpg", "linkPre":"https://example.org/", "catalogs":[{"name":"Folder","url":"child.json"}]}"#.utf8))
        return data
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    func testSelectedSourceAvoidsOtherRootsAndCanReloadAfterRelease() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = CatalogSource(name: "One", url: dir.appendingPathComponent("one.json"))
        let two = CatalogSource(name: "Two", url: dir.appendingPathComponent("two.json"))
        try fixture(3).write(to: one.url)
        try fixture(5, titlePrefix: "Other").write(to: two.url)
        let aggregator = CatalogAggregator(cacheDirectory: dir.appendingPathComponent("cache"),
            sourceStore: CatalogSourceStore(sources: [one, two]), pluginStore: SourcePluginStore(baseDirectory: dir))
        await aggregator.loadSelected(two.id)
        XCTAssertNil(aggregator.catalog(forSourceKey: one.id))
        XCTAssertEqual(aggregator.comics.count, 5)
        XCTAssertFalse(aggregator.loadedOnce)
        await aggregator.loadSelected(one.id)
        XCTAssertEqual(aggregator.memoryStats.merged, 0)
        XCTAssertEqual(aggregator.comics.count, 8)
        XCTAssertEqual(aggregator.memoryStats.merged, 8)
        XCTAssertTrue(aggregator.releaseIdleCatalogs())
        XCTAssertEqual(aggregator.memoryStats.entries, 0)
        XCTAssertEqual(aggregator.memoryStats.merged, 0)
        await aggregator.loadSelected(two.id)
        XCTAssertEqual(aggregator.comics.count, 5)
    }

    func testFramingPreservesMetadataAfterArrayAndDuplicateIdentities() throws {
        let data = try fixture(300)
        let source = URL(fileURLWithPath: "/tmp/catalog-fixture.json")
        let complete = try JSONCatalogProvider.parse(data, sourceURL: source)
        let framing = try CatalogJSONFraming(data: data)
        for count in [0, 18, 256, 1000] {
            let prefix = try JSONCatalogProvider.parse(framing.prefix(count, from: data), sourceURL: source)
            XCTAssertEqual(prefix.comics, Array(complete.comics.prefix(count)))
            XCTAssertEqual(prefix.name, complete.name)
            XCTAssertEqual(prefix.childCatalogs, complete.childCatalogs)
        }
    }

    func testColdAndCachedShelvesGrowWithoutChangingFirstScreenOrDownloadLinks() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.json")
        let cache = directory.appendingPathComponent("startup")
        let data = try fixture()
        try data.write(to: file, options: .atomic)
        for _ in 0..<2 {
            var stages: [RemoteCatalog] = []
            var nextShelf: [RemoteComic] = []
            let full = try await LocalCatalogLoader.load(data, sourceURL: file, directory: cache,
                onNextStartupShelf: { comics in
                    XCTAssertEqual(stages.count, 2)
                    nextShelf = comics
                }) { stages.append($0) }
            XCTAssertEqual(stages.map { $0.comics.count }, [18, 200])
            XCTAssertEqual(stages[0].comics, Array(stages[1].comics.prefix(18)))
            XCTAssertEqual(full.comics.count, 4500)
            let expected = Dictionary(full.comics.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(nextShelf.count, 200)
            XCTAssertTrue(nextShelf.allSatisfy { expected[$0.id] == $0 })
            for stage in stages {
                XCTAssertEqual(Set(stage.comics.map(\.id)).count, stage.comics.count)
                for comic in stage.comics { XCTAssertEqual(comic, expected[comic.id]) }
                XCTAssertTrue(stage.childCatalogs.isEmpty)
            }
            let shelf = RandomShelf()
            XCTAssertEqual(shelf.sampleCatalog(full.comics, startup: stages[0].comics, scope: "source"), stages[0].comics)
            XCTAssertEqual(shelf.sampleCatalog(full.comics, startup: stages[1].comics, scope: "source"), stages[1].comics)
            shelf.reshuffle()
            let shuffled = shelf.sampleCatalog(full.comics, startup: stages[1].comics, scope: "source")
            XCTAssertEqual(shuffled.count, 200)
            XCTAssertEqual(shuffled, shelf.sample(full.comics))
        }
    }

    func testChangedOrCorruptStartupCacheNeverSuppliesStaleEntries() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.json")
        let cache = directory.appendingPathComponent("startup")
        let original = try fixture(300)
        try original.write(to: file, options: .atomic)
        _ = try await LocalCatalogLoader.load(original, sourceURL: file, directory: cache) { _ in }
        let changed = try fixture(300, titlePrefix: "Updated")
        try changed.write(to: file, options: .atomic)
        var stages: [RemoteCatalog] = []
        _ = try await LocalCatalogLoader.load(changed, sourceURL: file, directory: cache) { stages.append($0) }
        XCTAssertEqual(stages.count, 2)
        XCTAssertTrue(stages.flatMap(\.comics).allSatisfy { $0.title.hasPrefix("Updated") })
        try Data("corrupt".utf8).write(to: cache.appendingPathComponent(CentralStore.sha256(file.absoluteString) + ".json"))
        stages = []
        _ = try await LocalCatalogLoader.load(changed, sourceURL: file, directory: cache) { stages.append($0) }
        XCTAssertEqual(stages.map { $0.comics.count }, [18, 200])
    }

    func testCancellationAfterFirstScreenDoesNotPublishOrSaveFurtherStages() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.json")
        let cache = directory.appendingPathComponent("startup")
        let data = try fixture(300)
        try data.write(to: file)
        var counts: [Int] = []
        let task = Task {
            try await LocalCatalogLoader.load(data, sourceURL: file, directory: cache) { preview in
                counts.append(preview.comics.count)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await task.value; XCTFail("Cancelled loading must stop") }
        catch is CancellationError { }
        XCTAssertEqual(counts, [18])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testMalformedFramingIsRejected() {
        for json in [#"{"comics":[{"title":"A"},]}"#, #"{"comics":[{"title":"A"}]}garbage"#,
                     #"{"comics":[{"title":"A"]}"#, #"{"comics":[],"comics":[]}"#] {
            XCTAssertThrowsError(try CatalogJSONFraming(data: Data(json.utf8)))
        }
    }

    func testLateParseFailureNeverSavesPartialShelfAsComplete() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.json")
        let cache = directory.appendingPathComponent("startup")
        var entries: [[String: Any]] = (0..<4500).map { ["title": "Book \($0)"] }
        entries.append(["title": "Broken entry", "mirrors": 17])
        let data = try JSONSerialization.data(withJSONObject: ["comics": entries])
        try data.write(to: file)
        var counts: [Int] = []
        do {
            _ = try await LocalCatalogLoader.load(data, sourceURL: file, directory: cache) { counts.append($0.comics.count) }
            XCTFail("Full catalog validation must fail")
        } catch is DecodingError { }
        XCTAssertEqual(counts, [18, 200])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testSearchTypedDuringPreviewFindsEntriesWhenCompleteCatalogArrives() async throws {
        let data = try fixture(300)
        let source = URL(fileURLWithPath: "/tmp/stream-search.json")
        let full = try JSONCatalogProvider.parse(data, sourceURL: source)
        let cache = CatalogSearchCache()
        // The query targets a duplicate-title edition absent from this partial shelf.
        let query = full.comics[18].title
        let scope = "progressive"
        let partial = try await cache.search(comics: [full.comics[0]], scope: scope,
            revision: "preview", query: query, mode: .browse, mustReadOnly: false)
        XCTAssertTrue(partial.isEmpty)
        let completed = try await cache.search(comics: full.comics, scope: scope,
            revision: "complete", query: query, mode: .browse, mustReadOnly: false)
        XCTAssertTrue(completed.contains { $0.id == full.comics[18].id })
    }
}

final class CatalogRecoveryTests: XCTestCase {
    func testLargeLocalCatalogDoesNotCreateRedundantSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("catalog.json")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 20_000_001)
        try handle.close()
        let catalog = try JSONCatalogProvider.parse(Data(#"{"comics":[{"title":"Book","mirrors":["book.cbz"]}]}"#.utf8), sourceURL: source)
        let cache = CatalogSnapshotCache(directory: directory.appendingPathComponent("snapshots"))
        await cache.save(catalog, key: source.absoluteString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("snapshots").path))
        XCTAssertEqual(catalog.comics.first?.mirrors.first, directory.appendingPathComponent("book.cbz"))
        // Small local manifests retain snapshot recovery (e.g. an unavailable removable drive).
        try Data("{}".utf8).write(to: source)
        await cache.save(catalog, key: source.absoluteString)
        let recovered = await cache.load(key: source.absoluteString)
        XCTAssertEqual(recovered?.comics, catalog.comics)
    }

    func testSourceFailureDistinguishesBlockingLoginAndTimeout() {
        XCTAssertEqual(SourceFailure(id: "a", name: "A", detail: "HTTP 401").summary, "Login required")
        XCTAssertEqual(SourceFailure(id: "a", name: "A", detail: "HTTP 403").summary, "Site blocked access")
        XCTAssertEqual(SourceFailure(id: "a", name: "A", detail: "Source operation timed out.").summary, "Source timed out")
        XCTAssertEqual(SourceFailure(id: "a", name: "A", detail: "Invalid data").summary, "Request failed")
    }

    func testSnapshotsSurviveNewCacheInstanceAndIgnoreCorruption() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://example.org/catalog")!
        let catalog = try JSONCatalogProvider.parse(Data(#"{"name":"Saved","comics":[{"title":"Book","mirrors":["book.cbz"],"cover":"cover.jpg"}]}"#.utf8), sourceURL: url)
        await CatalogSnapshotCache(directory: directory).save(catalog, key: "source")
        let fresh = CatalogSnapshotCache(directory: directory)
        let loaded = await fresh.load(key: "source")
        XCTAssertEqual(loaded?.comics, catalog.comics)
        let other = await fresh.load(key: "other-script-version")
        XCTAssertNil(other)
        let file = directory.appendingPathComponent(CentralStore.sha256("source") + ".json")
        try Data("broken".utf8).write(to: file)
        let broken = await fresh.load(key: "source")
        XCTAssertNil(broken)
        let stale = CatalogSnapshotCache.Snapshot(saved: Date(timeIntervalSince1970: 1), catalog: catalog)
        try JSONEncoder().encode(stale).write(to: file)
        let expired = await fresh.load(key: "source")
        XCTAssertNil(expired)
        let baseline = await fresh.load(key: "source", allowStale: true)
        XCTAssertEqual(baseline?.comics, catalog.comics)
        XCTAssertEqual(baseline?.lastSyncedAt, 1)
    }

    func testIncrementalMergeReplacesChangedCardsWithoutDroppingUntouchedComics() throws {
        let url = URL(string: "https://fixture.invalid/catalog")!
        func card(_ id: String, _ title: String) -> RemoteComic {
            RemoteComic(id: id, title: title, description: nil, coverString: nil, series: nil,
                mirrors: [], format: nil, metadata: [:], sourceName: "Fixture")
        }
        let first = RemoteCatalog(name: "Saved", sourceURL: url, comics: [card("a", "Original"), card("b", "Untouched")],
            childCatalogs: [], lastSyncedAt: 100)
        let partial = RemoteCatalog(name: "Update", sourceURL: url, comics: [card("a", "Updated"), card("c", "New")],
            childCatalogs: [], continuationURL: url.appendingPathComponent("next"))
        let merged = first.merging(partial)
        XCTAssertEqual(merged.comics.map(\.title), ["Updated", "Untouched", "New"])
        XCTAssertEqual(merged.lastSyncedAt, 100)
        let complete = RemoteCatalog(name: "Update", sourceURL: url, comics: [], childCatalogs: [], lastSyncedAt: 200)
        XCTAssertEqual(merged.merging(complete).lastSyncedAt, 200)
    }
}

@MainActor
final class SavedCollectionOpeningTests: XCTestCase {
    private let url = URL(string: "https://fixture.invalid/series/saved")!
    private func plugin(enabled: Bool = true) -> SourcePlugin {
        SourcePlugin(id: "fixture", name: "Fixture", version: "1", homepage: "https://fixture.invalid",
                     description: nil, tags: nil, capabilities: ["browse", "read"], settings: nil,
                     sourceURL: url, fileName: "fixture.js", installedAt: Date(), enabled: enabled)
    }
    private func legacy(pluginID: String? = "fixture") throws -> CollectionItem {
        let object: [String: Any] = ["id": pluginID.map { "plugin:\($0)#saved-series" } ?? "manual-link",
            "kind": "online", "title": "Saved Series", "page": url.absoluteString,
            "source": "Fixture", "mirrors": [String](), "mustRead": false]
        return try JSONDecoder().decode(CollectionItem.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func issue() -> RemoteComic {
        RemoteComic(id: "plugin:fixture#issue-1", title: "Issue 1", description: nil, coverString: nil,
            series: "Saved Series", mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
            sourceID: "fixture", pageString: url.appendingPathComponent("1").absoluteString, canRead: true)
    }

    func testLegacySeriesResolvesItsOwnURLWithoutLoadingOrMatchingTheRoot() async throws {
        let item = try legacy()
        XCTAssertNil(item.remoteComic)
        XCTAssertEqual(item.savedPluginID, "fixture")
        let expected = RemoteCatalog(name: "Saved Series", sourceURL: url, sourceID: "fixture", comics: [issue()], childCatalogs: [])
        let action = try await CollectionOpening.resolve(item, candidates: [], plugins: [plugin()]) { source, target in
            XCTAssertEqual(source.id, "fixture")
            XCTAssertEqual(target, self.url)
            return expected
        }
        guard case .catalog(let catalog) = action else { return XCTFail("Legacy series must open inside the app") }
        XCTAssertEqual(catalog.comics.first?.id, issue().id)
        let router = AppRouter()
        router.route = .collections
        let prior = BrowseState.shared.stack
        defer { BrowseState.shared.stack = prior }
        PluginComicOpener.showCatalog(catalog, router: router, origin: .collections)
        XCTAssertEqual(router.route, .browse)
        XCTAssertEqual(BrowseState.shared.pop(), .collections)
    }

    func testLegacyReadableIssueUsesReaderWhenTheSourceReturnsNoSubcatalog() async throws {
        let action = try await CollectionOpening.resolve(legacy(), candidates: [], plugins: [plugin()]) { _, _ in
            RemoteCatalog(name: "Issue", sourceURL: self.url, comics: [], childCatalogs: [])
        }
        guard case .comic(let comic) = action else { return XCTFail("Expected an in-app readable issue") }
        XCTAssertTrue(comic.canRead)
        XCTAssertFalse(comic.opensCatalog)
        XCTAssertEqual(comic.sourceID, "fixture")
        XCTAssertEqual(comic.pageURL, url)
    }

    func testModernAndCachedActionsDoNotFetchAnotherCatalog() async throws {
        let modern = CollectionItem(remote: issue())
        var cached = issue()
        cached.pageString = url.absoluteString
        for (item, candidates) in [(modern, [RemoteComic]()), (try legacy(), [cached])] {
            let action = try await CollectionOpening.resolve(item, candidates: candidates, plugins: [plugin()]) { _, _ in
                XCTFail("Resolved actions should not fetch catalogs")
                throw CancellationError()
            }
            guard case .comic(let comic) = action else { return XCTFail("Expected the original action") }
            XCTAssertTrue(comic.canRead)
        }
    }

    func testMissingOrDisabledPluginsDoNotFallBackToTheBrowser() async throws {
        for installed in [[SourcePlugin](), [plugin(enabled: false)]] {
            do {
                _ = try await CollectionOpening.resolve(legacy(), candidates: [], plugins: installed) { _, _ in
                    XCTFail("Unavailable plugins must not be invoked")
                    throw CancellationError()
                }
                XCTFail("Expected a recoverable source error")
            } catch { XCTAssertTrue(error.localizedDescription.contains("source")) }
        }
    }

    func testOrdinaryWebsiteLinksRemainExplicitWebsiteActions() async throws {
        let action = try await CollectionOpening.resolve(legacy(pluginID: nil), candidates: [], plugins: []) { _, _ in
            XCTFail("A manual URL must not invoke a plugin")
            throw CancellationError()
        }
        guard case .website(let target) = action else { return XCTFail("Expected website action") }
        XCTAssertEqual(target, url)
    }

    func testSourceFailureAndCancellationDoNotNavigateOrOpenTheBrowser() async throws {
        do {
            _ = try await CollectionOpening.resolve(legacy(), candidates: [], plugins: [plugin()]) { _, _ in
                throw SourcePluginRuntime.PluginError.httpStatus(503)
            }
            XCTFail("Expected the source failure")
        } catch { XCTAssertTrue(error.localizedDescription.contains("503")) }
        let task = Task {
            try await CollectionOpening.resolve(legacy(), candidates: [], plugins: [plugin()]) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return RemoteCatalog(name: "Series", sourceURL: self.url, comics: [self.issue()], childCatalogs: [])
            }
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}

@MainActor
final class CollectionSaveAuditTests: XCTestCase {
    private let url = URL(string: "https://fixture.invalid/series/old")!
    private func source(_ id: String = "fixture", host: String = "fixture.invalid", read: Bool = true) -> SourcePlugin {
        SourcePlugin(id: id, name: "Fixture", version: "1", homepage: "https://\(host)/",
            description: nil, tags: nil, capabilities: read ? ["browse", "read"] : ["browse"], settings: nil,
            sourceURL: url, fileName: "fixture.js", installedAt: Date(), enabled: true)
    }
    private func legacy() throws -> CollectionItem {
        try JSONDecoder().decode(CollectionItem.self, from: JSONSerialization.data(withJSONObject:
            ["id": "old-slug", "kind": "online", "title": "User title", "page": url.absoluteString,
             "mirrors": [], "mustRead": true]))
    }
    func testOldSlugUsesTheUniqueReadableSourceWithoutRootCatalogLookup() async throws {
        let item = try legacy()
        XCTAssertNil(item.savedPluginID)
        let result = try await CollectionOpening.resolve(item, candidates: [], plugins: [source()]) { plugin, page in
            XCTAssertEqual(plugin.id, "fixture"); XCTAssertEqual(page, self.url)
            return RemoteCatalog(name: "Series", sourceURL: page, sourceID: plugin.id, comics: [],
                childCatalogs: [.init(name: "Volume", url: page.appendingPathComponent("volume"), sourceID: plugin.id)])
        }
        guard case .catalog = result else { return XCTFail("Legacy slug should stay in the app") }
    }
    func testHostRecoveryDoesNotGuessBetweenSourcesOrMatchDifferentDomains() throws {
        let item = try legacy()
        XCTAssertNil(item.openingPluginID(in: [source(), source("other")]))
        XCTAssertNil(item.openingPluginID(in: [source(host: "other-fixture.invalid")]))
        XCTAssertNil(item.openingPluginID(in: [source(host: "fixture.invalid.attacker.invalid")]))
        XCTAssertNil(item.openingPluginID(in: [source(read: false)]))
        XCTAssertEqual(item.openingPluginID(in: [source(), source("download", read: false)]), "fixture")
    }
    func testResavingRepairsLegacyActionAndPreservesUserDataAcrossReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root)
        let id = store.create(name: "Saved")
        let old = try legacy()
        store.add(old, to: id)
        let remote = RemoteComic(id: old.id, title: "Fresh source title", description: nil, coverString: nil,
            series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture", sourceID: "fixture",
            pageString: url.absoluteString, opensCatalog: true)
        let dragged = try XCTUnwrap(CollectionItem.fromDrag(CollectionItem(remote: remote).dragValue))
        store.add(dragged, to: id)
        store.reloadFromDisk()
        let saved = try XCTUnwrap(store.collection(id)?.items.first)
        XCTAssertEqual(store.collection(id)?.items.count, 1)
        XCTAssertEqual(saved.title, old.title)
        XCTAssertTrue(saved.mustRead)
        XCTAssertEqual(saved.remoteComic, remote)
        XCTAssertTrue(saved.remoteComic?.opensCatalog == true)
        XCTAssertEqual(saved.remoteComic?.sourceID, "fixture")
    }
    func testNewReaderAndSeriesCardsPersistTheirActionsFromEverySharedSavePayload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root), id = store.create(name: "Saved")
        for readable in [false, true] {
            let remote = RemoteComic(id: "plugin:fixture#\(readable)", title: "Saved", description: nil,
                coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
                sourceID: "fixture", pageString: url.absoluteString, opensCatalog: !readable, canRead: readable)
            let payload = try XCTUnwrap(CollectionItem.fromDrag(CollectionItem(remote: remote).dragValue))
            store.add(payload, to: id)
        }
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.map { $0.remoteComic?.canRead }, [false, true])
        XCTAssertEqual(store.collection(id)?.items.map { $0.remoteComic?.opensCatalog }, [true, false])
    }
}

extension CollectionSaveAuditTests {
    func testSavingCurrentPluginCardRepairsOldSlugWithoutDuplicatingOrLosingMembership() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root), id = store.create(name: "Saved")
        var old = try legacy(); old.source = "Fixture"
        store.add(old, to: id)
        let remote = RemoteComic(id: "plugin:fixture#current-id", title: "Fresh", description: nil,
            coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Fixture",
            sourceID: "fixture", pageString: url.absoluteString, opensCatalog: true)
        let current = CollectionItem(remote: remote)
        store.add(current, to: id)
        store.reloadFromDisk()
        XCTAssertEqual(store.collection(id)?.items.count, 1)
        XCTAssertEqual(store.collection(id)?.items.first?.id, old.id)
        XCTAssertEqual(store.collection(id)?.items.first?.title, old.title)
        XCTAssertTrue(store.collection(id)?.items.first?.mustRead == true)
        XCTAssertEqual(store.collection(id)?.items.first?.remoteComic, remote)
        XCTAssertTrue(store.contains(current, in: id))
        store.toggle(current, in: id)
        XCTAssertTrue(store.collection(id)?.items.isEmpty == true)
    }
    func testSharedDownloadPagesForDistinctVolumesAreNotMerged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(directory: root), id = store.create(name: "Volumes")
        for index in 1...2 {
            let remote = RemoteComic(id: "volume-\(index)", title: "Volume \(index)", description: nil,
                coverString: nil, series: nil, mirrors: [], format: nil, metadata: [:], sourceName: "Download catalog",
                pageString: url.absoluteString)
            store.add(CollectionItem(remote: remote), to: id)
        }
        XCTAssertEqual(store.collection(id)?.items.count, 2)
    }
}

@MainActor
final class CatalogOrderingTests: XCTestCase {
    func testMustReadSeriesShowsAllIssuesAndRestoresItsParentSection() throws {
        let name = "CatalogSectionNavigation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = BrowseState(defaults: defaults)
        state.selectedSourceKey = "rco"
        state.chooseSection(.mustRead)
        let catalog = RemoteCatalog(name: "Series", sourceURL: URL(string: "https://example.com/series")!,
                                    comics: [], childCatalogs: [])
        state.push(catalog)
        XCTAssertFalse(state.mustReadOnly, "Individual issues must not require their own curated flag")
        let reopened = BrowseState(defaults: defaults)
        reopened.selectedSourceKey = "rco"
        XCTAssertEqual(reopened.section, .mustRead)
        state.pop()
        XCTAssertEqual(state.section, .mustRead)
        state.chooseSection(.discover)
        state.push(catalog)
        state.chooseSort(.yearAsc)
        state.pop()
        XCTAssertEqual(state.section, .discover)
    }

    func testCatalogSectionsPersistIndependentlyAndKeepSearch() throws {
        let name = "CatalogSections-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = BrowseState(defaults: defaults)
        state.selectedSourceKey = "getcomics"
        state.searchText = "Grendel"
        state.windowStart = 400
        state.chooseSection(.mustRead)
        XCTAssertEqual(state.section, .mustRead)
        XCTAssertTrue(state.mustReadOnly)
        XCTAssertFalse(state.randomShelf.active)
        XCTAssertEqual(state.searchText, "Grendel")
        XCTAssertEqual(state.windowStart, 0)
        state.selectedSourceKey = "rco"
        XCTAssertEqual(state.section, .discover)
        state.chooseSection(.all)
        state.selectedSourceKey = "getcomics"
        XCTAssertEqual(state.section, .mustRead)
        let restored = BrowseState(defaults: defaults)
        restored.selectedSourceKey = "rco"
        XCTAssertEqual(restored.section, .all)
        restored.selectedSourceKey = "getcomics"
        XCTAssertEqual(restored.section, .mustRead)
        restored.chooseSection(.discover)
        XCTAssertFalse(restored.mustReadOnly)
        XCTAssertTrue(restored.randomShelf.active)
    }


    private func comic(_ title: String, metadata: [String: String] = [:]) -> RemoteComic {
        RemoteComic(id: title, title: title, description: nil, coverString: nil, series: nil,
                    mirrors: [], format: nil, metadata: metadata, sourceName: "Fixture")
    }

    func testBackgroundAlphabetPreparationMatchesLetterJumpsAndKeepsRandomSelectionStable() async {
        let items = (0..<1000).reversed().map { comic("Book \($0)") } + [comic("Alpha"), comic("Zebra")]
        let shelf = RandomShelf()
        let initial = shelf.sample(items)
        let cache = DisplayCache()
        let prepared = await cache.prepare(base: items, sort: .title, token: "fixture")
        let ordered = cache.compute(base: items, sort: .title, token: "fixture")
        XCTAssertEqual(prepared.comics, ordered.comics)
        XCTAssertEqual(prepared.letters, ordered.letters)
        let compact = await DisplayCache.shuffleLetters(base: items, sort: .title)
        XCTAssertEqual(compact, ordered.letters)
        for letter in prepared.letters {
            XCTAssertEqual(ordered.comics[letter.index].id, letter.id)
        }
        XCTAssertEqual(shelf.sample(items), initial)
        XCTAssertEqual(Set(initial.map(\.id)).count, 200)
        XCTAssertEqual(prepared.comics.first?.title, "Alpha")
        XCTAssertEqual(prepared.comics.last?.title, "Zebra")
    }

    func testDateSortUsesMonthAndKeepsUnknownDatesLastInBothDirections() {
        let items = [comic("Unknown"), comic("1977-07 · Vol.01 No.04"),
                     comic("Heavy Metal (Jan 2009).cbr"), comic("Heavy_Metal-1977-05-01X02-May.cbr"),
                     comic("Heavy Metal 1982 November.cbr"), comic("202605 upload on Archive.org")]
        let cache = DisplayCache()
        XCTAssertEqual(cache.compute(base: items, sort: .yearAsc, token: "fixture").comics.map(\.id),
                       [items[3], items[1], items[4], items[2], items[5], items[0]].map(\.id))
        XCTAssertEqual(cache.compute(base: items, sort: .yearDesc, token: "fixture").comics.map(\.id),
                       [items[2], items[4], items[1], items[3], items[5], items[0]].map(\.id))
    }

    func testPartialYearsFollowDatedIssuesAndFilenamePublicationYearBeatsNumericBookTitle() {
        let yearOnly = comic("1977 · Vol.01 No.06")
        let april = comic("1977-04 · Vol.01 No.01")
        let december = comic("1977-12 · Vol.01 No.09")
        let items = [yearOnly, april, december]
        let cache = DisplayCache()
        XCTAssertEqual(cache.compute(base: items, sort: .yearAsc, token: "partial").comics.map(\.id), [april, december, yearOnly].map(\.id))
        XCTAssertEqual(cache.compute(base: items, sort: .yearDesc, token: "partial").comics.map(\.id), [december, april, yearOnly].map(\.id))
        XCTAssertEqual(CatalogIssueDate.key(for: comic("Heavy Metal Presents - 1941 .cbr", metadata: ["filename": "Heavy Metal Presents/Heavy Metal Presents - 1941 (1979).cbr"])), 19790000)
        XCTAssertEqual(CatalogIssueDate.key(for: comic("1977 · Issue", metadata: ["filename": "Heavy_Metal-1977-09-01X06-September.cbr"])), 19770901)
    }

    func testPublicationMetadataAndFilenameDatesDoNotUseCollectionUploadIdentifier() {
        XCTAssertEqual(CatalogIssueDate.key(for: comic("Issue (2026 upload)", metadata: ["publication_date": "1985-04-01"])), 19850401)
        XCTAssertEqual(CatalogIssueDate.key(for: comic("Heavy Metal v26 No.2", metadata: ["filename": "2002/special/Heavy Metal v26 No.2.cbr", "identifier": "collection-1977-07"])), 20020000)
        XCTAssertEqual(CatalogIssueDate.key(for: comic("Special", metadata: ["year": "1999", "month": "September"])), 19990900)
        XCTAssertNil(CatalogIssueDate.key(for: comic("Undated", metadata: ["identifier": "uploaded-2026-05"])))
    }

    func testSortDisablesShuffleAndCatalogChoicesSurviveRelaunch() throws {
        let suite = "CatalogOrderingTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = BrowseState(defaults: defaults)
        state.selectedSourceKey = "heavy-metal"
        XCTAssertTrue(state.randomShelf.active)
        state.windowStart = 400; state.anchorID = "old"
        state.chooseSort(.yearAsc)
        XCTAssertFalse(state.randomShelf.active)
        XCTAssertEqual(state.windowStart, 0)
        XCTAssertNil(state.anchorID)
        let seed = state.randomShelf.seed
        state.toggleShuffle()
        XCTAssertTrue(state.randomShelf.active)
        XCTAssertNotEqual(state.randomShelf.seed, seed)
        state.toggleShuffle()
        XCTAssertFalse(state.randomShelf.active)
        XCTAssertEqual(state.sortMode, .yearAsc)
        state.selectedSourceKey = "other"
        XCTAssertEqual(state.sortMode, .title)
        XCTAssertTrue(state.randomShelf.active)
        state.chooseSort(.title) // Choosing the already selected sort must also disable shuffle.
        XCTAssertFalse(state.randomShelf.active)
        state.reshuffle()
        XCTAssertTrue(state.randomShelf.active)
        state.selectedSourceKey = "heavy-metal"
        XCTAssertEqual(state.sortMode, .yearAsc)
        XCTAssertFalse(state.randomShelf.active)
        let relaunched = BrowseState(defaults: defaults)
        relaunched.selectedSourceKey = "heavy-metal"
        XCTAssertEqual(relaunched.sortMode, .yearAsc)
        XCTAssertFalse(relaunched.randomShelf.active)
        relaunched.selectedSourceKey = "other"
        XCTAssertTrue(relaunched.randomShelf.active)
    }

    func testShuffleIsStableUntilExplicitlyReshuffledAndDoesNotLimitSortedCatalog() {
        let state = BrowseState()
        let items = (0..<489).map { comic("Issue \($0)") }
        let sample = state.randomShelf.sample(items).map(\.id)
        XCTAssertEqual(sample.count, 200)
        XCTAssertEqual(state.randomShelf.sample(items).map(\.id), sample)
        state.reshuffle()
        XCTAssertNotEqual(state.randomShelf.sample(items).map(\.id), sample)
        state.chooseSort(.title)
        XCTAssertEqual(DisplayCache().compute(base: items, sort: state.sortMode, token: "fixture").comics.count, 489)
        XCTAssertFalse(state.randomShelf.active)
    }
}

@MainActor
final class NativeSourcesSettingsTests: XCTestCase {
    final class Inputs { var url = ""; var pluginURL = ""; var actions: [String] = [] }
    private func pane(_ input: Inputs, count: Int = 1) -> NativeSourcesSettingsPane {
        let plugins = (0..<count).map { index in
            SourcePlugin(id: "fixture-\(index)", name: "Fixture \(index)", version: "1", homepage: nil,
                description: nil, tags: nil, capabilities: nil, settings: nil,
                sourceURL: URL(string: "https://fixture.invalid/source.js")!, fileName: "fixture.js", installedAt: .distantPast, enabled: true)
        }
        return NativeSourcesSettingsPane(sources: [], plugins: plugins,
            newURL: Binding(get: { input.url }, set: { input.url = $0 }),
            newPluginURL: Binding(get: { input.pluginURL }, set: { input.pluginURL = $0 }), note: nil,
            add: { input.actions.append("add") }, importText: {}, removeSource: { _ in },
            installURL: { input.actions.append("install") }, installFile: {}, togglePlugin: { _, _ in },
            develop: { input.actions.append($0.id) }, session: { _ in }, configure: { _ in },
            updatePlugin: { _ in }, removePlugin: { _ in })
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { self.descendants($0) } }
    private func window(_ scroll: NSScrollView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 300)
        window.contentMaxSize = NSSize(width: 700, height: 300)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
        window.contentView = container
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    func testLargeSourceListFillsThePaneAndScrollsWithoutRecreatingControls() throws {
        let coordinator = NativeSourcesSettingsPane.Coordinator(parent: pane(Inputs(), count: 40))
        let scroll = coordinator.makeView()
        let window = window(scroll)
        defer { window.close() }
        scroll.layoutSubtreeIfNeeded()
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, accuracy: 1)
        XCTAssertGreaterThan(document.frame.width, 650)
        XCTAssertGreaterThan(document.frame.height, 1000)
        let button = try XCTUnwrap(descendants(scroll).compactMap { $0 as? NSButton }.first { $0.toolTip == "Develop and test Fixture 0" })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        scroll.reflectScrolledClipView(scroll.contentView)
        coordinator.parent.note = "Updated"
        coordinator.update()
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 400, accuracy: 1)
        let after = descendants(scroll).compactMap { $0 as? NSButton }.first { $0.toolTip == button.toolTip }
        XCTAssertTrue(after === button)
    }

    func testEditingValidationAndNativeActionsKeepTheTextEditorAlive() throws {
        let input = Inputs()
        let coordinator = NativeSourcesSettingsPane.Coordinator(parent: pane(input))
        let scroll = coordinator.makeView()
        let window = window(scroll)
        defer { window.close() }
        let views = descendants(scroll)
        let field = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "https://server.example/catalog.json" })
        let add = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "Add" })
        XCTAssertFalse(add.isEnabled)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor())
        field.stringValue = "https://fixture.invalid/catalog.json"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(input.url, field.stringValue)
        XCTAssertTrue(add.isEnabled)
        coordinator.parent.note = "Message"
        coordinator.update()
        XCTAssertTrue(field.currentEditor() === editor)
        add.performClick(nil)
        let develop = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.toolTip == "Develop and test Fixture 0" })
        develop.performClick(nil)
        XCTAssertEqual(input.actions, ["add", "fixture-0"])
    }
}


final class NativeSettingsFormTests: XCTestCase {
    @MainActor
    func testEverySettingsPaneUsesAFullWidthNativeViewport() throws {
        let suite = "NativeSettingsPaneTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var expected = ["appearance", "reader", "library", "sources", "downloads", "storage", "backup", "sharing"]
        #if ENABLE_TORRENTS
        expected.append("torrents")
        #endif
        #if ENABLE_NOTION
        expected.append("notion")
        #endif
        XCTAssertEqual(SettingsView.availablePanes.map(\.id), expected)
        for pane in expected {
            defaults.set(pane, forKey: "settings.selectedPane")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: SettingsView()
                .appEnvironment(.shared)
                .defaultAppStorage(defaults))
            window.contentView = host; window.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.max { $0.frame.width < $1.frame.width }, pane)
            scroll.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(scroll.frame.width, 650, pane)
            XCTAssertEqual(scroll.documentView!.frame.width, scroll.contentView.bounds.width, accuracy: 1, pane)
            if FileManager.default.fileExists(atPath: "/tmp/comic-settings-snapshots"),
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/settings-tested-" + pane + ".png"))
            }
            window.close()
        }
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
    private func host(_ scroll: NSScrollView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 300); window.contentMaxSize = window.contentMinSize
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        scroll.frame = container.bounds; scroll.autoresizingMask = [.width, .height]; container.addSubview(scroll)
        window.contentView = container; window.orderFront(nil); container.layoutSubtreeIfNeeded()
        return window
    }
    func testNativeCustomRowsResizeWithoutReplacingTheScrollableList() throws {
        let coordinator = NativeSettingsForm.Coordinator(parent: NativeSettingsForm(title: "Fixture", rows: [
            .custom("list", height: 88, make: { NSView() }, update: { _ in })
        ]))
        let scroll = coordinator.makeView(); let window = host(scroll); defer { window.close() }
        scroll.layoutSubtreeIfNeeded()
        let custom = try XCTUnwrap(descendants(scroll).first { view in view.constraints.contains { $0.firstAttribute == .height && $0.constant == 88 } })
        XCTAssertEqual(custom.frame.height, 88, accuracy: 1)
        coordinator.parent.rows = [.custom("list", height: 280, make: { XCTFail("Existing list replaced"); return NSView() }, update: { _ in })]
        coordinator.update(); scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(custom.frame.height, 280, accuracy: 1)
        XCTAssertTrue(descendants(scroll).contains { $0 === custom })
    }

    func testNativeControlsWriteBindingsAndRespectDisabledActions() throws {
        var enabled = false; var selection = "a"; var text = ""; var actions = 0
        let coordinator = NativeSettingsForm.Coordinator(parent: NativeSettingsForm(title: "Fixture", rows: [
            .toggle("toggle", "Toggle", Binding(get: { enabled }, set: { enabled = $0 })),
            .choice("choice", "Choice", Binding(get: { selection }, set: { selection = $0 }), [("a", "First"), ("b", "Second")]),
            .field("secret", "Secret", Binding(get: { text }, set: { text = $0 }), secure: true),
            .button("disabled", "Disabled") { actions += 1 }.disabled(true)
        ]))
        let scroll = coordinator.makeView(); let window = host(scroll); defer { window.close() }
        let views = descendants(scroll)
        let toggle = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "toggle" })
        toggle.performClick(nil); XCTAssertTrue(enabled)
        let choice = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }.first)
        choice.selectItem(at: 1); choice.sendAction(choice.action, to: choice.target); XCTAssertEqual(selection, "b")
        let secret = try XCTUnwrap(views.compactMap { $0 as? NSSecureTextField }.first)
        secret.stringValue = "fixture"; coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: secret))
        XCTAssertEqual(text, "fixture")
        let disabled = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "disabled" })
        XCTAssertFalse(disabled.isEnabled); disabled.performClick(nil); XCTAssertEqual(actions, 0)
    }
    func testUpdatesPreserveEditorSelectionAndScrollWithDynamicRows() throws {
        var text = "first\nsecond"; var actions = 0
        let coordinator = NativeSettingsForm.Coordinator(parent: NativeSettingsForm(title: "Fixture", rows: [
            .editor("editor", "Trackers", Binding(get: { text }, set: { text = $0 })),
            .button("action", "Old action") { actions += 1 }
        ] + (0..<40).map { .note("row-\($0)", "A wrapping setting explanation that remains readable across the full viewport width.") }))
        let scroll = coordinator.makeView(); let window = host(scroll); defer { window.close() }
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.documentView!.frame.width, 700, accuracy: 1)
        XCTAssertGreaterThan(scroll.documentView!.frame.height, 1000)
        let editor = try XCTUnwrap(descendants(scroll).compactMap { $0 as? NSTextView }.first)
        editor.string = "new tracker"; editor.setSelectedRange(NSRange(location: 3, length: 2))
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        XCTAssertEqual(text, "new tracker")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
        coordinator.parent.rows[1] = .button("action", "New action") { actions += 10 }
        coordinator.parent.rows.append(.note("status", "Updated")); coordinator.update(); scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 400, accuracy: 1)
        XCTAssertTrue(descendants(scroll).contains { $0 === editor })
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 2))
        let action = try XCTUnwrap(descendants(scroll).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "action" })
        XCTAssertEqual(action.title, "New action"); action.performClick(nil); XCTAssertEqual(actions, 10)
    }
    func testStorageOutlinePreservesExpandedSeriesWhenContentsChange() throws {
        let scroll = NativeStorageOutline(frame: .zero)
        let item = NativeStorageItem(id: "comic", title: "Issue 1", path: "/fixture/issue.cbz", size: "1 MB")
        scroll.update(groups: [.init(id: "series", title: "Series", detail: "1 comic", items: [item])], reveal: { _ in }, delete: { _ in })
        let window = host(scroll); defer { window.close() }
        let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
        outline.expandItem(outline.item(atRow: 0))
        XCTAssertEqual(outline.numberOfRows, 2)
        scroll.update(groups: [.init(id: "series", title: "Renamed series", detail: "2 comics", items: [item, .init(id: "second", title: "Issue 2", path: "/fixture/2.cbz", size: "2 MB")])], reveal: { _ in }, delete: { _ in })
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertTrue(outline.isItemExpanded(outline.item(atRow: 0)))
    }
}

final class PreparedCatalogSearchTests: XCTestCase {
    private func comic(_ id: String, _ title: String, series: String? = nil,
                       description: String? = nil, metadata: [String: String] = [:], mustRead: Bool = false) -> RemoteComic {
        RemoteComic(id: id, title: title, description: description, coverString: nil, series: series,
            mirrors: [], format: nil, metadata: metadata, sourceName: "Fixture", mustRead: mustRead)
    }

    func testAutocompletePreservesOrderAndInvalidatesOnReplacement() async throws {
        let cache = CatalogSuggestions()
        let rows = ["Bat-Man", "Bat Man", "Absolute Batman"] + (1...12).map { "Batman \($0)" }
        let comics = rows.enumerated().map { comic(String($0.offset), $0.element) }
        for query in ["bat", "BAT"] {
            let hits = try await cache.matches(query, comics: comics, revision: "1")
            XCTAssertEqual(hits, ["Bat-Man", "Absolute Batman"] + (1...6).map { "Batman \($0)" })
        }
        let replaced = try await cache.matches("bat", comics: [comic("other", "Batgirl")], revision: "2")
        XCTAssertEqual(replaced, ["Batgirl"])
    }

    func testFastCatalogScoresMatchReferenceTiersAndUnicodeFallback() throws {
        let titles = ["", "bat", "bat man", "batman bat", "a bat", "batman", "acrobat",
                      "acrobat batman", "a batman bat", "aa aa aaa", "a a a a", "issue 17", "a b ac a b"]
        for title in titles {
            for query in ["", "bat", "man", "a", "aa", "a a", "a b", "17", "issue 1", "missing"] {
                XCTAssertEqual(CatalogSearchIndex.asciiScore(title: title, query: query),
                               SearchRank.score(normalizedTitle: title, normalizedQuery: query),
                               "title=\(title), query=\(query)")
            }
        }
        let index = try CatalogSearchIndex(comics: [comic("jp", "東京 — 第1巻"),
            comic("accent", "Café Noir"), comic("mixed", "El Niño — Batman")])
        for mode in [CatalogSearchIndex.Mode.browse, .unified] {
            XCTAssertEqual(try index.results(query: "東京", mode: mode).map(\.id), ["jp"])
            XCTAssertEqual(try index.results(query: "CAFE\u{301}", mode: mode).map(\.id), ["accent"])
            XCTAssertEqual(try index.results(query: "bat", mode: mode).map(\.id), ["mixed"])
        }
    }

    func testCatalogRankingKernelBenchmark() {
        let titles = (0..<20_000).map { "the amazing avengers armageddon issue \($0) 2026" }
        let queries = ["avengers armageddon", "issue 171", "amazing", "2026", "absent"]
        let start = ReaderPerformance.now()
        let expected = queries.map { query in
            titles.map { $0.contains(query) ? SearchRank.score(normalizedTitle: $0, normalizedQuery: query) : 10 }
        }
        let baseline = ReaderPerformance.milliseconds(since: start)
        let next = ReaderPerformance.now()
        let actual = queries.map { query in titles.map { CatalogSearchIndex.asciiScore(title: $0, query: query) } }
        let optimized = ReaderPerformance.milliseconds(since: next)
        XCTAssertTrue(actual == expected)
        print("CATALOG_RANK scores=100000 previous_ms=\(baseline) optimized_ms=\(optimized)")
    }

    func testPreparedSearchKeepsRankingFiltersAndModeSpecificMatches() throws {
        let comics = [comic("metadata", "Metadata note", metadata: ["hero": "Thor"], mustRead: true),
            comic("substring", "Authority"), comic("series", "Thunder God", series: "Thor"),
            comic("word", "The Mighty Thor", mustRead: true), comic("prefix", "Thor Annual"),
            comic("description", "Description note", description: "Thor"), comic("exact", "Thor")]
        let index = try CatalogSearchIndex(comics: comics)
        XCTAssertEqual(try index.results(query: "thor", mode: .browse).map(\.id),
            ["exact", "prefix", "word", "substring", "series", "metadata", "description"])
        XCTAssertEqual(try index.results(query: "thor", mode: .unified).map(\.id),
            ["exact", "prefix", "word", "substring", "series"])
        XCTAssertEqual(try index.results(query: "thor", mode: .browse, mustReadOnly: true).map(\.id), ["word", "metadata"])
        XCTAssertTrue(try index.results(query: "---", mode: .browse).isEmpty)
        let punctuation = try CatalogSearchIndex(comics: [comic("punctuation", "Avengers: Armageddon")])
        XCTAssertEqual(try punctuation.results(query: "avengers armageddon", mode: .unified).map(\.id), ["punctuation"])
    }

    func testCacheReusesRevisionsReplacesChangedComicsAndStaysBounded() async throws {
        let cache = CatalogSearchCache(capacity: 2)
        let comics = [comic("fixture", "Thor")]
        _ = try await cache.search(comics: comics, scope: "a", revision: "1", query: "thor", mode: .browse)
        _ = try await cache.search(comics: comics, scope: "a", revision: "1", query: "th", mode: .unified)
        let warmCount = await cache.buildCount
        XCTAssertEqual(warmCount, 1)
        let changed = try await cache.search(comics: [comic("fixture", "Iron Man")], scope: "a", revision: "2", query: "thor", mode: .browse)
        XCTAssertTrue(changed.isEmpty)
        for scope in ["b", "c"] {
            _ = try await cache.search(comics: comics, scope: scope, revision: "1", query: "thor", mode: .browse)
        }
        let count = await cache.cachedCatalogCount
        XCTAssertEqual(count, 2)
        await cache.releaseIndexes()
        let remaining = await cache.cachedCatalogCount
        XCTAssertEqual(remaining, 0)
    }

    func testCancelledSearchDoesNotBuildOrPublishAnIndex() async throws {
        let cache = CatalogSearchCache()
        let comics = [comic("fixture", "Thor")]
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await cache.search(comics: comics, scope: "a", revision: "1", query: "thor", mode: .browse)
        }
        do { _ = try await request.value; XCTFail("Cancelled searches must stop") }
        catch is CancellationError {}
        let count = await cache.buildCount
        XCTAssertEqual(count, 0)
    }

    func testPreparedSearchMatchesLegacyResultsAndMeasuresRepeatedQueries() throws {
        let comics = (0..<20_000).map { comic("issue-\($0)", "The Amazing Avengers: Armageddon — Issue \($0) (2026)") }
        let queries = ["avengers armageddon", "issue 171", "amazing", "2026", "absent"]
        let legacyStart = ReaderPerformance.now()
        let expected = queries.map { query -> [String] in
            let nq = SearchRank.normalize(query)
            return comics.filter { SearchRank.matches($0.title, normalizedQuery: nq) }
                .map { (comic: $0, score: SearchRank.score($0.title, normalizedQuery: nq)) }
                .sorted { a, b in
                    if a.score != b.score { return a.score > b.score }
                    if a.comic.title.count != b.comic.title.count { return a.comic.title.count < b.comic.title.count }
                    return a.comic.title.localizedStandardCompare(b.comic.title) == .orderedAscending
                }.map { $0.comic.id }
        }
        let legacyMS = ReaderPerformance.milliseconds(since: legacyStart)
        let buildStart = ReaderPerformance.now()
        let index = try CatalogSearchIndex(comics: comics)
        let buildMS = ReaderPerformance.milliseconds(since: buildStart)
        let searchStart = ReaderPerformance.now()
        let actual = try queries.map { try index.results(query: $0, mode: .browse).map(\.id) }
        let warmMS = ReaderPerformance.milliseconds(since: searchStart)
        XCTAssertEqual(actual, expected)
        print("UI_CATALOG_20000_5_QUERIES legacy_ms=\(legacyMS) index_build_ms=\(buildMS) warm_ranked_ms=\(warmMS)")
    }
}
