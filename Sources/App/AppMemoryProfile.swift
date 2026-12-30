import AppKit
import Darwin
import Observation

#if DEBUG

/// Runs in the actual application process without XCTest or a capture bitmap.
@MainActor
enum AppMemoryProfile {
    private static let modelOnly = ProcessInfo.processInfo.environment["COMIC_VIEWER_MEMORY_MODE"] == "model"
    private static let presented = NSHashTable<DisplayImage.Lifetime>.weakObjects()

    private static func sample(_ stage: String, model: AppModel) async throws {
        let cache = await model.decodedCacheBytes
        let thumbs = await ThumbnailCache.shared.estimatedMemoryBytes
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw CocoaError(.fileReadUnknown) }
        let mib = 1_048_576.0
        print("APP_MEMORY mode=\(modelOnly ? "model" : "visible") stage=\(stage) rss_mib=\(Double(info.resident_size) / mib) heap_mib=\(Double(heap.size_in_use) / mib) cache_mib=\(Double(cache) / mib) thumbs_mib=\(Double(thumbs) / mib) live_pages=\(presented.allObjects.count) items=\(model.items.count)")
    }

    static func run(path: String, router: AppRouter, model: AppModel) async {
        defer { NSApp.terminate(nil) }
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: archive)
            defer {
                try? FileManager.default.removeItem(at: archive)
                try? FileManager.default.removeItem(at: CentralStore.stateURL(for: CentralStore.key(for: archive)))
            }
            try await sample("root", model: model)
            try await Task.sleep(for: .seconds(3))
            try await sample("idle", model: model)
            for cycle in 1...5 {
                if modelOnly { model.open(urls: [archive]) }
                else { router.openExternal([archive]) }
                for page in 0..<20 {
                    let deadline = ContinuousClock.now + .seconds(15)
                    while (model.isOpening || model.items.isEmpty) && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    guard model.items.indices.contains(page) else { throw CocoaError(.fileReadCorruptFile) }
                    if model.index != page { model.goTo(index: page) }
                    while model.isLoadingPage && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    guard let current = model.current, !model.isLoadingPage, model.index == page else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    presented.add(current.lifetime)
                    try await Task.sleep(for: .milliseconds(150))
                    if page == 0 || page == 19 { try await sample("read_\(cycle)_\(page + 1)", model: model) }
                }
                if modelOnly { model.closeReader() }
                else if !router.escapeBack() { throw CocoaError(.fileReadUnknown) }
                try await Task.sleep(for: .seconds(2))
                try await sample("closed_\(cycle)", model: model)
                guard model.current == nil, model.items.isEmpty, model.currentComicKey == nil,
                      await model.decodedCacheBytes == 0 else { throw CocoaError(.fileReadUnknown) }
            }
            try await Task.sleep(for: .seconds(5))
            try await sample("settled", model: model)
            guard presented.allObjects.isEmpty else { throw CocoaError(.fileReadUnknown) }
            print("APP_MEMORY_COMPLETE")
        } catch {
            print("APP_MEMORY_FAILED \(error)")
        }
    }
}
#endif


/// A bounded, opt-in trace. Only numeric measurements and fixed route names enter the file.
actor MemoryTraceFile {
    static let header = "elapsed_s,section,generation,opening,loading,page,page_count,width_px,height_px,footprint_mib,resident_mib,heap_mib,local_pages_mib,remote_pages_mib,local_covers_mib,remote_covers_mib,local_cover_count,archive_sessions,archive_entries,current_bitmap_mib,catalog_sources,catalog_entries,merged_entries,catalog_tasks,browse_stack_entries,search_results,search_indexes,registered_resources,demand_archives,busy_streams,on_demand_extractions,background_entries_processed,live_display_images,live_display_mib,compressed_mib,sqlite_rows,sqlite_cached_records,sqlite_record_reads,page_full_hits,page_prepared_hits,page_waiting,page_cold,page_scans,page_previews,page_visible,page_visible_total_ms,page_disk_hits,page_under_50ms,page_at_least_500ms,page_slowest_ms,page_full_count,page_full_total_ms," + OnlinePageMetrics.comparisonColumns.joined(separator: ",")
    private let handle: FileHandle
    nonisolated let url: URL
    private let start = ProcessInfo.processInfo.systemUptime

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("ComicViewer-memory-" + UUID().uuidString + ".csv")
        try Data((Self.header + "\n").utf8).write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    func close() throws { try handle.close() }

    struct ReaderState: Sendable {
        let section: AppRouter.Route
        let generation, opening, loading, page, count, width, height, bitmap: Int

        let online: [Int]

        @MainActor init(model: AppModel, section: AppRouter.Route, catalogs: CatalogAggregator? = nil) {
            let stats = catalogs?.memoryStats
            let browse = BrowseState.shared
            let stackCount = browse.stack.reduce(0) { $0 + $1.comics.count }
            let resultCount = (browse.searchResults?.count ?? 0) + OnlineSearchState.shared.results.count
            online = [stats?.sources ?? 0, stats?.entries ?? 0, stats?.merged ?? 0,
                      stats?.pending ?? 0, stackCount, resultCount]
            self.section = section
            generation = model.openGeneration
            opening = model.isOpening ? 1 : 0
            loading = model.isLoadingPage ? 1 : 0
            count = model.items.count
            page = count == 0 ? 0 : model.index + 1
            let image = model.current?.cgImage
            width = image?.width ?? 0
            height = image?.height ?? 0
            bitmap = (image?.bytesPerRow ?? 0) * height
        }
    }

    func append(_ state: ReaderState, pageBytes: Int, remote: Int = 0) async throws {
        let localCovers = await ThumbnailCache.shared.estimatedMemoryBytes
        let coverCount = await ThumbnailCache.shared.imageCount
        let remoteCovers = await RemoteImageCache.shared.estimatedMemoryBytes
        let archives = await ArchiveSessionManager.shared.memoryStats
        let indexes = await CatalogSearchCache.shared.cachedCatalogCount
        let live = DisplayImage.Lifetime.snapshot
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        func decimal(_ value: Double) -> String {
            String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        func mib(_ bytes: Int) -> String { decimal(Double(bytes) / 1_048_576) }
        var fields = [decimal(ProcessInfo.processInfo.systemUptime - start), state.section.rawValue]
        fields += [state.generation, state.opening, state.loading, state.page, state.count, state.width, state.height].map(String.init)
        fields += [status == KERN_SUCCESS ? mib(Int(info.phys_footprint)) : "",
                   status == KERN_SUCCESS ? mib(Int(info.resident_size)) : "", mib(Int(heap.size_in_use))]
        fields += [pageBytes, remote, localCovers, remoteCovers].map(mib)
        fields += [String(coverCount), String(archives.sessions), String(archives.entries), mib(state.bitmap)]
        fields += state.online.map(String.init)
        fields += [indexes, PluginResourceRegistry.shared.registeredCount, archives.demandOnly,
                   archives.busy, archives.requested, archives.background, live.count].map(String.init)
        fields += [mib(live.bytes), status == KERN_SUCCESS ? mib(Int(info.compressed)) : ""]
        let catalog = CatalogDatabase.stats
        fields += [catalog.rows, catalog.cached, catalog.reads].map(String.init)
        fields += OnlinePageMetrics.totals.withLock { $0.values }.map(String.init)
        try handle.write(contentsOf: Data((fields.joined(separator: ",") + "\n").utf8))
    }
}

@MainActor @Observable
final class MemoryRecorder {
    static let shared = MemoryRecorder()
    private(set) var recording = false
    private(set) var lastReport: URL?
    @ObservationIgnored private var loop: Task<Void, Never>?

    func start(model: AppModel, router: AppRouter, catalogs: CatalogAggregator) {
        guard loop == nil else { return }
        recording = true
        loop = Task {
            defer { recording = false; loop = nil }
            do {
                let directory = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Logs/ComicViewer", isDirectory: true)
                let file = try MemoryTraceFile(directory: directory)
                lastReport = file.url
                // At most 900 rows (roughly 30 minutes). Write each row as we go.
                for _ in 0..<900 {
                    let state = MemoryTraceFile.ReaderState(model: model, section: router.route, catalogs: catalogs)
                    let bytes = await model.decodedCacheBytes
                    let remote = await model.remoteCacheBytes
                    if state.generation == model.openGeneration, state.section == router.route {
                        try await file.append(state, pageBytes: bytes, remote: remote)
                    }
                    if Task.isCancelled { break }
                    do { try await Task.sleep(for: .seconds(2)) } catch { break }
                }
                try await file.close()
                if Task.isCancelled { reveal() }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    func stop() { loop?.cancel() }
    func reveal() {
        if let lastReport { NSWorkspace.shared.activateFileViewerSelecting([lastReport]) }
    }
}
