import SwiftUI
import AppKit

/// Keeps the native title bar in sync with the reader without adding another toolbar.
private struct ComicWindowTitle: NSViewRepresentable {
    let title: String?

    final class TitleView: NSView {
        var comicTitle: String? { didSet { updateTitle() } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTitle()
        }
        func updateTitle() {
            guard let window else { return }
            window.title = comicTitle ?? "Comic Viewer"
            window.titleVisibility = comicTitle == nil ? .hidden : .visible
        }
    }

    func makeNSView(context: Context) -> TitleView {
        let view = TitleView()
        view.comicTitle = title
        return view
    }
    func updateNSView(_ view: TitleView, context: Context) { view.comicTitle = title }
}

/// Cover budgets are ceilings. Returning to normal never eagerly refills caches.
enum ImageMemoryPolicy: Equatable {
    case normal, warning, critical

    func coverLimits(reading: Bool) -> (local: Int, remote: Int) {
        let mib = 1024 * 1024
        switch self {
        case .critical: return (0, 0)
        case .warning: return (8 * mib, 8 * mib)
        case .normal: return reading ? (24 * mib, 16 * mib) : (96 * mib, 64 * mib)
        }
    }

    static func events() -> AsyncStream<Self> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical])
            source.setEventHandler { [weak source] in
                guard let flags = source?.data else { return }
                stream.yield(flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal)
            }
            stream.onTermination = { _ in source.cancel() }
            source.activate()
        }
    }
}

/// Switches between the Library grid and the Reader.
struct RootView: View {
    @Environment(CatalogAggregator.self) private var catalogs
    @Environment(\.thumbnails) private var thumbnails
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(LibraryModel.self) private var library
    @Environment(CollectionStore.self) private var collectionStore
    @Environment(DownloadManager.self) private var downloads
    @State private var appKeyMonitor = KeyMonitor()
    @State private var cursorHider = CursorAutohider()
    /// Covers the first-frame layout (small window + placeholder cover icons) until the window
    /// is maximized and the initial scan settles, so launch doesn't look broken.
    @State private var showSplash = true
    @State private var pressure = ImageMemoryPolicy.normal

    private struct CacheContext: Equatable {
        let pressure: ImageMemoryPolicy
        let reading: Bool
        let generation: Int
    }

    private var routedContent: some View {
        Group {
            switch router.route {
            case .library:
                LibraryView()
                    .onAppear {
                        library.refreshForNavigation()
                    }
            case .local:
                LibraryView(localOnly: true)
                    .onAppear {
                        library.refreshForNavigation()
                    }
            case .onlineSearch:
                OnlineSearchView()
            case .reader:
                ContentView()
            case .browse:
                BrowseView()
            case .collections:
                CollectionsView()
            }
        }
        // A back navigation slides the current section off to the right and the previous in from
        // the left (driven by `withAnimation` in `escapeBack`); forward switches are instant.
        .id(router.route)
        .transition(.asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing)))
        .clipped()
    }

    var body: some View {
        Group {
            if router.route == .reader {
                routedContent
            } else {
                AppNavigationShell { routedContent }
            }
        }
        .focusedSceneValue(\.sectionRefresh, SectionRefreshAction {
            NotificationCenter.default.post(name: .refreshCurrentSection, object: nil)
        })
        .alert("Collection storage issue", isPresented: Binding(
            get: { collectionStore.persistenceError != nil },
            set: { if !$0 { collectionStore.clearPersistenceError() } }
        )) {
            Button("OK", role: .cancel) { collectionStore.clearPersistenceError() }
        } message: {
            Text(collectionStore.persistenceError ?? "")
        }
        .sheet(item: Bindable(router).downloadBundle) { bundle in
            DownloadBundleView(bundle: bundle)
                .environment(router)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await downloads.offlineStore.refreshAvailability()
                await downloads.refreshCompletedDownloads()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshCurrentSection)) { _ in
            switch router.route {
            case .library, .local: library.rescan()
            case .collections: collectionStore.reloadFromDisk(); library.rescan()
            case .reader: router.refreshReader()
            default: break // Online screens refresh their current level themselves.
            }
        }
        .task {
            for await level in ImageMemoryPolicy.events() { pressure = level }
        }
        .task(id: CacheContext(pressure: pressure, reading: router.route == .reader, generation: model.openGeneration)) {
            let limits = pressure.coverLimits(reading: router.route == .reader)
            await model.setMemoryConstrained(pressure != .normal)
            guard !Task.isCancelled else { return }
            await thumbnails.setMemoryLimit(limits.local)
            guard !Task.isCancelled else { return }
            await RemoteImageCache.shared.setMemoryLimit(limits.remote)
        }
        .task(id: router.route == .browse || router.route == .onlineSearch) {
            guard router.route != .browse, router.route != .onlineSearch else { return }
            // A quick round trip to the reader keeps the warm catalog.
            repeat {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard !Task.isCancelled, router.route != .browse, router.route != .onlineSearch else { return }
            } while !catalogs.releaseIdleCatalogs()
            BrowseState.shared.searchResults = nil
            BrowseState.shared.resultsToken = ""
            OnlineSearchState.shared.results = []
            OnlineSearchState.shared.resultsToken = ""
            await CatalogSearchCache.shared.releaseIndexes()
            guard !Task.isCancelled else { return }
            await RemoteImageCache.shared.trim(to: 16 * 1024 * 1024)
        }
        .background(ComicWindowTitle(title: router.route == .reader ? model.comicTitle : nil))
        .onAppear {
            appKeyMonitor.start(key: handleAppKey)
            cursorHider.start()
            if router.route == .library { maximizeWindow() }
            #if DEBUG
            if let value = ProcessInfo.processInfo.environment["COMIC_VIEWER_BENCHMARK_START"],
               let start = Double(value) {
                let milliseconds = (Date().timeIntervalSince1970 - start) * 1000
                print("APP_ROOT_APPEAR_MS=\(milliseconds)")
                if let path = ProcessInfo.processInfo.environment["COMIC_VIEWER_MEMORY_FIXTURE"] {
                    Task { await AppMemoryProfile.run(path: path, router: router, model: model) }
                } else {
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
            }
            #endif
        }
        .onDisappear {
            appKeyMonitor.stop()
            cursorHider.stop()
        }
        // The reader draws its own (rotation-aware) copy; here we cover library/online.
        .overlay { if router.showShortcuts && router.route != .reader {
            ShortcutsOverlay { router.showShortcuts = false }
        } }
        .overlay(alignment: .bottom) {
            AppNoticeBar()
        }
        .overlay { if showSplash { SplashView().transition(.opacity) } }
        .task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.45)) { showSplash = false }
        }
    }

    /// F toggles the app window's fullscreen state from every section, not only the reader.
    /// Escape remains owned by the active screen so it can pop that screen's navigation stack.
    private func handleAppKey(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command),
              event.charactersIgnoringModifiers?.lowercased() == "f",
              NSApp.modalWindow == nil else { return false }

        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        (event.window ?? NSApp.keyWindow)?.toggleFullScreen(nil)
        return true
    }

    /// Grow the window to fill the available screen (menu bar / Dock aside) — the library is
    /// meant to be seen big. Deferred so the window exists on first launch.
    private func maximizeWindow() {
        DispatchQueue.main.async {
            guard let win = NSApp.windows.first(where: { $0.isVisible }) ?? NSApp.mainWindow,
                  let screen = win.screen ?? NSScreen.main else { return }
            if win.frame != screen.visibleFrame { win.setFrame(screen.visibleFrame, display: true, animate: false) }
        }
    }
}
