import Foundation
import Swifter

/// A comic resolved from an id, safe to pass to the off-main server threads.
private struct ResolvedComic {
    let path: String
    let isArchive: Bool
}

/// Registers the LAN HTTP API on a Swifter server. Handlers run off the main actor, so anything
/// touching main-actor state (LibraryModel, CollectionStore) is fetched via `onMainSync`; image
/// decoding and archive extraction run directly on the server thread (those APIs are nonisolated).
enum ComicServerAPI {
    static func register(on s: HttpServer, sharing: SharingLibrary,
                         pair: @escaping @MainActor (String, String) -> String?) {
        s["/api/ping"] = { _ in
            jsonResponse(["name": ComicServer.appName, "version": ComicServer.version])
        }

        s.POST["/api/pair"] = { req in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(req.body)) as? [String: Any],
                  let code = obj["code"] as? String else {
                return .raw(400, "Bad Request", ["Content-Length": "0"], nil)
            }
            guard let token = onMainSync({
                pair(code.trimmingCharacters(in: .whitespacesAndNewlines), obj["deviceName"] as? String ?? "Device")
            }) else {
                return .raw(401, "Unauthorized", ["Content-Length": "0"], nil)
            }
            return jsonResponse([
                "token": token,
                "name": ComicServer.appName,
                "version": ComicServer.version
            ])
        }

        s["/api/library"] = { req in
            let dir = req.queryParams.first { $0.0 == "dir" }?.1
            if let dir, OnlineServerLibrary.isOnlineID(dir) {
                do { return jsonResponse(try onMainAsync { try await sharing.online.listing(dir) }) }
                catch { return onlineServerError(error) }
            }
            guard let json = onMainSync({ libraryJSON(sharing: sharing, dirToken: dir) }) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            return jsonResponse(json)
        }

        s["/api/comic/:id/pages"] = { req in
            guard let id = req.params[":id"] else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            if OnlineServerLibrary.isOnlineID(id) {
                do { return jsonResponse(try onMainAsync { try await sharing.online.pageInfo(id) }) }
                catch { return onlineServerError(error) }
            }
            guard let rc = resolve(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            let count = PageIndex.shared.pageCount(forComicPath: rc.path, isArchive: rc.isArchive)
            var json: [String: Any] = ["count": count]
            // Read the resume position straight from the state file (immediate; no rescan needed).
            if let st = CentralStore.loadState(forKey: CentralStore.key(for: URL(fileURLWithPath: rc.path))),
               let i = st.lastIndex, let c = st.pageCount {
                json["progress"] = ["index": i, "count": c]
            }
            return jsonResponse(json)
        }

        s["/api/comic/:id/page/:n"] = { req in
            guard let id = req.params[":id"], let ns = req.params[":n"], let n = Int(ns) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            let w = Int(req.queryParams.first { $0.0 == "w" }?.1 ?? "") ?? 1600
            let maxPixel = max(200, min(w, 4000))
            if OnlineServerLibrary.isOnlineID(id) {
                do { return .ok(.data(try onMainAsync { try await sharing.online.image(id, page: n, maxPixel: maxPixel) }, contentType: "image/jpeg")) }
                catch { return onlineServerError(error) }
            }
            guard let rc = resolve(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            // Streams just this page out of the archive (extract-on-demand), not the whole book.
            guard let data = PageIndex.shared.withPageFile(forComicPath: rc.path, isArchive: rc.isArchive, index: n, {
                ServerImage.jpegData(from: $0, maxPixel: maxPixel)
            })
            else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            return .ok(.data(data, contentType: "image/jpeg"))
        }

        s["/api/comic/:id/thumb"] = { req in
            guard let id = req.params[":id"] else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            if OnlineServerLibrary.isOnlineID(id) {
                do { return .ok(.data(try onMainAsync { try await sharing.online.image(id, page: nil, maxPixel: 600) }, contentType: "image/jpeg")) }
                catch { return onlineServerError(error) }
            }
            guard let rc = resolve(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            guard let data = PageIndex.shared.withPageFile(forComicPath: rc.path, isArchive: rc.isArchive, index: 0, {
                ServerImage.jpegData(from: $0, maxPixel: 600)
            })
            else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            return .ok(.data(data, contentType: "image/jpeg"))
        }

        s["/api/collections"] = { _ in jsonResponse(onMainSync { collectionsJSON(sharing) }) }

        s.POST["/api/comic/:id/progress"] = { req in
            guard let id = req.params[":id"] else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            guard let obj = try? JSONSerialization.jsonObject(with: Data(req.body)) as? [String: Any],
                  let index = obj["index"] as? Int else { return .raw(400, "Bad Request", ["Content-Length": "0"], nil) }
            if OnlineServerLibrary.isOnlineID(id) {
                do {
                    try onMainAsync { try await sharing.online.saveProgress(id, index: index,
                        seconds: max(0, obj["readingSeconds"] as? Double ?? 0), visited: max(0, obj["visitedPages"] as? Int ?? 0),
                        clientID: obj["clientID"] as? String, sequence: (obj["sequence"] as? NSNumber)?.int64Value, sharing: sharing) }
                    return jsonResponse(["ok": true])
                } catch { return onlineServerError(error) }
            }
            guard let rc = resolve(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            let pages = PageIndex.shared.pages(forComicPath: rc.path, isArchive: rc.isArchive)
            guard pages.indices.contains(index) else { return .raw(400, "Bad Request", ["Content-Length": "0"], nil) }
            // `pages` here are entry URLs (no extraction) — just their filenames for the resume key.
            do {
                try onMainAsync {
                    let key = CentralStore.key(for: URL(fileURLWithPath: rc.path))
                    _ = try ServerProgress.commit(key: key, index: index, count: pages.count,
                        lastPage: PageIndex.shared.pageKey(forComicPath: rc.path, isArchive: rc.isArchive, index: index) ?? pages[index].lastPathComponent,
                        seconds: max(0, obj["readingSeconds"] as? Double ?? 0),
                        visited: max(0, obj["visitedPages"] as? Int ?? 0),
                        clientID: obj["clientID"] as? String, sequence: (obj["sequence"] as? NSNumber)?.int64Value, sharing: sharing)
                }
            } catch { return .raw(500, "Progress could not be saved", ["Content-Length": "0"], nil) }
            return jsonResponse(["ok": true])
        }
    }

    // MARK: - Main-actor data snapshots

    /// Library level as JSON, mirroring `LibraryModel.entries(at:)`. `dirToken` must resolve to a
    /// folder under a scanned root (else nil → 404), preventing arbitrary directory listing.
    @MainActor private static func libraryJSON(sharing: SharingLibrary, dirToken: String?) -> [String: Any]? {
        let library = sharing.library()
        var dir: URL?
        if let token = dirToken, let path = decodePath(token) {
            let u = URL(fileURLWithPath: path).standardizedFileURL
            guard library.folders.contains(where: { u.path.hasPrefix($0.standardizedFileURL.path) })
            else { return nil }
            dir = u
        }
        let entries = library.entries(at: dir)
        let groups = entries.groups.map { g -> [String: Any] in
            ["id": encodePath(g.url.path), "name": g.name, "count": g.count]
        }
        let comics = entries.comics.map { c -> [String: Any] in
            var d: [String: Any] = ["id": encodePath(c.url.path), "title": c.title,
                                    "isArchive": c.isArchive, "pageCount": c.pageCount]
            if let p = c.progress { d["progress"] = ["index": p.page - 1, "count": p.count] }
            return d
        }
        return ["groups": groups, "comics": comics, "scanning": library.isScanning]
    }

    @MainActor private static func collectionsJSON(_ sharing: SharingLibrary) -> [String: Any] {
        let cols = sharing.collections().map { col -> [String: Any] in
            let items = col.items.map { item -> [String: Any] in
                var d: [String: Any] = ["id": item.id, "title": item.title, "kind": item.kind.rawValue]
                if let c = item.cover { d["cover"] = c }
                if item.mustRead { d["mustRead"] = true }
                // Library items are addressable by the same encoded path as /api/library.
                if item.kind == .library, let p = item.path { d["comicId"] = encodePath(p) }
                else if let id = sharing.online.address(for: item) {
                    d["comicId"] = id
                    d["opensCatalog"] = item.remoteComic?.opensCatalog ?? true
                }
                return d
            }
            return ["id": col.id, "name": col.name, "items": items]
        }
        return ["collections": cols]
    }

    /// Validate an id against the real library (on main) and return an off-main snapshot.
    private static func resolve(_ id: String, sharing: SharingLibrary) -> ResolvedComic? {
        guard let path = decodePath(id) else { return nil }
        return onMainSync {
            guard let c = sharing.comic(at: path) else { return nil }
            return ResolvedComic(path: c.url.path, isArchive: c.isArchive)
        }
    }
}

// MARK: - Helpers

/// Run a main-actor closure synchronously from a server (background) thread.
func onMainSync<T>(_ work: @MainActor () -> T) -> T {
    if Thread.isMainThread { return MainActor.assumeIsolated(work) }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
}

func jsonResponse(_ obj: [String: Any]) -> HttpResponse {
    guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return .raw(500, "Error", ["Content-Length": "0"], nil) }
    return .ok(.data(data, contentType: "application/json"))
}

/// base64url encode/decode of a filesystem path used as a comic/folder id.
func encodePath(_ path: String) -> String {
    Data(path.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func decodePath(_ token: String) -> String? {
    var b64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    guard let data = Data(base64Encoded: b64), let s = String(data: data, encoding: .utf8) else { return nil }
    return s
}

/// Persists a reading position from the client into the same `ComicState` the app uses.
enum ServerProgress {
    /// Main-actor serialization makes load/modify/write one transaction for both API branches.
    @MainActor @discardableResult
    static func commit(key: String, index: Int, count: Int, lastPage: String,
                       seconds: Double, visited: Int, clientID: String?, sequence: Int64?,
                       directory: URL = CentralStore.stateDir, sharing: SharingLibrary? = nil) throws -> Bool {
        guard ReadingPosition.canSave(index: index, count: count, seconds: seconds) else {
            throw CocoaError(.coderInvalidValue)
        }
        if directory == CentralStore.stateDir { sharing?.flush(key) }
        let files = ComicStateFiles(directory: directory)
        let reading = ReadingActivity.qualifies(seconds: seconds, visited: visited)
        let committed = try ComicStateFiles.transaction(at: files.url(for: key)) { () -> ComicState? in
            var state = try ComicStateFiles.existing(at: files.url(for: key)) ?? ComicState()
            if let clientID, let sequence {
                guard UUID(uuidString: clientID) != nil, sequence > 0 else { throw CocoaError(.coderInvalidValue) }
                if (state.progressVersions?[clientID] ?? 0) >= sequence { return nil }
                var versions = state.progressVersions ?? [:]
                guard versions[clientID] != nil || versions.count < 64 else { throw CocoaError(.coderInvalidValue) }
                versions[clientID] = sequence
                state.progressVersions = versions
            }
            let qualified = state.readingQualified ?? (state.lastPage != nil)
            state.lastPage = lastPage
            state.lastIndex = index
            state.pageCount = count
            state.path = key
            state.readingQualified = qualified || reading
            if reading { state.lastReadAt = Date() }
            try files.save(state, forKey: key)
            return state
        }
        guard let state = committed else { return false }
        ReadingStateRevision.shared.changed()
        if directory == CentralStore.stateDir {
            sharing?.library().applyReadingState(comicKey: key)
            #if ENABLE_NOTION
            if reading, !AppRuntime.isTestHost { NotionTracker.shared.capture(key: key, state: state) }
            #endif
        }
        return true
    }
}

/// Only saved collection links and children returned by their installed source are addressable.
/// Protected URLs/cookies stay on the Mac; paired clients receive opaque ids and JPEGs.
@MainActor
final class OnlineServerLibrary {
    enum Failure: LocalizedError {
        case unavailable, unsupported, noPages, invalidPage, timeout
        var errorDescription: String? {
            switch self {
            case .unavailable: return "This comic is no longer available in your Mac collections. Refresh the collection and try again."
            case .unsupported: return "Enable this comic's readable source in Comic Viewer on your Mac, then try again."
            case .noPages: return "The source returned no readable pages for this issue."
            case .invalidPage: return "This page is not available."
            case .timeout: return "The source took too long to respond. Try again."
            }
        }
    }
    private struct Node { let comic: RemoteComic; let origin: String }
    private struct Prepared { let resources: [PluginResourceRequest]; let version: String; let saved: Date }
    private var issued: [String: Node] = [:]
    private var initialCatalogs: [String: RemoteCatalog] = [:]
    private var prepared: [String: Prepared] = [:]
    private var pending: [String: Task<[PluginResourceRequest], Error>] = [:]
    private let history: RemoteReadingHistory
    private let collections: @MainActor () -> [Collection]
    private let plugins: @MainActor () -> [SourcePlugin]
    private let loadCatalog: @MainActor (SourcePlugin, URL) async throws -> RemoteCatalog
    private let loadPages: @MainActor (SourcePlugin, RemoteComic) async throws -> [PluginResourceRequest]

    init(collections: @escaping @MainActor () -> [Collection],
         plugins: @escaping @MainActor () -> [SourcePlugin] = { SourcePluginStore.shared.plugins },
         catalog: @escaping @MainActor (SourcePlugin, URL) async throws -> RemoteCatalog = { try await SourcePluginRuntime.shared.catalog(plugin: $0, at: $1) },
         pages: @escaping @MainActor (SourcePlugin, RemoteComic) async throws -> [PluginResourceRequest] = { try await SourcePluginRuntime.shared.pageResources(for: $0, comic: $1) },
         history: RemoteReadingHistory? = nil) {
        self.history = history ?? .shared
        self.collections = collections; self.plugins = plugins; loadCatalog = catalog; loadPages = pages
    }
    nonisolated static func isOnlineID(_ id: String) -> Bool { id.hasPrefix("online-") }
    nonisolated static func savedID(_ item: CollectionItem) -> String { "online-s-" + CentralStore.sha256(item.id) }
    private var savedItems: [CollectionItem] { collections().flatMap(\.items).filter { $0.kind == .online } }
    func address(for item: CollectionItem) -> String? {
        guard item.kind == .online, let id = item.openingPluginID(in: plugins()),
              plugins().contains(where: { $0.id == id && $0.enabled && $0.capabilities?.contains("read") == true }) else { return nil }
        return Self.savedID(item)
    }
    private func plugin(for comic: RemoteComic) throws -> SourcePlugin {
        let item = CollectionItem(remote: comic)
        guard let id = item.openingPluginID(in: plugins()),
              let source = plugins().first(where: { $0.id == id && $0.enabled && $0.capabilities?.contains("read") == true }) else { throw Failure.unsupported }
        return source
    }
    private func node(_ id: String) async throws -> Node {
        if let child = issued[id] {
            guard savedItems.contains(where: { Self.savedID($0) == child.origin }) else { throw Failure.unavailable }
            _ = try plugin(for: child.comic)
            return child
        }
        guard let item = savedItems.first(where: { Self.savedID($0) == id }), address(for: item) != nil else { throw Failure.unavailable }
        let opening = try await CollectionOpening.resolve(item, candidates: [], plugins: plugins(), catalog: loadCatalog)
        switch opening {
        case .comic(let comic): return Node(comic: comic, origin: id)
        case .catalog(let catalog):
            initialCatalogs[id] = catalog
            return Node(comic: RemoteComic(id: item.id, title: item.title, description: nil, coverString: item.cover,
                series: nil, mirrors: [], format: nil, metadata: [:], sourceName: item.source ?? "Online",
                sourceID: item.openingPluginID(in: plugins()), pageString: item.page, opensCatalog: true), origin: id)
        case .website: throw Failure.unsupported
        }
    }
    private func issue(_ comic: RemoteComic, origin: String) throws -> String {
        guard let page = comic.pageURL, SourcePluginContract.httpURL(page.absoluteString) != nil else { throw Failure.unavailable }
        let source = try plugin(for: comic)
        let id = "online-i-" + CentralStore.sha256(source.id + "|" + page.absoluteString)
        guard issued.count < 10_000 || issued[id] != nil else { throw Failure.unavailable }
        issued[id] = Node(comic: comic, origin: origin)
        return id
    }
    func listing(_ id: String) async throws -> [String: Any] {
        let parent = try await node(id)
        let source = try plugin(for: parent.comic)
        guard parent.comic.opensCatalog, let url = parent.comic.pageURL else { throw Failure.unsupported }
        var batch: RemoteCatalog
        if let initial = initialCatalogs.removeValue(forKey: id) { batch = initial }
        else { batch = try await loadCatalog(source, url) }
        var comics: [[String: Any]] = [], groups: [[String: Any]] = []
        var seen = Set<String>(), visited = Set<URL>([url])
        while true {
            for comic in batch.comics {
                let childID = try issue(comic, origin: parent.origin)
                guard seen.insert(childID).inserted else { continue }
                var value: [String: Any] = ["id": childID, "title": comic.title, "isArchive": false,
                                           "pageCount": 0, "opensCatalog": comic.opensCatalog]
                if comic.pageURL != nil, let state = CentralStore.loadState(forKey: comic.readingKey),
                   let index = state.lastIndex, let count = state.pageCount { value["progress"] = ["index": index, "count": count] }
                comics.append(value)
            }
            for folder in batch.childCatalogs {
                let comic = RemoteComic(id: folder.id, title: folder.name, description: nil, coverString: nil,
                    series: nil, mirrors: [], format: nil, metadata: [:], sourceName: source.name,
                    sourceID: source.id, pageString: folder.url.absoluteString, opensCatalog: true)
                let childID = try issue(comic, origin: parent.origin)
                if seen.insert(childID).inserted { groups.append(["id": childID, "name": folder.name, "count": 0]) }
            }
            guard let next = batch.continuationURL, visited.insert(next).inserted else { break }
            batch = try await loadCatalog(source, next)
        }
        return ["groups": groups, "comics": comics]
    }
    func resources(_ id: String) async throws -> (RemoteComic, [PluginResourceRequest]) {
        let entry = try await node(id)
        let source = try plugin(for: entry.comic)
        guard entry.comic.canRead, !entry.comic.opensCatalog else { throw Failure.unsupported }
        let version = source.scriptHash ?? source.version
        if let hit = prepared[id], hit.version == version, Date().timeIntervalSince(hit.saved) < 600 {
            return (entry.comic, hit.resources)
        }
        if let task = pending[id] { return (entry.comic, try await task.value) }
        let loader = loadPages, comic = entry.comic
        let task = Task { @MainActor in try await loader(source, comic) }
        pending[id] = task
        defer { pending[id] = nil }
        let pages = try await task.value
        try Task.checkCancellation()
        guard !pages.isEmpty else { throw Failure.noPages }
        if prepared.count >= 24, let oldest = prepared.min(by: { $0.value.saved < $1.value.saved })?.key { prepared[oldest] = nil }
        prepared[id] = Prepared(resources: pages, version: version, saved: Date())
        return (comic, pages)
    }
    func pageInfo(_ id: String) async throws -> [String: Any] {
        let (comic, pages) = try await resources(id)
        var result: [String: Any] = ["count": pages.count]
        if comic.pageURL != nil, let state = CentralStore.loadState(forKey: comic.readingKey), let index = state.lastIndex {
            result["progress"] = ["index": ReadingPosition.clamped(index, count: pages.count), "count": pages.count]
        }
        return result
    }
    func image(_ id: String, page: Int?, maxPixel: Int) async throws -> Data {
        let comic = try await node(id).comic
        let source = try plugin(for: comic)
        let resource: PluginResourceRequest?
        if let page {
            let (_, pages) = try await resources(id)
            guard pages.indices.contains(page) else { throw Failure.invalidPage }
            resource = pages[page]
        } else if comic.canRead, source.capabilities?.contains("first-page-covers") == true {
            resource = try await SourcePluginRuntime.shared.issueCover(for: source, comic: comic) ?? comic.coverRequest
        } else { resource = comic.coverRequest }
        guard let resource, let image = await RemoteImageCache.shared.image(for: resource, maxPixel: maxPixel) else { throw Failure.invalidPage }
        guard let data = await Task.detached(priority: .userInitiated, operation: { ServerImage.jpeg(image) }).value else { throw Failure.invalidPage }
        return data
    }
    func saveProgress(_ id: String, index: Int, seconds: Double = 0, visited: Int = 0,
                      clientID: String? = nil, sequence: Int64? = nil, sharing: SharingLibrary? = nil) async throws {
        let (comic, pages) = try await resources(id)
        guard pages.indices.contains(index), let url = comic.pageURL else { throw Failure.invalidPage }
        let key = comic.readingKey
        let committed = try ServerProgress.commit(key: key, index: index, count: pages.count,
            lastPage: PluginResourceRegistry.shared.boundURL(for: pages[index]).absoluteString,
            seconds: seconds, visited: visited, clientID: clientID, sequence: sequence, sharing: sharing)
        guard committed else { return }
        history.record(Comic(url: url, series: comic.series ?? comic.title, isArchive: false,
            coverURL: comic.coverRequest.map { PluginResourceRegistry.shared.boundURL(for: $0) }, pageCount: pages.count,
            progress: ComicProgress(page: index + 1, count: pages.count), chapterCount: 0, metaTitle: comic.title,
            tooltip: nil, remotePages: pages.map { PluginResourceRegistry.shared.boundURL(for: $0) }, onlineIdentity: comic.onlineIdentity))
        ReadingStateRevision.shared.changed()
    }
    func clear() {
        for task in pending.values { task.cancel() }
        pending = [:]; prepared = [:]; issued = [:]; initialCatalogs = [:]
    }
}

private final class AsyncServerResult<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<Value, Error>?
    func set(_ result: Result<Value, Error>) { lock.lock(); value = result; lock.unlock() }
    func get() -> Result<Value, Error>? { lock.lock(); defer { lock.unlock() }; return value }
}

/// Swifter's synchronous handlers wait on a worker thread while WebKit continues on main.
func onMainAsync<Value>(_ work: @escaping @MainActor () async throws -> Value) throws -> Value {
    precondition(!Thread.isMainThread)
    let result = AsyncServerResult<Value>(), finished = DispatchSemaphore(value: 0)
    let task = Task { @MainActor in
        do { result.set(.success(try await work())) } catch { result.set(.failure(error)) }
        finished.signal()
    }
    guard finished.wait(timeout: .now() + 120) == .success else { task.cancel(); throw OnlineServerLibrary.Failure.timeout }
    return try result.get()!.get()
}

private func onlineServerError(_ error: Error) -> HttpResponse {
    let message: String
    if let failure = error as? OnlineServerLibrary.Failure { message = failure.localizedDescription }
    else if let status = SourceErrorPresentation(error.localizedDescription).statusCode, status == 401 || status == 403 {
        message = "The online source refused access (HTTP \(status)). Open its source browser in Comic Viewer on your Mac to check login or verification, then try again."
    }
    else { message = "The online source couldn't load. Open its source browser in Comic Viewer on your Mac to check login or verification, then try again." }
    let data = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data()
    return .raw(502, "Bad Gateway", ["Content-Type": "application/json", "Content-Length": String(data.count)], { try $0.write(data) })
}
