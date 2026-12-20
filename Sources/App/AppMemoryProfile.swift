#if DEBUG
import AppKit
import Darwin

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
