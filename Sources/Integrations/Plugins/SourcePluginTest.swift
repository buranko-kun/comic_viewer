import Foundation
import AppKit

/// CLI fixture/live entry point, started by the app delegate after AppKit launches.
/// Fixtures are isolated; --plugin-live uses the browser session and plugin cache.
/// Add --pages --probe-images to verify every resolved reader image through the app transport.
enum SourcePluginTest {
    static var isRequested: Bool {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        if args.contains("--sharing-fixture") { return true }
        #endif
        return args.contains("--sourceplugintest") || args.contains("--plugin-fixtures") || args.contains("--plugin-live") || args.contains("--catalog-benchmark") || args.contains("--catalog-stream-benchmark")
    }

    #if DEBUG
    @MainActor private static var sharingFixture: ComicServer?
    @MainActor private static func runSharingFixture(output: URL) async throws {
        guard let rawHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] else {
            throw SourcePluginFixtureRunner.Failure("Sharing fixtures require an isolated profile")
        }
        let home = URL(fileURLWithPath: rawHome).resolvingSymlinksInPath()
        guard CentralStore.baseDir.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"),
              output.resolvingSymlinksInPath().path.hasPrefix(home.path + "/") else {
            throw SourcePluginFixtureRunner.Failure("Sharing fixture output must stay inside its isolated profile")
        }
        let book = home.appendingPathComponent("Books/Fixture")
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 6, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        guard let png = image.representation(using: .png, properties: [:]) else {
            throw SourcePluginFixtureRunner.Failure("Could not create sharing fixture page")
        }
        try png.write(to: book.appendingPathComponent("01.png"), options: .atomic)
        LibraryModel.shared.addFolder(book.deletingLastPathComponent())
        let server = ComicServer(secrets: SharingSecrets(persistent: false), listeningPort: 0)
        sharingFixture = server
        server.start()
        for _ in 0..<1000 {
            if server.isRunning || server.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard server.isRunning, let address = server.addresses.first else {
            throw SourcePluginFixtureRunner.Failure(server.lastError ?? "Sharing fixture has no LAN address")
        }
        let info: [String: Any] = ["url": "https://\(address):\(server.port)",
            "fingerprint": server.certificateFingerprint, "code": server.pairingCode]
        let bytes = try JSONSerialization.data(withJSONObject: info)
        try bytes.write(to: output, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        print("SHARING_FIXTURE_READY")
        Task {
            try? await Task.sleep(for: .seconds(600))
            sharingFixture?.stop()
            NSApplication.shared.terminate(nil)
        }
    }
    #endif

    @MainActor static func runIfRequested() async {
        guard isRequested else { return }
        setbuf(stdout, nil) // Keep fixture progress visible when output is piped.
        print("plugin tests: starting")
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            let args = ProcessInfo.processInfo.arguments
            #if DEBUG
            if let index = args.firstIndex(of: "--sharing-fixture"), args.count > index + 1 {
                try await runSharingFixture(output: URL(fileURLWithPath: args[index + 1]))
                return
            }
            #endif
            if let index = args.firstIndex(of: "--catalog-stream-benchmark"), args.count > index + 1 {
                let url = URL(fileURLWithPath: args[index + 1])
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: directory) }
                for pass in ["cold", "cached"] {
                    let began = ReaderPerformance.now()
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    var previews: [RemoteCatalog] = []
                    let catalog = try await LocalCatalogLoader.load(data, sourceURL: url, directory: directory) { preview in
                        previews.append(preview)
                        print("CATALOG_STREAM pass=\(pass) count=\(preview.comics.count) ready_ms=\(ReaderPerformance.milliseconds(since: began))")
                    }
                    let all = Dictionary(catalog.comics.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    guard previews.count == 2, previews[0].comics == Array(previews[1].comics.prefix(18)),
                          previews.allSatisfy({ $0.comics.allSatisfy { all[$0.id] == $0 } }) else {
                        throw SourcePluginFixtureRunner.Failure("Progressive shelf changed identities or first-screen entries")
                    }
                    print("CATALOG_STREAM pass=\(pass) complete=\(catalog.comics.count) ready_ms=\(ReaderPerformance.milliseconds(since: began))")
                }
            } else if let index = args.firstIndex(of: "--catalog-benchmark"), args.count > index + 1 {
                let url = URL(fileURLWithPath: args[index + 1])
                let began = ReaderPerformance.now()
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let readMS = ReaderPerformance.milliseconds(since: began)
                let parseStart = ReaderPerformance.now()
                let catalog = try JSONCatalogProvider.parse(data, sourceURL: url)
                let parseMS = ReaderPerformance.milliseconds(since: parseStart)
                let sortStart = ReaderPerformance.now()
                let display = DisplayCache().compute(base: catalog.comics, sort: .title, token: "benchmark")
                let sortMS = ReaderPerformance.milliseconds(since: sortStart)
                let sampleStart = ReaderPerformance.now()
                let sampled = RandomShelf().sample(catalog.comics)
                let sampleMS = ReaderPerformance.milliseconds(since: sampleStart)
                let cacheStart = ReaderPerformance.now()
                let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: cacheDirectory) }
                await CatalogSnapshotCache(directory: cacheDirectory).save(catalog, key: "benchmark")
                let cacheMS = ReaderPerformance.milliseconds(since: cacheStart)
                let encodeStart = ReaderPerformance.now()
                let encoded = try JSONEncoder().encode(catalog)
                print("CATALOG_BENCHMARK items=\(catalog.comics.count) read_ms=\(readMS) parse_ms=\(parseMS) sort_index_ms=\(sortMS) random_ms=\(sampleMS) sample_count=\(sampled.count) sorted_count=\(display.comics.count) snapshot_bytes=\(encoded.count) snapshot_encode_ms=\(ReaderPerformance.milliseconds(since: encodeStart)) cache_save_ms=\(cacheMS) random_ready_ms=\(readMS + parseMS + sampleMS)")
            } else if let index = args.firstIndex(of: "--plugin-live"), args.count > index + 2 {
                let scriptURL = URL(fileURLWithPath: args[index + 1])
                let script = try String(contentsOf: scriptURL, encoding: .utf8)
                let operation = args.contains("--pages") ? "pages" : "catalog"
                var options: [String: Any] = ["url": args[index + 2], "operation": operation,
                    "probeImages": args.contains("--probe-images"), "probeSample": args.contains("--probe-sample")]
                if let cached = args.firstIndex(of: "--cached-catalog"), args.count > cached + 1 { options["cachedCatalogFile"] = args[cached + 1] }
                try await SourcePluginFixtureRunner.runCase(options, script: script, sourceURL: scriptURL,
                    directory: scriptURL.deletingLastPathComponent(), live: true)
            } else if let index = args.firstIndex(of: "--plugin-fixtures"), args.count > index + 2 {
                try await SourcePluginFixtureRunner.run(
                    scriptURL: URL(fileURLWithPath: args[index + 1]),
                    suiteURL: URL(fileURLWithPath: args[index + 2]))
            } else if args.contains("--sourceplugintest") {
                try await SourcePluginFixtureRunner.smoke()
            } else {
                throw SourcePluginFixtureRunner.Failure("Usage: --plugin-fixtures <plugin.js> <suite.json>")
            }
            print("plugin tests: PASS")
            exit(0)
        } catch {
            fputs("plugin tests: FAIL: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

@MainActor
enum SourcePluginFixtureRunner {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func run(scriptURL: URL, suiteURL: URL) async throws {
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        guard let suite = try JSONSerialization.jsonObject(with: Data(contentsOf: suiteURL)) as? [String: Any],
              let cases = suite["cases"] as? [[String: Any]], !cases.isEmpty else {
            throw Failure("Fixture suite requires a nonempty cases array")
        }
        let directory = suiteURL.deletingLastPathComponent()
        for fixture in cases {
            let name = fixture["name"] as? String ?? "Unnamed fixture"
            print("RUN \(name)")
            do { try await runCase(fixture, script: script, sourceURL: scriptURL, directory: directory) }
            catch { throw Failure("\(name): \(error.localizedDescription)") }
            print("PASS \(name)")
        }
    }

    static func runCase(_ fixture: [String: Any], script: String, sourceURL: URL, directory: URL, live: Bool = false) async throws {
        let runtime = SourcePluginRuntime()
        let manifest = try await runtime.manifest(for: script)
        var plugin = SourcePlugin(id: manifest.id, name: manifest.name, version: manifest.version,
                                  homepage: manifest.homepage, description: manifest.description,
                                  tags: manifest.tags, capabilities: manifest.capabilities, settings: manifest.settings,
                                  sourceURL: sourceURL, fileName: "fixture.js", installedAt: Date(), enabled: true)
        plugin.apiVersion = manifest.apiVersion
        plugin.scriptHash = CentralStore.sha256(script)
        plugin.operationTimeoutSeconds = live ? manifest.operationTimeoutSeconds : 5
        guard let target = fixture["url"] as? String, let url = URL(string: target) else {
            throw Failure("Fixture requires url")
        }
        var responses = fixture["responses"] as? [String: [String: Any]] ?? [:]
        for (url, var response) in responses {
            if let file = response.removeValue(forKey: "file") as? String {
                response["body"] = try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            }
            responses[url] = response
        }
        let html: String
        if let file = fixture["htmlFile"] as? String {
            html = try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
        } else { html = fixture["html"] as? String ?? "<!doctype html><html><body></body></html>" }
        let responsesJSON = String(data: try JSONSerialization.data(withJSONObject: responses), encoding: .utf8)!
        let settingsJSON = String(data: try JSONSerialization.data(withJSONObject: fixture["settings"] as? [String: Any] ?? [:]), encoding: .utf8)!
        if !live { runtime.setFixture(pluginID: plugin.id, html: html, baseURL: url, responsesJSON: responsesJSON, settingsJSON: settingsJSON) }
        defer { runtime.clearFixture(pluginID: plugin.id) }
        let repeats = max(1, fixture["repeat"] as? Int ?? 1)
        var seed: RemoteCatalog?
        if let file = fixture["cachedCatalogFile"] as? String {
            let data = try Data(contentsOf: URL(fileURLWithPath: file, relativeTo: directory))
            if let snapshot = try? JSONDecoder().decode(CatalogSnapshotCache.Snapshot.self, from: data) {
                seed = snapshot.catalog
                if seed?.lastSyncedAt == nil { seed?.lastSyncedAt = snapshot.saved.timeIntervalSince1970 }
            } else { seed = try JSONDecoder().decode(RemoteCatalog.self, from: data) }
        }
        for _ in 0..<repeats {
            let output: [String: Any]
            do {
                switch fixture["operation"] as? String ?? "catalog" {
                case "pages":
                    let resources = try await runtime.pageResources(plugin: plugin, script: script, at: url)
                    output = ["pages": resources.map { $0.url.absoluteString }]
                    if live { print("Live pages: \(resources.count)") }
                    if live, fixture["probeImages"] as? Bool == true {
                        for (index, resource) in resources.enumerated() {
                            let probe = await PluginResourceTransport.probe(resource)
                            guard probe.success else {
                                throw Failure("Page \(index + 1) image probe failed: \(probe.message)")
                            }
                            print("Page \(index + 1): decoded image (\(probe.byteCount) bytes)")
                        }
                    }
                case "catalog":
                    var catalog = try await runtime.catalog(plugin: plugin, script: script, at: url,
                        refresh: live || fixture["refresh"] as? Bool == true, cachedCatalog: seed,
                        fullRefresh: fixture["fullRefresh"] as? Bool == true)
                    var visited = Set([url])
                    while !live, let next = catalog.continuationURL {
                        guard visited.insert(next).inserted else { throw Failure("Repeated continuation URL") }
                        catalog = catalog.merging(try await runtime.catalog(plugin: plugin, script: script, at: next, cachedCatalog: catalog))
                    }
                    seed = catalog
                    if live { print("Live catalog: \(catalog.comics.count) comics, \(catalog.comics.filter { $0.coverURL != nil }.count) covers, \(catalog.comics.reduce(0) { $0 + $1.mirrors.count }) mirrors") }
                    if live, let report = SourcePluginDiagnostics.shared.latestReport(for: plugin.id) {
                        for line in report.console {
                            guard let data = line.data(using: .utf8),
                                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                  event["type"] as? String == "catalog-update",
                                  let pages = event["pages"] as? Int, let added = event["added"] as? Int else { continue }
                            print("Live incremental update: \(pages) listing pages fetched, \(added) new catalog entries")
                        }
                    }
                    output = ["name": catalog.name, "comics": catalog.comics.map { comic -> [String: Any] in
                        ["title": comic.title, "cover": comic.coverURL?.absoluteString as Any? ?? NSNull(),
                         "link": comic.pageURL?.absoluteString as Any? ?? NSNull(),
                         "canRead": comic.canRead, "opensCatalog": comic.opensCatalog,
                         "mirrors": comic.mirrors.map(\.absoluteString), "hasMirrors": comic.hasMirrors,
                         "size": comic.size as Any? ?? NSNull(), "format": comic.format as Any? ?? NSNull()]
                    }, "catalogs": catalog.childCatalogs.map { ["name": $0.name, "url": $0.url.absoluteString] }]
                default: throw Failure("Unknown fixture operation")
                }
            } catch {
                if let expectedError = fixture["expectedError"] as? String,
                   error.localizedDescription.contains(expectedError) { return }
                throw error
            }
            if fixture["expectedError"] != nil { throw Failure("Expected operation to fail") }
            if let expected = fixture["expected"] { try match(expected, output, path: "$result") }
        }
        if let expected = fixture["requestCount"] as? Int {
            let requests = await runtime.fixtureRequestURLs(pluginID: plugin.id)
            guard requests.count == expected else { throw Failure("Expected \(expected) requests, got \(requests.count): \(requests)") }
        }
    }

    /// Object expectations are subsets; array expectations assert exact length and order.
    static func match(_ expected: Any, _ actual: Any, path: String) throws {
        if let object = expected as? [String: Any] {
            guard let actual = actual as? [String: Any] else { throw Failure("\(path): expected object") }
            for (key, value) in object {
                guard let found = actual[key] else { throw Failure("\(path).\(key): missing") }
                try match(value, found, path: path + "." + key)
            }
        } else if let array = expected as? [Any] {
            guard let actual = actual as? [Any], actual.count == array.count else { throw Failure("\(path): array length differs") }
            for index in array.indices { try match(array[index], actual[index], path: "\(path)[\(index)]") }
        } else {
            guard let lhs = expected as? NSObject, let rhs = actual as? NSObject, lhs == rhs else {
                throw Failure("\(path): expected \(expected), got \(actual)")
            }
        }
    }

    static func smoke() async throws {
        let script = """
        globalThis.ComicViewerSource = {
            manifest: {id:'fixture.smoke', name:'Smoke', version:'1'}, browseURL:'https://fixture.invalid/catalog',
            parseCatalog(context) { return {comics: [{id:'one', title:document.querySelector('h1').textContent,
                cover:'cover.jpg', link:'issue', canRead:true}], catalogs:[]}; },
            parsePages() { return {pages:['one.jpg','two.jpg','one.jpg']}; }
        };
        """
        try await runCase(["url": "https://fixture.invalid/catalog", "html": "<h1>Fixture comic</h1>",
                           "expected": ["comics": [["title": "Fixture comic", "cover": "https://fixture.invalid/cover.jpg"]]]],
                          script: script, sourceURL: URL(fileURLWithPath: "/fixture.js"), directory: URL(fileURLWithPath: "/tmp"))
    }
}
