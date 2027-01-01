import AppKit
import ScreenCaptureKit

enum AppRuntime {
    static var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil }
}

/// Routes Finder "Open With" and `open -a … file` (which arrive as
/// `application(_:open:)` on the main thread) into the shared model.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !SourcePluginTest.isRequested else { return }
        MainActor.assumeIsolated {
            AppRouter.shared.openExternal(urls)   // jump straight to the reader
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            if AppRuntime.isTestHost { return }
            if SourcePluginTest.isRequested {
                // CLI arguments can suppress the initial SwiftUI window, so a
                // view's .task is not a reliable entry point for fixture tests.
                Task { @MainActor in await SourcePluginTest.runIfRequested() }
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--memory-log") {
                let app = AppDependencies.shared
                MemoryRecorder.shared.start(model: app.model, router: app.router, catalogs: app.catalogs)
            }
            ComicServer.shared.startIfEnabled()   // resume Wi-Fi sharing if left on
            Task.detached(priority: .utility) { TemporaryWorkStore.shared.removeAbandoned() }
            #if ENABLE_NOTION
            NotionTracker.shared.start()
            #endif
            #if DEBUG || PERFORMANCE_DIAGNOSTICS
            AppDebugBridge.shared.startIfRequested()
            #endif
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            if AppRuntime.isTestHost { return }
            AppRouter.shared.saveReadingListProgress()
            DownloadManager.shared.cancelAll()
            #if ENABLE_TORRENTS
            TorrentManager.SeedFile.flush()
            #endif
            AppModel.shared.cleanupTempDirs()     // remove shared archive temp extractions
            ComicServer.shared.stop()             // stop sharing + clean server temp dirs
            #if DEBUG || PERFORMANCE_DIAGNOSTICS
            AppDebugBridge.shared.stop()
            #endif
        }
    }
}

#if DEBUG || PERFORMANCE_DIAGNOSTICS
/// Opt-in, same-user file IPC. No listening network port. Ordinary Release builds exclude this endpoint.
@MainActor
final class AppDebugBridge {
    static let shared = AppDebugBridge(app: .shared)
    private let app: AppDependencies

    init(app: AppDependencies) { self.app = app }
    private var loop: Task<Void, Never>?
    private var directory: URL?
    private var events: [[String: String]] = []
    private var lastErrors = Set<String>()
    private var session = UUID().uuidString

    func startIfRequested() {
        guard CommandLine.arguments.contains("--debug-bridge"), loop == nil else { return }
        let root = URL(fileURLWithPath: "/tmp/comicviewer-debug-\(getuid())", isDirectory: true)
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: root.path) {
                let attributes = try fm.attributesOfItem(atPath: root.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory,
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return }
            } else {
                try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            directory = root
            try write(["pid": ProcessInfo.processInfo.processIdentifier, "session": session], to: root.appendingPathComponent("connection.json"))
            loop = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    await self?.poll()
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch { NSLog("Debug bridge could not start: %@", error.localizedDescription) }
    }

    func stop() {
        loop?.cancel(); loop = nil
        if let directory,
           let data = try? Data(contentsOf: directory.appendingPathComponent("connection.json")),
           let connection = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           connection["session"] as? String == session {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("connection.json"))
        }
        directory = nil
    }

    private func poll() async {
        guard let directory else { return }
        guard let connectionData = try? Data(contentsOf: directory.appendingPathComponent("connection.json")),
              let connection = try? JSONSerialization.jsonObject(with: connectionData) as? [String: Any],
              connection["session"] as? String == session else {
            loop?.cancel(); loop = nil; self.directory = nil
            return
        }
        let model = app.model
        let errors = Set(([model.failedName.map { "Couldn't load page: \($0)" }].compactMap { $0 })
            + app.downloads.jobs.compactMap(\.errorMessage)
            + SourcePluginDiagnostics.shared.reports.compactMap(\.error))
        for error in errors.subtracting(lastErrors) {
            events.append(["time": ISO8601DateFormatter().string(from: Date()), "message": Self.redact(error)])
        }
        lastErrors = errors
        events = Array(events.suffix(100))
        let requests = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        for file in requests.filter({ $0.lastPathComponent.hasPrefix("request-") && $0.pathExtension == "json" }).prefix(8) {
            guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let data = try? Data(contentsOf: file), data.count <= 16_384,
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            try? FileManager.default.removeItem(at: file)
            guard request["session"] as? String == session else { continue }
            let response = directory.appendingPathComponent(file.lastPathComponent.replacingOccurrences(of: "request-", with: "response-"))
            do {
                let result: [String: Any]
                switch request["tool"] as? String {
                case "get_state": result = state()
                case "get_recent_errors": result = ["events": events]
                case "capture_window": result = try await snapshot()
                default: throw NSError(domain: "DebugBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown inspection tool"])
                }
                try write(["result": result], to: response)
            } catch { try? write(["error": error.localizedDescription], to: response) }
        }
    }

    private func state() -> [String: Any] {
        let model = app.model
        let router = app.router
        let settings = ReaderSettings.shared
        let downloads: [[String: Any]] = app.downloads.jobs.map { job in
            var item: [String: Any] = ["title": job.item.title, "status": String(describing: job.status)]
            if case .downloading(let fraction) = job.status, let fraction { item["percent"] = Int(fraction * 100) }
            if let error = job.errorMessage { item["error"] = Self.redact(error) }
            if let pages = job.completedPages { item["completedPages"] = pages }
            if let pages = job.totalPages { item["totalPages"] = pages }
            return item
        }
        var result: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier,
                "time": ISO8601DateFormatter().string(from: Date()),
                "route": String(describing: router.route),
                "keyWindow": NSApp.keyWindow?.title ?? "",
                "libraryComics": app.library.comics.count,
                "libraryScanning": app.library.isScanning,
                "sharingPort": ComicServer.shared.port,
                "sourceReports": SourcePluginDiagnostics.shared.reports.suffix(5).map {
                    ["source": $0.pluginID, "operation": $0.operation, "status": $0.status,
                     "error": SourcePluginDiagnostics.redacted($0.error ?? "", limit: 1000)]
                },
                "coverHostingViewsCreated": RecyclingCoverCell.hostingViewsCreated,
                "coverCellConfigurations": RecyclingCoverCell.configurations,
                "directoryIndexBuilds": app.library.directoryIndexBuilds,
                "directoryIndexMilliseconds": app.library.directoryIndexMilliseconds,
                "homeSnapshotBuilds": app.library.homeSnapshotBuildCount,
                "homeSnapshotReady": app.library.homeSnapshot != nil,
                "homeShelfCount": app.library.homeSnapshot?.shelves.count ?? 0,
                "homeRecentlyAddedEntries": app.library.homeSnapshot?.recentlyAddedEntries.count ?? 0,
                "homeSnapshotBuildMilliseconds": app.library.homeSnapshot?.buildMilliseconds ?? 0,
                "comic": model.comicTitle ?? "", "page": model.items.isEmpty ? 0 : model.index + 1,
                "pageCount": model.items.count, "isOpening": model.isOpening, "isLoadingPage": model.isLoadingPage,
                "chapterCount": model.chapters.count, "timelineStyle": settings.timelineStyle.rawValue,
                "timelineScope": settings.timelineScope.rawValue,
                "notice": AppNoticeCenter.shared.message ?? "", "downloads": downloads,
                "windows": NSApp.windows.filter { $0.isVisible }.map { ["title": $0.title, "width": $0.frame.width, "height": $0.frame.height] as [String: Any] }]
        #if ENABLE_NOTION
        result["notionNeedsKeychainAccess"] = NotionTracker.shared.needsKeychainAccess
        result["notionSyncBusy"] = NotionTracker.shared.isBusy
        result["notionStatus"] = SourcePluginDiagnostics.redacted(NotionTracker.shared.message)
        #endif
        return result
    }

    private func snapshot() async throws -> [String: Any] {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
              let view = window.contentView else {
            throw NSError(domain: "DebugBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "No visible app window"])
        }
        // AppKit's cacheDisplay omits GPU-backed SwiftUI scrolling content. When screen capture
        // is already authorized, capture only this app's selected window from the compositor.
        if CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) {
            let configuration = SCStreamConfiguration()
            configuration.width = Int(target.frame.width * window.backingScaleFactor)
            configuration.height = Int(target.frame.height * window.backingScaleFactor)
            configuration.showsCursor = false
            let filter = SCContentFilter(desktopIndependentWindow: target)
            if let capture = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
               let png = NSBitmapImageRep(cgImage: capture).representation(using: .png, properties: [:]) {
                return ["mimeType": "image/png", "data": png.base64EncodedString(), "width": capture.width, "height": capture.height]
            }
        }
        guard
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "DebugBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "No visible app window"])
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DebugBridge", code: 3, userInfo: [NSLocalizedDescriptionKey: "Window image could not be encoded"])
        }
        return ["mimeType": "image/png", "data": png.base64EncodedString(), "width": bitmap.pixelsWide, "height": bitmap.pixelsHigh]
    }

    private func write(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    /// Strip URL queries/fragments (signed links) from diagnostics.
    static func redact(_ message: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "https?://[^\\s]+") else { return message }
        var result = message
        for match in regex.matches(in: message, range: NSRange(message.startIndex..., in: message)).reversed() {
            guard let range = Range(match.range, in: result), var url = URLComponents(string: String(result[range])) else { continue }
            url.query = nil; url.fragment = nil; url.user = nil; url.password = nil
            result.replaceSubrange(range, with: url.string ?? "[source URL]")
        }
        return SourcePluginDiagnostics.redacted(result, limit: 4096)
    }
}
#endif
