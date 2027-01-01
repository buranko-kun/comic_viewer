import SwiftUI
import Foundation

/// Queries every configured CatalogSource and installed source plugin, merging them into the same
/// Online browse layer. Existing JSON/OPDS sources remain supported unchanged.
@MainActor
@Observable
final class CatalogAggregator {
    static let shared = CatalogAggregator()

    private(set) var loading = false
    // Browsing reads a single source. Only unified search and legacy lookups need a merge.
    @ObservationIgnored private var merged: [RemoteComic]?
    @ObservationIgnored private var rootLoads = 0
    var comics: [RemoteComic] {
        _ = revision
        if let merged { return merged }
        let arrays = orderedKeys.compactMap { results[$0]?.comics }
        guard arrays.count > 1 else { return arrays.first ?? [] }
        let value = arrays.flatMap { $0 }
        merged = value
        return value
    }
    private var orderedKeys: [String] {
        sourceStore.sources.map(\.id) + pluginStore.enabledPlugins.map { "plugin:" + $0.id }
    }
    var memoryStats: (sources: Int, entries: Int, merged: Int, pending: Int) {
        (results.count, results.values.reduce(0) { $0 + $1.comics.count }, merged?.count ?? 0, tasks.count)
    }

    /// Keep navigation and disk snapshots. Never interrupt a refresh or a continuation.
    @discardableResult
    func releaseIdleCatalogs() -> Bool {
        guard rootLoads == 0, tasks.isEmpty else { return false }
        for task in coverWarmups.values { task.cancel() }
        coverWarmups.removeAll()
        for key in Array(results.keys) where failures[key] == nil {
            setCatalog(nil, for: key)
            hydrated.remove(key)
            cachedSources.remove(key)
            previewSources.remove(key)
            startupShelves[key] = nil
        }
        loadedOnce = false
        publish()
        return true
    }

    private(set) var folders: [RemoteCatalog.ChildCatalog] = []
    private(set) var errors: [String] = []
    private(set) var loadedOnce = false

    private(set) var revision = 0
    private(set) var sourceRevisions: [String: Int] = [:]
    private var results: [String: RemoteCatalog] = [:]
    private(set) var startupShelves: [String: [RemoteComic]] = [:]
    private(set) var previewSources = Set<String>()
    private var failures: [String: SourceFailure] = [:]
    var sourceFailures: [SourceFailure] { failures.values.sorted { $0.name < $1.name } }
    private let diskCache: CatalogSnapshotCache
    private var hydrated = Set<String>()
    private(set) var cachedSources = Set<String>()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var coverWarmups: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]

    let sourceStore: CatalogSourceStore
    let pluginStore: SourcePluginStore

    init(cacheDirectory: URL = CentralStore.baseDir.appendingPathComponent("catalog-snapshots"),
         sourceStore: CatalogSourceStore? = nil, pluginStore: SourcePluginStore? = nil) {
        self.sourceStore = sourceStore ?? .shared
        self.pluginStore = pluginStore ?? .shared
        diskCache = CatalogSnapshotCache(directory: cacheDirectory)
    }

    /// Refresh sources independently, keeping successful results visible during refresh.
    func loadSelected(_ key: String) async {
        guard results[key] == nil, tasks[key] == nil, !hydrated.contains(key) else { return }
        await loadRoots(only: key)
    }

    func loadRoots(refresh: Bool = false, only selected: String? = nil) async {
        rootLoads += 1
        defer { rootLoads -= 1 }
        let active = Set(orderedKeys)
        let sources = sourceStore.sources.filter { selected == nil || selected == $0.id }
        let plugins = pluginStore.enabledPlugins.filter { selected == nil || selected == "plugin:" + $0.id }
        cachedSources.formIntersection(active)
        previewSources.formIntersection(active)
        startupShelves = startupShelves.filter { active.contains($0.key) }
        for key in Array(results.keys) where !active.contains(key) { setCatalog(nil, for: key) }
        for key in Array(failures.keys) where !active.contains(key) { failures[key] = nil }
        for key in Array(tasks.keys) where !active.contains(key) {
            tasks.removeValue(forKey: key)?.cancel()
            generations[key] = nil
        }
        for key in Array(coverWarmups.keys) where !active.contains(key) {
            coverWarmups.removeValue(forKey: key)?.cancel()
        }
        var pending: [Task<Void, Never>] = []
        for source in sources {
            if hydrated.insert(source.id).inserted,
               let cached = await diskCache.load(key: source.id) {
                setCatalog(cached, for: source.id); cachedSources.insert(source.id)
                publish()
            }
            // Begin immediately; unrelated plugin snapshots must not hold up this source.
            pending.append(start(key: source.id, name: source.name, cacheKey: source.id) {
                try await self.loadSource(source)
            })
        }
        for plugin in plugins {
            let key = "plugin:" + plugin.id
            if hydrated.insert(key).inserted, let cached = await diskCache.load(key: cacheKey(plugin), allowStale: plugin.capabilities?.contains("incremental-catalog") == true) {
                setCatalog(cached, for: key); cachedSources.insert(key)
                // Each cached comic already carries its contextual coverRequest.
            }
        }
        publish()
        for plugin in plugins {
            let saved = !refresh && plugin.capabilities?.contains("cached-catalog") == true
                ? results["plugin:" + plugin.id] : nil
            if let saved, saved.continuationURL == nil {
                cachedSources.remove("plugin:" + plugin.id)
                continue // A complete cached catalogue stays ready until explicit refresh.
            }
            pending.append(start(key: "plugin:" + plugin.id, name: plugin.name, cacheKey: cacheKey(plugin), continuation: { url in
                try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url, cachedCatalog: self.results["plugin:" + plugin.id])
            }) {
                if let saved { return saved } // Resume partial catalogues at their next batch.
                if refresh, let partial = self.results["plugin:" + plugin.id], partial.continuationURL != nil { return partial }
                return try await SourcePluginRuntime.shared.catalog(plugin: plugin, refresh: refresh, cachedCatalog: self.results["plugin:" + plugin.id])
            })
        }
        for task in pending { await task.value }
        if selected == nil { loadedOnce = true }
        publish()
        if selected == nil { writeSkippedLog(for: comics) }
    }

    func invalidatePlugin(_ id: String) {
        let key = "plugin:" + id
        BrowseState.shared.invalidatePlugin(id)
        if pluginStore.plugin(id: id)?.enabled != true {
            // A previously disabled plugin normally has no live catalog to retire.
            guard results[key] != nil || tasks[key] != nil || failures[key] != nil ||
                    hydrated.contains(key) || startupShelves[key] != nil || coverWarmups[key] != nil ||
                    cachedSources.contains(key) || previewSources.contains(key) || generations[key] != nil
            else { return }
            coverWarmups.removeValue(forKey: key)?.cancel()
            hydrated.remove(key)
            cachedSources.remove(key)
            previewSources.remove(key)
            startupShelves[key] = nil
            setCatalog(nil, for: key)
        }
        tasks.removeValue(forKey: key)?.cancel()
        generations[key] = nil
        failures[key] = nil
        publish()
    }

    func refreshPlugin(_ id: String, full: Bool = false) async {
        invalidatePlugin(id)
        guard let plugin = pluginStore.plugin(id: id), plugin.enabled else { return }
        await start(key: "plugin:" + id, name: plugin.name, cacheKey: cacheKey(plugin), continuation: { url in
            try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url, cachedCatalog: self.results["plugin:" + id])
        }) {
            if !full, let partial = self.results["plugin:" + id], partial.continuationURL != nil { return partial }
            return try await SourcePluginRuntime.shared.catalog(plugin: plugin, refresh: true,
                cachedCatalog: full ? nil : self.results["plugin:" + id], fullRefresh: full)
        }.value
    }

    private func cacheKey(_ plugin: SourcePlugin) -> String {
        CatalogSnapshotCache.pluginKey(plugin, settings: SourcePluginSettingsStore.shared.settingsJSON(for: plugin))
    }

    func isLoadingSource(_ key: String) -> Bool { tasks[key] != nil }

    private func setCatalog(_ catalog: RemoteCatalog?, for key: String) {
        results[key] = catalog
        sourceRevisions[key, default: 0] += 1
    }

    /// Preserve source boundaries for the Online catalogue selector.
    func catalog(forSourceKey key: String) -> RemoteCatalog? { results[key] }

    func retrySource(_ key: String) async {
        if key.hasPrefix("plugin:") { await refreshPlugin(String(key.dropFirst(7))); return }
        guard let source = sourceStore.sources.first(where: { $0.id == key }) else { return }
        await start(key: key, name: source.name, cacheKey: key) {
            try await self.loadSource(source)
        }.value
    }

    private func loadSource(_ source: CatalogSource) async throws -> RemoteCatalog {
        let generation = generations[source.id]
        let showPreview = results[source.id] == nil || previewSources.contains(source.id)
        if !showPreview { startupShelves[source.id] = nil }
        return try await CatalogClient.catalog(at: source.url, onPreview: { preview in
            guard showPreview, !Task.isCancelled, self.generations[source.id] == generation else { return }
            self.setCatalog(preview, for: source.id)
            self.startupShelves[source.id] = preview.comics
            self.previewSources.insert(source.id)
            self.publish()
        }, onNextStartupShelf: { comics in
            guard !Task.isCancelled, self.generations[source.id] == generation else { return }
            self.coverWarmups[source.id]?.cancel()
            // Warm only next launch's first screen, serially and after visible requests start.
            // Never put the full catalog or all 200 shelf covers ahead of current visible cards.
            let requests = comics.prefix(18).compactMap(\.coverRequest)
            self.coverWarmups[source.id] = Task(priority: .utility) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                for request in requests {
                    guard !Task.isCancelled else { return }
                    _ = await RemoteImageCache.shared.image(for: request, maxPixel: 320)
                }
            }
        })
    }

    func start(key: String, name: String, cacheKey: String,
                       continuation: (@MainActor (URL) async throws -> RemoteCatalog)? = nil,
                       fetch: @escaping @MainActor () async throws -> RemoteCatalog) -> Task<Void, Never> {
        if let task = tasks[key] { return task }
        let generation = UUID()
        generations[key] = generation
        loading = true
        let task = Task { @MainActor in
            do {
                var result = try await fetch()
                let previous = self.results[key]
                var firstSeen = result.firstSeenAt ?? previous?.firstSeenAt ?? [:]
                let legacyBaseline = previous?.lastSyncedAt ?? 0
                let observedAt = Date().timeIntervalSince1970
                let previousIDs = Set(previous?.comics.map(\.id) ?? [])
                for comic in result.comics where firstSeen[comic.id] == nil {
                    // Existing snapshots predate this field; use their last sync as a baseline
                    // instead of incorrectly advertising the whole catalog as newly added.
                    firstSeen[comic.id] = previousIDs.contains(comic.id)
                        ? (legacyBaseline > 0 ? legacyBaseline : observedAt)
                        : observedAt
                }
                result.firstSeenAt = firstSeen
                if result.lastSyncedAt == nil, result.continuationURL != nil { result.lastSyncedAt = self.results[key]?.lastSyncedAt }
                var visited = Set([result.sourceURL])
                var batches = 0
                while true {
                    guard !Task.isCancelled, self.generations[key] == generation else { return }
                    if result.continuationURL == nil, result.lastSyncedAt == nil { result.lastSyncedAt = Date().timeIntervalSince1970 }
                    if result.continuationURL == nil {
                        result = try await result.indexedForBrowsing()
                        guard !Task.isCancelled, self.generations[key] == generation else { return }
                    }
                    self.setCatalog(result, for: key)
                    self.previewSources.remove(key)
                    self.failures[key] = nil
                    self.cachedSources.remove(key)
                    self.publish() // Show each batch without waiting for the whole crawl.
                    if batches % 10 == 0 || result.continuationURL == nil {
                        await self.diskCache.save(result, key: cacheKey)
                    }
                    guard let next = result.continuationURL, let continuation else { break }
                    guard visited.insert(next).inserted else {
                        throw SourcePluginRuntime.PluginError.invalidPlugin("catalog continuation repeated a URL")
                    }
                    try Task.checkCancellation()
                    guard self.generations[key] == generation else { return }
                    // Let visible covers and reader actions acquire the plugin worker
                    // between background batches instead of waiting for the whole crawl.
                    try await Task.sleep(for: .milliseconds(50))
                    let batch = try await continuation(next)
                    result = result.merging(batch)
                    if batch.continuationURL == nil, batch.lastSyncedAt == nil { result.lastSyncedAt = Date().timeIntervalSince1970 }
                    batches += 1
                }
            } catch {
                guard !Task.isCancelled, self.generations[key] == generation else { return }
                if let partial = self.results[key], !self.previewSources.contains(key) {
                    self.cachedSources.insert(key)
                    await self.diskCache.save(partial, key: cacheKey)
                    guard !Task.isCancelled, self.generations[key] == generation else { return }
                }
                self.failures[key] = SourceFailure(id: key, name: name, detail: SourcePluginDiagnostics.redacted(error.localizedDescription))
            }
            self.tasks[key] = nil
            self.publish()
        }
        tasks[key] = task
        return task
    }

    private func publish() {
        let keys = orderedKeys
        merged = nil
        folders = keys.flatMap { results[$0]?.childCatalogs ?? [] }
        errors = keys.compactMap { failures[$0].map { "\($0.name): \($0.detail)" } }
        loading = !tasks.isEmpty
        revision += 1
    }

    /// Where the skipped-items report is written.
    static let skippedLogURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ComicViewer", isDirectory: true)
        return dir.appendingPathComponent("skipped-items.log")
    }()

    /// Writes a report of entries that have no download links (still shown in the grid) so the
    /// user can fix them at the source later.
    private func writeSkippedLog(for comics: [RemoteComic]) {
        let broken = comics.lazy.filter { !$0.hasMirrors && !$0.opensCatalog && !$0.canRead }
        var lines = [
            "Catalog entries with no download links",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "Total: \(broken.count) of \(comics.count)",
            ""
        ]

        for comic in broken {
            lines.append("\(comic.title)  [\(comic.sourceName)]")
        }

        let url = Self.skippedLogURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try lines.joined(separator: "\n").write(
                to: url,
                atomically: true,
                encoding: .utf8
            )
        } catch {
            errors.append("Couldn't write skipped-items log: \(error.localizedDescription)")
        }
    }
}

/// Recovery labels retain the underlying detail rather than guessing that every 403 is a login failure.
struct SourceFailure: Identifiable {
    let id: String
    let name: String
    let detail: String
    var summary: String {
        let text = detail.lowercased()
        if text.contains("401") || text.contains("login required") || text.contains("sign in") { return "Login required" }
        if text.contains("403") || text.contains("challenge") || text.contains("captcha") { return "Site blocked access" }
        if text.contains("429") { return "Source is rate limiting requests" }
        if text.contains("timed out") || text.contains("timeout") { return "Source timed out" }
        return "Request failed"
    }
}

/// Last successful root catalogs are shown while a fresh request runs. Corrupt/old files are ignored.
actor CatalogSnapshotCache {
    struct Snapshot: Codable { let saved: Date; let catalog: RemoteCatalog }
    let directory: URL
    init(directory: URL = CentralStore.baseDir.appendingPathComponent("catalog-snapshots")) { self.directory = directory }
    nonisolated static func pluginKey(_ plugin: SourcePlugin, settings: String) -> String {
        "plugin:" + plugin.id + ":" + (plugin.scriptHash ?? plugin.version) + ":" + CentralStore.sha256(settings)
    }
    private func file(_ key: String) -> URL { directory.appendingPathComponent(CentralStore.sha256(key) + ".json") }
    func load(key: String, allowStale: Bool = false) async -> RemoteCatalog? {
        let url = file(key)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 20_000_000,
              let data = try? Data(contentsOf: url), let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              allowStale || Date().timeIntervalSince(snapshot.saved) < 7 * 24 * 3600 else { return nil }
        var catalog = snapshot.catalog
        if catalog.lastSyncedAt == nil { catalog.lastSyncedAt = snapshot.saved.timeIntervalSince1970 }
        return try? await catalog.indexedForBrowsing()
    }
    func save(_ catalog: RemoteCatalog, key: String) {
        if catalog.sourceURL.isFileURL, catalog.comics.first?.database != nil { return }
        // Large local manifests already persist on disk. Avoid encoding another potentially
        // larger copy just to discard it at the snapshot limit. Keep recovery for small files.
        if catalog.sourceURL.isFileURL,
           let attributes = try? FileManager.default.attributesOfItem(atPath: catalog.sourceURL.path),
           let size = attributes[.size] as? NSNumber, size.intValue > 20_000_000 { return }
        guard let data = try? JSONEncoder().encode(Snapshot(saved: Date(), catalog: catalog)), data.count <= 20_000_000 else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let ordered = files.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for old in ordered.dropFirst(30) { try? FileManager.default.removeItem(at: old) }
    }
}
