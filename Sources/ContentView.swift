import SwiftUI
import AppKit

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var keyMonitor = KeyMonitor()
    @State private var readerSettings = ReaderSettings.shared
    @State private var library = LibraryModel.shared
    @AppStorage("interface.showClock") private var showClock = false
    @State private var showResetReading = false

    // Page counter caption (toggled with H, off by default).
    @State private var captionOpacity = 0.0
    @State private var captionTask: Task<Void, Never>?
    @State private var captionEnabled = false

    // Transient status toast (chapter actions).
    @State private var toast = ""
    @State private var toastOpacity = 0.0
    @State private var toastTask: Task<Void, Never>?
    @State private var numberInput = ReaderNumberInput()
    @State private var numberTask: Task<Void, Never>?
    @State private var numberToken = UUID()
    @State private var numberIssueContext: URL?
    @State private var numberJumpGeneration: Int?

    // Zoom & pan (screen-space transform over the fitted image).
    @State private var zoom: CGFloat = 1
    @State private var showSlowPageLoading = false
    @State private var pan: CGSize = .zero
    @GestureState private var dragOffset: CGSize = .zero
    @State private var containerSize: CGSize = .zero

    // Captured at the start of a pinch so the whole gesture zooms about a fixed anchor point.
    @State private var zoomStart: CGFloat?
    @State private var panStart: CGSize?
    private let hardMaxZoom: CGFloat = 8
    private let minimumUsefulMaxZoom: CGFloat = 2.5

    // Base fit mode (cycled with Z); applied as a starting zoom over the page-fit.
    @State private var fitMode: FitMode = .fit

    enum FitMode: String, CaseIterable {
        case fit, width, height, actual

        var label: String {
            switch self {
            case .fit: return "Fit page"
            case .width: return "Fit width"
            case .height: return "Fit height"
            case .actual: return "Actual size"
            }
        }
    }

    // Chapter thumbnail grid (toggled with T).
    @State private var showChapterGrid = false
    @State private var chapterGridPage = 0
    @State private var confirmDeleteReadChapters = false
    @State private var isTrimmingArchive = false
    @State private var archiveEditError: String?
    @State private var thumbnailTask: Task<Void, Never>?
    private let thumbCache = ThumbnailCache.shared

    // End-of-chapter continuation card.
    @State private var upNextThumbnail: CGImage?
    @State private var upNextIssueThumbnail: CGImage?

    private struct UpNextChapter: Hashable {
        let ordinal: Int
        let page: Int
        let index: Int
        let url: URL
        let name: String
    }

    @ViewBuilder
    private var readerContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if readerSettings.readingLayout == .continuous, !model.items.isEmpty, !model.isOpening {
                NativeContinuousComicReader(model: model, makeContextMenu: {
                    NativeReaderContextMenu(items: readerMenuItems)
                }).id(model.openGeneration)
            } else if model.current != nil {
                GeometryReader { geo in
                    let maxZoom = maximumZoom(container: geo.size)
                    let z = min(max(zoom, 1), maxZoom)
                    let raw = CGSize(width: pan.width + dragOffset.width,
                                     height: pan.height + dragOffset.height)
                    let off = clampOffset(raw, zoom: z, container: geo.size)

                    pages
                        .scaleEffect(z)
                        .offset(off)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(magnifyGesture(container: geo.size))
                        .simultaneousGesture(panGesture(container: geo.size))
                        .simultaneousGesture(
                            SpatialTapGesture(count: 2).onEnded { value in
                                smartZoom(at: value.location, container: geo.size)
                            }
                        )
                        .onAppear {
                            containerSize = geo.size
                            applyFitMode(container: geo.size, animated: false)
                        }
                        .onChange(of: geo.size) { _, size in
                            containerSize = size
                            applyFitMode(container: size, animated: false)
                        }
                }
                .overlay(alignment: .topTrailing) {
                    if showSlowPageLoading {
                        ProgressView().controlSize(.small).padding(12)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                            .padding(16)
                    }
                }
            } else if model.isOpening || model.isLoadingPage {
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)

                    Text(model.isOpening ? "Opening \(model.openingName ?? "comic")…" : "Loading page \(model.index + 1)…")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 360)
                }
            } else if let failed = model.failedName {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)

                    Text("Couldn't open \(failed)")
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)

                    Text(model.failedURL?.isFileURL == false ? "This page could not be loaded. Check your connection or source session, then retry." : "The file may be damaged, or in a format that can't be read.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.45))

                    if model.canRetryPage {
                        Button("Retry page") { model.retryPage() }.buttonStyle(.borderedProminent)
                    }
                    if let url = model.failedURL, url.isFileURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .padding(.top, 4)
                    }
                }
                .foregroundStyle(.white.opacity(0.7))
                .padding(40)
            } else {
                Text("Open an image  (⌘O)")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .task(id: model.isLoadingPage) {
            showSlowPageLoading = false
            guard model.isLoadingPage else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                guard model.isLoadingPage else { return }
                showSlowPageLoading = true
            } catch {
                // A page finished loading before the delay elapsed.
            }
        }
    }

    var body: some View {
        readerLifecycle
    }

    private var readerLifecycle: some View {
        readerEvents
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { break }
                    if NSApp.isActive, !model.isOpening, !model.isLoadingPage, model.current != nil {
                        model.recordReadingActivity(seconds: 1)
                    }
                }
            }
            .onAppear(perform: handleReaderAppear)
            .sheet(isPresented: $showResetReading) {
                ResetReadingSheet(title: model.comicTitle ?? "this book") { removingChapters in
                    router.resetReaderReading(removingChapters: removingChapters)
                    flashToast("Reading reset")
                }
            }
            .onDisappear(perform: handleReaderDisappear)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                cancelNumberInput()
            }
            .onChange(of: model.openGeneration) { _, _ in
                handleOpenGenerationChanged()
            }
            .onChange(of: model.renderTick) { _, _ in
                handleRenderTick()
            }
            .onChange(of: model.transientMessage) { _, message in
                handleTransientMessage(message)
            }
            .onChange(of: model.chapters) { _, _ in
                handleChaptersChanged()
            }
            .task(id: model.index) {
                await preloadUpNextThumbnail()
            }
            .task {
                preloadChapterThumbs()
            }
            .confirmationDialog(
                deleteReadTitle,
                isPresented: $confirmDeleteReadChapters,
                titleVisibility: .visible
            ) {
                Button(deleteReadButtonTitle, role: .destructive) {
                    deleteReadChapters()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteReadMessage)
            }
            .alert("Couldn’t trim archive", isPresented: Binding(
                get: { archiveEditError != nil },
                set: { if !$0 { archiveEditError = nil } }
            )) {
                Button("OK", role: .cancel) { archiveEditError = nil }
            } message: {
                Text(archiveEditError ?? "")
            }
    }

    private var readerEvents: some View {
        readerSurface
            .dropDestination(for: URL.self) { urls, _ in
                handleDrop(urls)
            }
            .navigationTitle(model.comicTitle ?? "Comic Viewer")
    }

    private var readerSurface: some View {
        readerContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .contextMenu { readerContextMenu }
            .overlay { pinnedOverlays }
            .overlay { rotatedToRead { readingProgressBar } }
            .overlay {
                if model.current != nil {
                    rotatedToRead {
                        InterfaceClock()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay { if readerSettings.readingLayout == .pages { upNextOverlay } }
            .overlay { chapterGridOverlay }
            .overlay { shortcutOverlay }
    }

    private var readerContextMenu: some View {
        ReaderContextMenuContent(items: readerMenuItems)
    }

    private var readerMenuItems: [ReaderMenuItem] {
        let ready = canUseReaderMenu
        let paged = ready && readerSettings.readingLayout == .pages
        return [
            ReaderMenuItem("Copy page", key: "c", modifiers: .command,
                enabled: model.current != nil && !model.isLoadingPage) {
                flashToast(model.copyCurrentPage() ? "Page copied" : "Wait for the page to finish loading")
            },
            ReaderMenuItem(model.isCurrentChapter ? "Remove chapter marker" : "Mark chapter start",
                key: "c", enabled: ready) { flashToast(model.toggleChapter()) },
            ReaderMenuItem("Chapter thumbnails", key: "t", enabled: ready && !model.chapterEntries.isEmpty) {
                toggleChapterGrid()
            },
            .separator,
            ReaderMenuItem("Go to", enabled: ready, children: [
                ReaderMenuItem("Previous page", key: .upArrow) { model.prev() },
                ReaderMenuItem("Next page", key: .downArrow) { model.next() },
                .separator,
                ReaderMenuItem("Start of book", key: "o") { model.first() },
                ReaderMenuItem("End of book", key: "p") { model.last() },
                .separator,
                ReaderMenuItem("Start of chapter", key: "q") { model.firstOfChapter() },
                ReaderMenuItem("End of chapter", key: "w") { model.lastOfChapter() },
                ReaderMenuItem("Previous chapter", key: .upArrow, modifiers: .shift) { flashToast(model.prevChapter()) },
                ReaderMenuItem("Next chapter", key: .downArrow, modifiers: .shift) { flashToast(model.nextChapter()) }
            ]),
            ReaderMenuItem("Reading mode", children: ReaderSettings.ReadingLayout.allCases.map { mode in
                ReaderMenuItem(mode.label, isOn: readerSettings.readingLayout == mode) { readerSettings.readingLayout = mode }
            }),
            ReaderMenuItem("Reading direction", children: ReaderSettings.ReadingDirection.allCases.map { direction in
                ReaderMenuItem(direction.label, isOn: readerSettings.readingDirection == direction) {
                    readerSettings.readingDirection = direction
                }
            }),
            .separator,
            ReaderMenuItem("Horizontal comic", enabled: ready && model.currentComicKey != nil,
                isOn: ComicFormatStore.shared.isHorizontal(model.currentComicKey)) {
                    if let key = model.currentComicKey {
                        OrganizationPrompt.perform {
                            try ComicFormatStore.shared.setHorizontal(!ComicFormatStore.shared.isHorizontal(key), for: key)
                        }
                    }
                },
            ReaderMenuItem(model.readingPortrait ? "Rotate to horizontal" : "Rotate to vertical",
                key: "r", enabled: paged) { flashToast(model.toggleReadingRotation()) },
            ReaderMenuItem("Default rotation: \(readerSettings.defaultView.label)",
                key: "r", modifiers: .shift, enabled: ready) { flashToast(model.toggleDefaultReadingRotation()) },
            ReaderMenuItem("Fit and zoom", enabled: paged, children:
                FitMode.allCases.map { mode in
                    ReaderMenuItem(mode.label, isOn: fitMode == mode) {
                        fitMode = mode
                        applyFitMode(container: containerSize, animated: true)
                    }
                } + [
                    .separator,
                    ReaderMenuItem("Zoom in", key: "+") { zoomBy(1.25) },
                    ReaderMenuItem("Zoom out", key: "-") { zoomBy(0.8) },
                    ReaderMenuItem("Reset zoom") { applyFitMode(container: containerSize, animated: true) }
                ]),
            ReaderMenuItem("Display", children: [
                ReaderMenuItem("Show progress bar", isOn: readerSettings.showProgressBar) { readerSettings.showProgressBar.toggle() },
                ReaderMenuItem("Show chapter markers", isOn: readerSettings.showChapterMarkers) { readerSettings.showChapterMarkers.toggle() },
                ReaderMenuItem("Show clock", isOn: showClock) { showClock.toggle() },
                ReaderMenuItem("Show page number", key: "h", isOn: captionEnabled) { toggleCaption() },
                .separator,
                ReaderMenuItem("Progress scope", children: ReaderSettings.TimelineScope.allCases.map { scope in
                    ReaderMenuItem(scope.label, isOn: readerSettings.timelineScope == scope) { readerSettings.timelineScope = scope }
                }),
                ReaderMenuItem("Progress style", children: ReaderSettings.TimelineStyle.allCases.map { style in
                    ReaderMenuItem(style.label, isOn: readerSettings.timelineStyle == style) { readerSettings.timelineStyle = style }
                })
            ]),
            ReaderMenuItem("Toggle fullscreen") { NSApp.keyWindow?.toggleFullScreen(nil) },
            .separator,
            ReaderMenuItem("Reset Reading…", enabled: ready && model.currentComicKey != nil) { showResetReading = true },
            ReaderMenuItem("Keyboard shortcuts") { router.showShortcuts = true },
            ReaderMenuItem("Back to browsing") { router.escapeBack() }
        ]
    }

    private var canUseReaderMenu: Bool { !model.items.isEmpty && !model.isOpening }

    private func toggleChapterGrid() {
        guard !model.chapterEntries.isEmpty else { flashToast("No chapters"); return }
        chapterGridPage = 0
        withAnimation(.easeInOut(duration: 0.12)) { showChapterGrid.toggle() }
    }

    @ViewBuilder
    private var chapterGridOverlay: some View {
        if showChapterGrid {
            rotatedToRead { chapterGrid }
        }
    }

    private func handleReaderAppear() {
        keyMonitor.start(key: handleKey, scroll: handleScroll)
    }

    private func handleReaderDisappear() {
        keyMonitor.stop()
        model.flushCurrentState()
        cancelTransientTasks()
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    private func handleOpenGenerationChanged() {
        // A numeric issue jump keeps its prefix available for the next digit.
        if numberJumpGeneration != model.openGeneration { cancelNumberInput() }
        resetViewForNewComic()
    }

    private func handleRenderTick() {
        applyFitMode(container: containerSize, animated: false)
        flashCaption()
    }

    private func handleTransientMessage(_ message: String?) {
        if let message {
            flashToast(message)
        }
    }

    private func handleChaptersChanged() {
        preloadChapterThumbs()
    }

    @discardableResult
    private func handleDrop(_ urls: [URL]) -> Bool {
        model.open(urls: urls)
        return true
    }

    private func shortcutOverlayContent() -> some View {
        ShortcutsOverlay { router.showShortcuts = false }
    }

    @ViewBuilder
    private var shortcutOverlay: some View {
        if router.showShortcuts {
            rotatedToRead {
                shortcutOverlayContent()
            }
        }
    }

    private func preloadUpNextThumbnail() async {
        if let url = upNextChapter?.url {
            upNextThumbnail = await thumbCache.thumbnail(for: url, maxPixel: 240)
        } else {
            upNextThumbnail = nil
        }

        let cover: URL?
        if let comic = upNextIssue {
            var localCover = comic.coverURL
            if localCover == nil, comic.isArchive { localCover = await ArchiveCover.make(for: comic.url) }
            cover = localCover
        } else if let comic = upNextRemoteIssue {
            var issueCover: URL?
            if let sourceID = comic.sourceID,
               let plugin = SourcePluginStore.shared.plugin(id: sourceID), plugin.enabled {
                do {
                    if let resource = try await SourcePluginRuntime.shared.issueCover(for: plugin, comic: comic) {
                        issueCover = PluginResourceRegistry.shared.boundURL(for: resource)
                    }
                } catch {
                    // Preserve the existing series-cover fallback if issue-cover discovery fails.
                }
            }
            cover = issueCover
                ?? comic.coverRequest.map { PluginResourceRegistry.shared.boundURL(for: $0) }
                ?? comic.coverURL
        } else {
            cover = nil
        }
        if let cover { upNextIssueThumbnail = await thumbCache.thumbnail(for: cover, maxPixel: 240) }
        else { upNextIssueThumbnail = nil }
    }

    private func cancelTransientTasks() {
        cancelNumberInput()
        captionTask?.cancel()
        captionTask = nil
        toastTask?.cancel()
        toastTask = nil
    }

    /// Warm the thumbnail cache for the chapters so the T grid is fast when opened.
    /// A new preload cancels the previous one so chapter changes cannot build a queue of
    /// overlapping preload tasks.
    private func preloadChapterThumbs() {
        thumbnailTask?.cancel()
        thumbnailTask = nil

        let urls = model.chapterEntries.map(\.url)
        guard !urls.isEmpty else { return }

        let cache = thumbCache
        thumbnailTask = Task {
            await cache.preload(urls, maxPixel: 500)
        }
    }

    /// Uses the model's reading orientation for the HUD.
    private var isPortrait: Bool {
        readerSettings.readingLayout == .pages && model.readingPortrait
    }

    /// Wrap a full-screen overlay so it is oriented the same way as the page.
    @ViewBuilder
    private func rotatedToRead<Content: View>(
        @ViewBuilder _ content: @escaping () -> Content
    ) -> some View {
        GeometryReader { geo in
            content()
                .frame(
                    width: isPortrait ? geo.size.height : geo.size.width,
                    height: isPortrait ? geo.size.width : geo.size.height
                )
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: Pages

    /// The page content under the zoom/pan transform.
    @ViewBuilder
    private var pages: some View {
        if let img = model.current {
            RotatingImageView(image: img, rotate: model.readingPortrait)
        }
    }

    // MARK: Fit modes

    /// A new comic opened → drop the per-comic fit override back to the default and re-fit.
    private func resetViewForNewComic() {
        fitMode = .fit
        applyFitMode(container: containerSize, animated: false)
    }

    /// `Z`: snap back to the fitted view when zoomed in; only cycle Fit page → width → height →
    /// actual when already at the fit baseline. So one key both "fits" and changes the fit style.
    private func cycleFitMode() {
        if let img = model.current, containerSize.width > 0,
           zoom > fitBaseline(img, container: containerSize) + 0.01 {
            applyFitMode(container: containerSize, animated: true)
            flashToast("Fit to screen")
            return
        }
        let all = FitMode.allCases
        fitMode = all[(all.firstIndex(of: fitMode)! + 1) % all.count]
        applyFitMode(container: containerSize, animated: true)
        flashToast(fitMode.label)
    }

    /// The fit mode actually applied for a page. The default (`.fit`) is content-aware: a landscape
    /// (wide) page fills the width and pans vertically instead of shrinking to fit the whole page.
    /// Explicit modes chosen via `Z` (width/height/actual) are honored as-is.
    private func effectiveFitMode(_ img: DisplayImage, container: CGSize) -> FitMode {
        // In Vertical view, "fit to width" applies only to **originally-landscape** pages (wider than
        // tall); portrait-native pages fit the whole screen even though they're shown rotated.
        guard fitMode == .fit,
              model.readingPortrait, ReaderSettings.shared.fitWideToWidth else { return fitMode }
        return img.isPortrait ? .fit : .width
    }

    /// The starting (fitted) zoom for a page under the current mode — the "you're not zoomed" level.
    private func fitBaseline(_ img: DisplayImage, container: CGSize) -> CGFloat {
        return min(max(fitZoom(effectiveFitMode(img, container: container), img: img, container: container), 1),
                   maximumZoom(container: container))
    }

    /// Apply the current fit mode as the starting zoom over the fitted page.
    private func applyFitMode(container: CGSize, animated: Bool) {
        guard let img = model.current, container.width > 0, container.height > 0 else { return }

        let mode = effectiveFitMode(img, container: container)
        let target = min(
            max(fitZoom(mode, img: img, container: container), 1),
            maximumZoom(container: container)
        )

        let apply = {
            zoom = target

            if mode == .width {
                // Start at the top of the page rather than vertically centered.
                let fitted = fittedSize(img, container: container)
                let maxY = max(0, (zoom * fitted.height - container.height) / 2)
                pan = clampOffset(
                    CGSize(width: 0, height: maxY),
                    zoom: zoom,
                    container: container
                )
            } else {
                pan = .zero
            }
        }

        if animated {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85), apply)
        } else {
            apply()
        }
    }

    /// Zoom factor (>= 1) that realizes a fit mode relative to the page-fit size.
    private func fitZoom(_ mode: FitMode, img: DisplayImage, container: CGSize) -> CGFloat {
        let fitted = fittedSize(img, container: container)
        guard fitted.width > 0, fitted.height > 0 else { return 1 }

        switch mode {
        case .fit:
            return 1

        case .width:
            return container.width / fitted.width

        case .height:
            return container.height / fitted.height

        case .actual:
            let spin = model.readingPortrait && img.isPortrait
            let nativeW = spin
                ? CGFloat(img.cgImage.height)
                : CGFloat(img.cgImage.width)
            return nativeW / fitted.width
        }
    }

    /// The on-screen size of a page at zoom 1, mirroring RotatingImageView's fit + rotation.
    private func fittedSize(_ img: DisplayImage, container: CGSize) -> CGSize {
        let iw = CGFloat(img.cgImage.width)
        let ih = CGFloat(img.cgImage.height)
        let spin = model.readingPortrait && img.isPortrait
        let aspect = spin ? ih / iw : iw / ih
        return RotatingImageView.fit(aspect: aspect, in: container)
    }

    /// The actual base content size used by the zoom/pan geometry.
    /// The fitted content size used by the zoom/pan geometry.
    private func baseContentSize(container: CGSize) -> CGSize {
        guard let img = model.current else { return .zero }
        return fittedSize(img, container: container)
    }

    /// Maximum useful zoom for the current page. The upper limit adapts to source resolution so
    /// low-resolution pages do not pretend to offer useful extreme magnification, while large
    /// scans can still reach a little beyond native pixel size.
    private func maximumZoom(container: CGSize) -> CGFloat {
        guard container.width > 0, container.height > 0 else {
            return hardMaxZoom
        }

        guard let img = model.current else {
            return hardMaxZoom
        }

        let fitted = fittedSize(img, container: container)
        guard fitted.width > 0 else {
            return hardMaxZoom
        }

        let spin = model.readingPortrait && img.isPortrait
        let nativeWidth = spin
            ? CGFloat(img.cgImage.height)
            : CGFloat(img.cgImage.width)
        let actualZoom = max(1, nativeWidth / fitted.width)

        // Keep a little headroom beyond native size without allowing runaway magnification.
        return min(hardMaxZoom, max(minimumUsefulMaxZoom, actualZoom * 1.25))
    }

    // MARK: Zoom & pan

    /// Pinch-to-zoom anchored at the gesture's start point. The content point under the fingers
    /// remains fixed throughout the gesture.
    private func magnifyGesture(container: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomStart == nil {
                    zoomStart = zoom
                    panStart = pan
                }

                let start = zoomStart ?? zoom
                let basePan = panStart ?? pan
                let target = min(
                    max(start * value.magnification, 1),
                    maximumZoom(container: container)
                )

                zoom = target
                pan = anchoredPan(
                    target: target,
                    fromZoom: start,
                    fromPan: basePan,
                    anchor: value.startLocation,
                    container: container
                )
            }
            .onEnded { _ in
                pan = clampOffset(pan, zoom: zoom, container: container)
                zoomStart = nil
                panStart = nil
            }
    }

    /// Keeps the content point under anchor fixed as zoom changes.
    /// Math is relative to the container center, which is the scaleEffect anchor.
    private func anchoredPan(
        target: CGFloat,
        fromZoom: CGFloat,
        fromPan: CGSize,
        anchor: CGPoint,
        container: CGSize
    ) -> CGSize {
        guard fromZoom > 0 else { return fromPan }

        let cx = anchor.x - container.width / 2
        let cy = anchor.y - container.height / 2
        let ratio = target / fromZoom

        let newPan = CGSize(
            width: cx - ratio * (cx - fromPan.width),
            height: cy - ratio * (cy - fromPan.height)
        )

        return clampOffset(newPan, zoom: target, container: container)
    }

    private func panGesture(container: CGSize) -> some Gesture {
        DragGesture()
            .updating($dragOffset) { value, state, _ in
                state = zoom > 1 ? value.translation : .zero
            }
            .onEnded { value in
                guard zoom > 1 else { return }

                let moved = CGSize(
                    width: pan.width + value.translation.width,
                    height: pan.height + value.translation.height
                )
                pan = clampOffset(moved, zoom: zoom, container: container)
            }
    }

    /// Clamps pan using the actual fitted content dimensions rather than assuming that the
    /// image fills the entire reader at zoom 1. This prevents extra empty space at portrait
    /// or landscape page boundaries.
    private func clampOffset(_ offset: CGSize, zoom: CGFloat, container: CGSize) -> CGSize {
        guard zoom > 1 else { return .zero }

        let content = baseContentSize(container: container)
        guard content.width > 0, content.height > 0 else { return .zero }

        let maxX = max(0, (zoom * content.width - container.width) / 2)
        let maxY = max(0, (zoom * content.height - container.height) / 2)

        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func zoomBy(_ factor: CGFloat) {
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            zoom = min(
                max(zoom * factor, 1),
                maximumZoom(container: containerSize)
            )
            pan = clampOffset(pan, zoom: zoom, container: containerSize)
        }
    }

    /// Two-finger trackpad pan when zoomed. Returns true to consume the scroll event.
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard readerSettings.readingLayout == .pages, zoom > 1 else { return false }

        let moved = CGSize(
            width: pan.width + event.scrollingDeltaX,
            height: pan.height + event.scrollingDeltaY
        )
        pan = clampOffset(moved, zoom: zoom, container: containerSize)
        return true
    }

    /// Keyboard pan when zoomed. dx/dy are direction (+1 / -1); step is a fraction of the view.
    private func panBy(dx: CGFloat = 0, dy: CGFloat = 0) -> Bool {
        guard readerSettings.readingLayout == .pages, zoom > 1 else { return false }

        let step: CGFloat = 0.18
        let moved = CGSize(
            width: pan.width + dx * containerSize.width * step,
            height: pan.height + dy * containerSize.height * step
        )
        let clamped = clampOffset(moved, zoom: zoom, container: containerSize)

        let didMove = abs(clamped.width - pan.width) > 0.5 || abs(clamped.height - pan.height) > 0.5
        if didMove {
            withAnimation(.easeOut(duration: 0.12)) {
                pan = clamped
            }
        }
        return didMove
    }

    /// Pan while zoomed. If that direction is already at the page boundary, navigate to the
    /// adjacent page instead. This makes keyboard reading continuous at the edges.
    private func panOrNavigate(
        dx: CGFloat = 0,
        dy: CGFloat = 0,
        navigate: () -> Void
    ) {
        guard zoom > 1 else {
            navigate()
            return
        }

        if !panBy(dx: dx, dy: dy) {
            navigate()
        }
    }

    /// Double-click smart zoom: toggles between fit and a 2.5x view centered on the click point.
    private func smartZoom(at point: CGPoint, container: CGSize) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            if zoom > 1 {
                resetZoom()
            } else {
                let target: CGFloat = 2.5
                zoom = target
                pan = anchoredPan(
                    target: target,
                    fromZoom: 1,
                    fromPan: .zero,
                    anchor: point,
                    container: container
                )
            }
        }
    }

    private func resetZoom() {
        zoom = 1
        pan = .zero
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
    }

    /// Distance of a pinned pill's center from the window edge it hugs.
    private let overlayMargin: CGFloat = 60

    /// A thin red bar pinned to the bottom edge in reading orientation.
    private var upNextChapter: UpNextChapter? {
        guard model.current != nil, !showChapterGrid, !router.showShortcuts else { return nil }

        let entries = model.chapterEntries
        guard entries.count > 1,
              let currentOrdinal = entries.lastIndex(where: { $0.index <= model.index }),
              entries.indices.contains(currentOrdinal + 1)
        else { return nil }

        let next = entries[currentOrdinal + 1]

        let lastVisibleStart = next.index - 1
        guard model.index >= lastVisibleStart else { return nil }

        return UpNextChapter(
            ordinal: next.ordinal,
            page: next.page,
            index: next.index,
            url: next.url,
            name: next.name
        )
    }

    @ViewBuilder
    private var upNextOverlay: some View {
        if let session = router.readingListSession {
            if model.index >= session.bounds.upperBound - 1, let next = router.nextReadingListEntry {
                rotatedToRead {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button { openAdjacentReadingListStory(offset: 1) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Up Next · Reading list").font(.caption).foregroundStyle(.secondary)
                                    Text(next.title).font(.headline).lineLimit(2)
                                    Text([next.year, next.series ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Label(next.comicPath == nil ? "Needs chapter" : "Continue", systemImage: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(16).frame(width: 300, alignment: .leading)
                                .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
                                .overlay { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 1) }
                            }.buttonStyle(.plain).pointingHandCursor()
                        }.padding(.trailing, 58).padding(.bottom, 78)
                    }
                }
            }
        } else if let nextIssue = upNextIssuePresentation {
            rotatedToRead {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button { nextIssue.action() } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if let cg = upNextIssueThumbnail {
                                        CroppedCoverImage(image: cg, comicKey: nextIssue.comicKey)
                                    } else {
                                        Image(systemName: "book.closed.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white.opacity(0.45))
                                    }
                                }
                                .frame(width: 52, height: 74)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Up Next")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .textCase(.uppercase)
                                    Text(nextIssue.title)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    Text("Next issue in \(nextIssue.series)")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                    Label("Continue", systemImage: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.top, 2)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .padding(.leading, 2)
                            }
                            .padding(14)
                            .frame(width: 350, alignment: .leading)
                            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(.white.opacity(0.12), lineWidth: 1)
                            }
                            .shadow(radius: 18)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    .padding(.trailing, 58)
                    .padding(.bottom, 78)
                }
            }
        } else if let next = upNextChapter {
            rotatedToRead {
                VStack {
                    Spacer()

                    HStack {
                        Spacer()

                        Button {
                            model.jumpToChapter(orderedIndex: next.ordinal - 1)
                        } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if let cg = upNextThumbnail {
                                        CroppedCoverImage(image: cg, comicKey: model.currentComicKey)
                                    } else {
                                        Image(systemName: "bookmark.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white.opacity(0.45))
                                    }
                                }
                                .frame(width: 52, height: 74)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Up Next")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .textCase(.uppercase)

                                    Text(next.name)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                        .lineLimit(2)

                                    Text("Chapter \(next.ordinal)  •  p.\(next.page)")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.55))

                                    Label("Continue", systemImage: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.top, 2)
                                }

                                Image(systemName: "chevron.right")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .padding(.leading, 2)
                            }
                            .padding(14)
                            .frame(width: 330, alignment: .leading)
                            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(.white.opacity(0.12), lineWidth: 1)
                            }
                            .shadow(radius: 18)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    .padding(.trailing, 58)
                    .padding(.bottom, 78)
                }
            }
        }
    }

    @ViewBuilder
    private var readingProgressBar: some View {
        if model.current != nil, ReaderSettings.shared.showProgressBar {
            VStack(spacing: 0) {
                Spacer(minLength: 0)

                readerTimeline
                    .padding(.horizontal, readerSettings.timelineStyle == .minimal ? 0 : 8)
                    .padding(.vertical, 3)
            }
        }
    }

    @ViewBuilder
    private var readerTimeline: some View {
        switch readerSettings.timelineScope {
        case .chapter:
            chapterTimeline
        case .issue:
            issueTimeline
        case .series:
            seriesTimeline
        }
    }

    private var issueTimeline: some View {
        PageScrubber(
            urls: model.items,
            currentIndex: model.index,
            readingDirection: readerSettings.readingDirection,
            cache: thumbCache,
            style: readerSettings.timelineStyle,
            showChapterMarkers: readerSettings.showChapterMarkers,
            chapterIndices: model.chapterEntries.map(\.index),
            onSelect: { index in
                model.goTo(index: index)
            }
        )
    }

    @ViewBuilder
    private var chapterTimeline: some View {
        if let range = currentChapterRange, range.end > range.start {
            PageScrubber(
                urls: Array(model.items[range.start..<range.end]),
                currentIndex: model.index - range.start,
                readingDirection: readerSettings.readingDirection,
                cache: thumbCache,
                style: readerSettings.timelineStyle,
                showChapterMarkers: false,
                chapterIndices: [],
                onSelect: { index in
                    model.goTo(index: range.start + index)
                }
            )
        } else {
            issueTimeline
        }
    }

    @ViewBuilder
    private var seriesTimeline: some View {
        let comics = seriesTimelineComics
        if comics.count > 1, let current = currentLibraryComic {
            SeriesScrubber(
                comics: comics,
                currentComicKey: currentComicKeyForTimeline(current),
                currentIndex: model.index,
                currentPageCount: model.items.count,
                showChapterMarkers: readerSettings.showChapterMarkers,
                chapterIndices: model.chapterEntries.map(\.index),
                readingDirection: readerSettings.readingDirection,
                cache: thumbCache,
                style: readerSettings.timelineStyle,
                onSelect: handleSeriesTimelineSelection
            )
        } else {
            issueTimeline
        }
    }

    private var currentChapterRange: (start: Int, end: Int)? {
        let entries = model.chapterEntries
        guard !model.items.isEmpty else { return nil }

        let start: Int
        let nextEnd: Int

        if let current = entries.lastIndex(where: { $0.index <= model.index }) {
            start = entries[current].index
            nextEnd = entries.indices.contains(current + 1)
                ? entries[current + 1].index
                : model.items.count
        } else {
            start = 0
            nextEnd = entries.first?.index ?? model.items.count
        }

        guard start < nextEnd else { return nil }
        return (start, nextEnd)
    }

    private var currentLibraryComic: Comic? {
        guard let key = model.currentComicKey else { return nil }
        return library.comics.first { $0.readingKey == key }
    }

    private var seriesTimelineComics: [Comic] {
        guard let current = currentLibraryComic else { return [] }
        guard LibraryIssueNavigation.isSeriesFolder(current.url.deletingLastPathComponent(), roots: library.folders) else { return [current] }
        return library.comics
            .filter { $0.series == current.series }
            .sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    private var upNextIssue: Comic? {
        guard model.current != nil,
              model.items.indices.contains(model.index),
              model.index == model.items.count - 1,
              let current = currentLibraryComic else { return nil }
        let parent = current.url.deletingLastPathComponent().standardizedFileURL
        guard LibraryIssueNavigation.isSeriesFolder(parent, roots: library.folders) else { return nil }
        let comics = library.comics
            .filter { $0.url.deletingLastPathComponent().standardizedFileURL == parent }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let currentKey = current.readingKey
        guard let index = comics.firstIndex(where: { $0.readingKey == currentKey }),
              comics.indices.contains(index + 1) else { return nil }
        return comics[index + 1]
    }

    private var upNextRemoteIssue: RemoteComic? {
        guard model.current != nil,
              model.items.indices.contains(model.index),
              model.index == model.items.count - 1,
              currentLibraryComic == nil else { return nil }
        return adjacentRemoteIssue(offset: 1)
    }

    private var upNextIssuePresentation: (title: String, series: String, comicKey: String, action: () -> Void)? {
        if let comic = upNextIssue {
            return (comic.title, comic.series, comic.readingKey, { router.openNextIssue(comic) })
        }
        if let comic = upNextRemoteIssue {
            return (comic.title, comic.series ?? comic.title, comic.readingKey, { openAdjacentRemoteIssue(comic, startIndex: 0) })
        }
        return nil
    }

    private func adjacentIssue(offset: Int) -> Comic? {
        guard let current = currentLibraryComic else { return nil }
        let parent = current.url.deletingLastPathComponent().standardizedFileURL
        guard LibraryIssueNavigation.isSeriesFolder(parent, roots: library.folders) else { return nil }
        let siblings = library.comics
            .filter { $0.url.deletingLastPathComponent().standardizedFileURL == parent }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard let currentIndex = siblings.firstIndex(where: {
            $0.readingKey == current.readingKey
        }) else { return nil }
        let targetIndex = currentIndex + offset
        return siblings.indices.contains(targetIndex) ? siblings[targetIndex] : nil
    }

    private func adjacentRemoteIssue(offset: Int) -> RemoteComic? {
        guard let currentPage = model.currentComicKey else { return nil }
        return BrowseState.shared.adjacentIssue(currentPage: currentPage, offset: offset)
    }

    private func openAdjacentRemoteIssue(_ comic: RemoteComic, startIndex: Int) {
        let origin = router.readerOrigin
        Task { @MainActor in
            do {
                try await PluginComicOpener.open(comic, router: router, origin: origin, startIndex: startIndex)
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func navigateIssueBoundary(backward: Bool) {
        guard model.items.indices.contains(model.index) else { return }
        if let session = router.readingListSession {
            if backward, model.index <= session.bounds.lowerBound {
                openAdjacentReadingListStory(offset: -1)
            } else if !backward, model.index >= session.bounds.upperBound - 1 {
                openAdjacentReadingListStory(offset: 1)
            } else if backward { model.prev() }
            else { model.next() }
            return
        }
        if backward, model.index == 0 {
            if let previous = adjacentIssue(offset: -1) {
                router.openAdjacentIssue(previous, startIndex: -1)
            } else if let previous = adjacentRemoteIssue(offset: -1) {
                openAdjacentRemoteIssue(previous, startIndex: -1)
            } else {
                model.prev()
            }
        } else if !backward, model.index == model.items.count - 1 {
            if let next = adjacentIssue(offset: 1) {
                router.openAdjacentIssue(next, startIndex: 0)
            } else if let next = adjacentRemoteIssue(offset: 1) {
                openAdjacentRemoteIssue(next, startIndex: 0)
            } else {
                model.next()
            }
        } else if backward {
            model.prev()
        } else {
            model.next()
        }
    }

    private func openAdjacentReadingListStory(offset: Int) {
        Task { @MainActor in
            do { try await router.openAdjacentReadingListEntry(offset: offset) }
            catch { flashToast(error.localizedDescription) }
        }
    }

    private func currentComicKeyForTimeline(_ comic: Comic) -> String {
        comic.readingKey
    }

    private func handleSeriesTimelineSelection(_ comic: Comic, _ fraction: Double) {
        let knownCount = comic == currentLibraryComic
            ? model.items.count
            : max(comic.progress?.count ?? 0, comic.pageCount)

        let startIndex: Int? = knownCount > 1
            ? Int((min(max(fraction, 0), 1) * Double(knownCount - 1)).rounded())
            : nil

        if comic == currentLibraryComic {
            if let startIndex {
                model.goTo(index: startIndex)
            } else {
                model.first()
            }
        } else if comic.isRemote {
            model.openRemote(comic, startIndex: startIndex)
        } else {
            model.open(urls: [comic.url], startIndex: startIndex)
        }
    }

    private var pinnedOverlays: some View {
        GeometryReader { geometry in
            let size = geometry.size

            captionPill
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .position(
                    isPortrait
                        ? CGPoint(x: size.width - overlayMargin, y: size.height / 2)
                        : CGPoint(x: size.width / 2, y: size.height - overlayMargin)
                )

            toastPill
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .position(
                    isPortrait
                        ? CGPoint(x: overlayMargin, y: size.height / 2)
                        : CGPoint(x: size.width / 2, y: overlayMargin)
                )
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var captionPill: some View {
        if model.currentName != nil {
            HStack(spacing: 8) {
                if model.isCurrentChapter {
                    Circle()
                        .fill(.red)
                        .frame(width: 11, height: 11)
                }

                Text(model.counter)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
            .opacity(captionOpacity)
        }
    }

    @ViewBuilder
    private var toastPill: some View {
        if !toast.isEmpty {
            pill(toast)
                .opacity(toastOpacity)
        }
    }

    private var chapterGrid: some View {
        ChapterGridOverlay(
            entries: model.chapterEntries,
            currentIndex: model.index,
            totalPageCount: model.items.count,
            cache: thumbCache,
            pageIndex: $chapterGridPage,
            onSelect: { index in
                model.goTo(index: index)
                withAnimation(.easeInOut(duration: 0.12)) {
                    showChapterGrid = false
                }
            },
            onClose: {
                withAnimation(.easeInOut(duration: 0.12)) {
                    showChapterGrid = false
                }
            },
            onRename: { index, name in model.renameChapter(atIndex: index, to: name) },
            onDelete: { index in model.deleteChapter(atIndex: index) },
            previousPageCount: pagesBeforeCurrent,
            onDeletePrevious: canTrimCurrentArchive ? {
                confirmDeleteReadChapters = true
            } : nil
        )
        .overlay {
            if isTrimmingArchive {
                ZStack {
                    Color.black.opacity(0.72)
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Preparing trimmed archive…")
                            .font(.callout)
                    }
                    .foregroundStyle(.white)
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .transition(.opacity)
    }

    private var pageRangeBeforeCurrent: Range<Int>? {
        guard model.index > 0, model.index < model.items.count else { return nil }
        return 0..<model.index
    }

    private var pagesBeforeCurrent: Int { pageRangeBeforeCurrent?.count ?? 0 }

    private var canTrimCurrentArchive: Bool {
        guard let key = model.currentComicKey, let range = pageRangeBeforeCurrent,
              range.count > 0, model.items.count > range.count else { return false }
        let url = URL(fileURLWithPath: key)
        return url.isFileURL && ["cbz", "cbr"].contains(url.pathExtension.lowercased())
    }

    private var deleteReadTitle: String {
        "Delete \(pagesBeforeCurrent) page\(pagesBeforeCurrent == 1 ? "" : "s") before this page?"
    }

    private var deleteReadButtonTitle: String {
        "Delete \(pagesBeforeCurrent) previous page\(pagesBeforeCurrent == 1 ? "" : "s")"
    }

    private var deleteReadMessage: String {
        guard let key = model.currentComicKey else { return "This cannot be undone." }
        if URL(fileURLWithPath: key).pathExtension.lowercased() == "cbr" {
            return "Every page before the current page will be removed, including the cover and front matter. This page and everything after it will remain. The app will create a trimmed CBZ, then delete the original CBR."
        }
        return "Every page before the current page will be removed, including the cover and front matter. This page and everything after it will remain. The original CBZ will be deleted after the trimmed archive is verified."
    }

    private func deleteReadChapters() {
        guard canTrimCurrentArchive,
              let key = model.currentComicKey,
              let range = pageRangeBeforeCurrent,
              model.items.indices.contains(model.index) else { return }
        let archive = URL(fileURLWithPath: key).standardizedFileURL
        let oldIndex = model.index
        let pagesToRemove = Array(model.items[range])
        let currentPage = model.items[oldIndex]

        isTrimmingArchive = true
        Task { @MainActor in
            defer { isTrimmingArchive = false }
            let mappedPaths = await ArchiveSessionManager.shared.entryPaths(
                for: pagesToRemove + [currentPage],
                in: archive
            )
            guard let mappedPaths, mappedPaths.count == pagesToRemove.count + 1 else {
                archiveEditError = "Could not map the pages in the open archive. Reopen it and try again."
                return
            }

            guard await ArchiveCover.preserveThumbnail(for: archive) else {
                archiveEditError = "Could not save the comic cover thumbnail, so no pages were deleted."
                return
            }

            model.flushCurrentState()
            var savedState = CentralStore.loadState(forKey: CentralStore.key(for: archive)) ?? ComicState()
            await ArchiveSessionManager.shared.remove(archive)

            do {
                let removedEntries = Set(mappedPaths.dropLast())
                let currentEntry = mappedPaths[mappedPaths.count - 1]
                let result = try await ArchiveChapterEditor.trim(
                    archive: archive,
                    removing: removedEntries
                )
                ArchiveCover.copyPreservedThumbnail(from: archive, to: result.archiveURL)

                savedState.chapters.removeAll { removedEntries.contains($0) }
                savedState.chapterNames = savedState.chapterNames.filter {
                    !removedEntries.contains($0.key)
                }
                savedState.lastPage = currentEntry
                savedState.lastIndex = max(0, oldIndex - pagesToRemove.count)
                savedState.pageCount = result.remainingPageCount
                savedState.path = CentralStore.key(for: result.archiveURL)
                savedState.lastReadAt = Date()
                let stateKey = CentralStore.key(for: result.archiveURL)
                if let data = try? JSONEncoder().encode(savedState) {
                    try data.write(to: CentralStore.stateURL(for: stateKey), options: .atomic)
                }

                LibraryModel.shared.rescan()
                model.open(urls: [result.archiveURL], startIndex: max(0, oldIndex - pagesToRemove.count))
                showChapterGrid = false
                if let retainedOriginal = result.retainedOriginalURL {
                    flashToast("Trimmed, but couldn’t remove original: \(retainedOriginal.lastPathComponent)")
                } else {
                    flashToast("Deleted \(result.removedPageCount) pages · original removed")
                }
            } catch {
                model.open(urls: [archive], startIndex: oldIndex)
                archiveEditError = error.localizedDescription
            }
        }
    }

    // MARK: Transient overlays

    private func flashCaption() {
        guard captionEnabled else { return }

        captionTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            captionOpacity = 1
        }

        captionTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }

            withAnimation(.easeIn(duration: 0.5)) {
                captionOpacity = 0
            }
        }
    }

    private func toggleCaption() {
        captionEnabled.toggle()

        if captionEnabled {
            flashCaption()
        } else {
            captionTask?.cancel()
            captionTask = nil
            withAnimation(.easeIn(duration: 0.25)) {
                captionOpacity = 0
            }
        }
    }

    private func flashToast(_ text: String) {
        toast = text
        toastTask?.cancel()

        withAnimation(.easeOut(duration: 0.15)) {
            toastOpacity = 1
        }

        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }

            withAnimation(.easeIn(duration: 0.5)) {
                toastOpacity = 0
            }
        }
    }

    private func cancelNumberInput() {
        numberTask?.cancel()
        numberTask = nil
        numberInput.cancel()
        numberIssueContext = nil
        numberJumpGeneration = nil
        numberToken = UUID()
    }

    private func scheduleNumberJump() {
        numberTask?.cancel()
        let token = UUID()
        numberToken = token
        let generation = model.openGeneration
        guard let window = NSApp.keyWindow else { cancelNumberInput(); return }
        numberTask = Task { @MainActor in
            guard !Task.isCancelled, token == numberToken else { return }
            guard router.route == .reader, generation == model.openGeneration,
                  NSApp.isActive, NSApp.keyWindow === window, NSApp.modalWindow == nil,
                  !(window.firstResponder is NSTextView), !showChapterGrid, !router.showShortcuts,
                  (!model.isOpening || numberJumpGeneration == model.openGeneration) else { cancelNumberInput(); return }
            guard var number = numberInput.resolve(maximum: Int.max) else { return }
            let chapters = model.chapterEntries
            if numberIssueContext == nil, !chapters.isEmpty {
                guard let resolved = numberInput.resolve(maximum: chapters.count) else { return }
                number = resolved
                model.jumpToChapter(orderedIndex: number - 1)
                flashToast("Chapter \(number) of \(chapters.count)")
                return
            }
            guard model.isLocalSource, let current = numberIssueContext else {
                flashToast("No chapters or local issue folder available."); return
            }
            do {
                let target: URL
                do {
                    target = try await NumberedIssueNavigator.shared.target(number: number, current: current, libraryRoots: library.folders)
                } catch NumberedIssueNavigator.Failure.outsideRange(let count) {
                    guard !Task.isCancelled, token == numberToken, generation == model.openGeneration,
                          let resolved = numberInput.resolve(maximum: count) else { return }
                    number = resolved
                    target = try await NumberedIssueNavigator.shared.target(number: number, current: current, libraryRoots: library.folders)
                }
                guard !Task.isCancelled, token == numberToken, generation == model.openGeneration,
                      router.route == .reader, NSApp.isActive, NSApp.keyWindow === window,
                      NSApp.modalWindow == nil, !(window.firstResponder is NSTextView),
                      !showChapterGrid, !router.showShortcuts, model.chapterEntries.isEmpty else { return }
                if target.path != model.currentComicKey || model.isOpening {
                    numberJumpGeneration = model.openGeneration + 1
                    router.openAdjacentIssue(ReadingListSupport.comic(at: target.path), startIndex: 0)
                } else { model.first() }
                flashToast("Issue \(number): \(target.deletingPathExtension().lastPathComponent)")
            } catch is CancellationError {
                // Leaving the reader or entering another number supersedes this request.
            } catch {
                guard !Task.isCancelled, token == numberToken else { return }
                flashToast(error.localizedDescription)
            }
        }
    }

    // MARK: Keys

    /// Handles navigation and reader shortcuts. Printable shortcuts use the actual characters
    /// where possible so they are less dependent on physical key positions / keyboard layout.
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if flags.contains(.command), !flags.contains(.shift), !flags.contains(.option), !flags.contains(.control),
           event.charactersIgnoringModifiers?.lowercased() == "c",
           router.route == .reader, NSApp.modalWindow == nil,
           !(NSApp.keyWindow?.firstResponder is NSTextView) {
            flashToast(model.copyCurrentPage() ? "Page copied" : "Wait for the page to finish loading")
            return true
        }
        guard !flags.contains(.command), !flags.contains(.option), !flags.contains(.control),
              router.route == .reader, NSApp.modalWindow == nil,
              !(NSApp.keyWindow?.firstResponder is NSTextView) else { return false }

        let shift = flags.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // While the chapter grid is open, keys drive it and are swallowed.
        if showChapterGrid {
            switch event.keyCode {
            case 53: // Esc
                withAnimation(.easeInOut(duration: 0.12)) {
                    showChapterGrid = false
                }

            case 123: // Left
                chapterGridPage = max(0, chapterGridPage - 1)

            case 124: // Right
                let maxPage = max(0, (model.chapterEntries.count - 1) / 6)
                chapterGridPage = min(maxPage, chapterGridPage + 1)

            default:
                if key == "t" {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        showChapterGrid = false
                    }
                }
            }

            return true
        }

        if let deadline = numberInput.deadline, ProcessInfo.processInfo.systemUptime >= deadline { cancelNumberInput() }
        if router.showShortcuts {
            cancelNumberInput()
        } else if !shift, key.utf8.count == 1, let byte = key.utf8.first, (48...57).contains(byte) {
            guard !event.isARepeat, (!model.isOpening || numberJumpGeneration == model.openGeneration),
                  !model.items.isEmpty || numberJumpGeneration == model.openGeneration else { return true }
            let now = ProcessInfo.processInfo.systemUptime
            if let deadline = numberInput.deadline, now >= deadline { cancelNumberInput() }
            if numberInput.digits.isEmpty, model.chapterEntries.isEmpty, model.isLocalSource,
               let key = model.currentComicKey {
                numberIssueContext = URL(fileURLWithPath: key)
            }
            numberInput.append(Int(byte - 48), at: now)
            scheduleNumberJump()
            return true
        } else if !numberInput.digits.isEmpty {
            if event.keyCode == 53 { cancelNumberInput(); flashToast("Number entry cleared"); return true }
            if event.keyCode == 36 || event.keyCode == 76 { cancelNumberInput(); return true }
            if event.keyCode == 51 {
                numberInput.removeLast(at: ProcessInfo.processInfo.systemUptime)
                if numberInput.digits.isEmpty { cancelNumberInput(); flashToast("Number entry cleared") }
                else {
                    scheduleNumberJump()
                }
                return true
            }
            cancelNumberInput()
        } else {
            // Also stop an issue inspection when another navigation command arrives.
            cancelNumberInput()
        }

        // Navigation/function keys remain key-code based because they are not layout-dependent.
        // In RTL, the horizontal arrow meaning is reversed: the left arrow advances and the right
        // arrow goes back. Pan directions remain physical so zoomed pages can be explored naturally.
        let rightArrowAdvances = readerSettings.readingDirection.rightArrowAdvances

        switch event.keyCode {
        case 53: // Esc leaves the reader while preserving the window's fullscreen state.
            if router.showShortcuts {
                withAnimation(.easeInOut(duration: 0.12)) {
                    router.showShortcuts = false
                }
                return true
            }
            if router.route == .reader {
                router.escapeBack()
            }
            // Consume Escape so macOS does not exit fullscreen implicitly.
            return true

        case 123: // Left
            if shift {
                flashToast(rightArrowAdvances ? model.prevChapter() : model.nextChapter())
            } else {
                panOrNavigate(dx: 1) {
                    navigateIssueBoundary(backward: rightArrowAdvances)
                }
            }
            return true

        case 124: // Right
            if shift {
                flashToast(rightArrowAdvances ? model.nextChapter() : model.prevChapter())
            } else {
                panOrNavigate(dx: -1) {
                    navigateIssueBoundary(backward: !rightArrowAdvances)
                }
            }
            return true

        case 126: // Up
            if shift {
                flashToast(model.prevChapter())
            } else {
                panOrNavigate(dy: 1) { model.prev() }
            }
            return true

        case 125: // Down
            if shift {
                flashToast(model.nextChapter())
            } else {
                panOrNavigate(dy: -1) { model.next() }
            }
            return true

        case 49: // Space
            model.next()
            return true

        case 115: // Home
            model.first()
            return true

        case 119: // End
            model.last()
            return true

        default:
            break
        }

        // Layout-aware printable shortcuts.
        switch key {
        case "t": // Chapter thumbnail grid
            toggleChapterGrid()
            return true

        case "q": // Start of current chapter
            model.firstOfChapter()
            return true

        case "w": // End of current chapter
            model.lastOfChapter()
            return true

        case "o": // Start of the comic
            model.first()
            return true

        case "c": // Toggle chapter
            flashToast(model.toggleChapter())
            return true

        case "h": // Caption
            toggleCaption()
            return true

        case "r": // Reading rotation
            flashToast(shift ? model.toggleDefaultReadingRotation() : model.toggleReadingRotation())
            return true

        case "z": // Fit mode
            cycleFitMode()
            return true

        case "+", "=": // Zoom in / keypad +
            zoomBy(1.25)
            return true

        case "-": // Zoom out
            zoomBy(0.8)
            return true

        case "p": // End of the comic
            model.last()
            return true

        case "/": // Shift + / = help
            if shift {
                withAnimation(.easeInOut(duration: 0.12)) {
                    router.showShortcuts.toggle()
                }
                return true
            }
            return false

        default:
            break
        }

        return false
    }

}

/// Hides the mouse pointer after 3 seconds of mouse inactivity while the app is active.
///
/// Mouse movement immediately reveals the cursor and restarts the three-second countdown. The
/// mouse-moved settings changed on the app's windows are restored when the app view disappears.
@MainActor
final class CursorAutohider {
    private var monitor: Any?
    private var idle: Task<Void, Never>?
    private let idleSeconds: Double = 3

    // Mouse-moved events are enabled on visible app windows and restored when this view disappears.
    private var trackedWindows: [(window: NSWindow, acceptsMouseMovedEvents: Bool)] = []
    private var keyWindowObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var resignationObserver: NSObjectProtocol?

    func start() {
        stop(reveal: true)
        NSCursor.setHiddenUntilMouseMoves(false)

        NSApp.windows.filter(\.isVisible).forEach(trackWindow)

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [
                .mouseMoved,
                .leftMouseDragged,
                .rightMouseDragged,
                .otherMouseDragged
            ]
        ) { [weak self] event in
            self?.mouseMoved(event)
            return event
        }

        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, let window = notification.object as? NSWindow else { return }
                self.trackWindow(window)
                self.bump()
            }
        }

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.bump()
            }
        }

        resignationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reveal()
            }
        }

        bump()
    }

    func stop() {
        stop(reveal: true)
    }

    private func stop(reveal: Bool) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        idle?.cancel()
        idle = nil

        if let observer = keyWindowObserver {
            NotificationCenter.default.removeObserver(observer)
            keyWindowObserver = nil
        }

        if let observer = activationObserver {
            NotificationCenter.default.removeObserver(observer)
            activationObserver = nil
        }

        if let observer = resignationObserver {
            NotificationCenter.default.removeObserver(observer)
            resignationObserver = nil
        }

        for entry in trackedWindows {
            entry.window.acceptsMouseMovedEvents = entry.acceptsMouseMovedEvents
        }
        trackedWindows.removeAll()

        if reveal {
            NSCursor.setHiddenUntilMouseMoves(false)
        }
    }

    private func trackWindow(_ window: NSWindow?) {
        guard let window else { return }
        guard !trackedWindows.contains(where: { $0.window === window }) else { return }

        let previous = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        trackedWindows.append((window: window, acceptsMouseMovedEvents: previous))
    }

    private func mouseMoved(_ event: NSEvent) {
        guard NSApp.isActive else { return }
        trackWindow(event.window)
        bump()
    }

    private func reveal() {
        idle?.cancel()
        idle = nil
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    /// Mouse movement immediately reveals the cursor and restarts the three-second countdown.
    private func bump() {
        guard NSApp.isActive else { return }

        NSCursor.setHiddenUntilMouseMoves(false)
        idle?.cancel()

        idle = Task { [weak self] in
            guard let self else { return }

            try? await Task.sleep(for: .seconds(self.idleSeconds))
            guard !Task.isCancelled else { return }

            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

/// A virtualized strip of upright pages. Scroll position and keyboard/chapter jumps share the
/// existing reader index, so switching layouts and leaving the reader retain the same progress.
/// Native scrolling keeps large page surfaces composited and retains only nearby image views.
private struct NativeContinuousComicReader: NSViewRepresentable {
    let model: AppModel
    let makeContextMenu: () -> NSMenu
    func makeCoordinator() -> Coordinator { Coordinator(model: model, makeContextMenu: makeContextMenu) }
    func makeNSView(context: Context) -> ContinuousReaderScrollView {
        let scroll = ContinuousReaderScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = true
        scroll.backgroundColor = .black
        scroll.automaticallyAdjustsContentInsets = false
        let document = ContinuousReaderDocument()
        document.wantsLayer = true
        document.layer?.backgroundColor = NSColor.black.cgColor
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scroll = scroll
        scroll.didLayout = { [weak coordinator = context.coordinator] in coordinator?.layoutPages() }
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            MainActor.assumeIsolated { coordinator?.scrolled() }
        }
        scroll.makeContextMenu = makeContextMenu
        document.makeContextMenu = makeContextMenu
        scroll.setAccessibilityLabel("Continuous comic reader")
        return scroll
    }
    func updateNSView(_ scroll: ContinuousReaderScrollView, context: Context) {
        context.coordinator.makeContextMenu = makeContextMenu
        scroll.makeContextMenu = makeContextMenu
        (scroll.documentView as? ContinuousReaderDocument)?.makeContextMenu = makeContextMenu
        context.coordinator.synchronize()
    }
    static func dismantleNSView(_ scroll: ContinuousReaderScrollView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
        for task in coordinator.tasks.values { task.cancel() }
        scroll.didLayout = nil
    }

    @MainActor final class Coordinator {
        let model: AppModel
        var makeContextMenu: () -> NSMenu
        weak var scroll: ContinuousReaderScrollView?
        var observer: NSObjectProtocol?
        var tasks: [Int: Task<Void, Never>] = [:]
        private var hosts: [Int: ContinuousReaderPageHost] = [:]
        private var aspects: [CGFloat] = []
        private var starts: [CGFloat] = []
        private var heights: [CGFloat] = []
        private var contentWidth: CGFloat = 0
        private var viewportWidth: CGFloat = 0
        private var pendingJump: Int?
        private var visiblePage: Int
        private var updating = false

        init(model: AppModel, makeContextMenu: @escaping () -> NSMenu) {
            self.model = model
            self.makeContextMenu = makeContextMenu
            visiblePage = model.index
            pendingJump = model.index
        }
        func synchronize() {
            if aspects.count != model.items.count {
                aspects = Array(aspects.prefix(model.items.count))
                aspects += Array(repeating: 2.0 / 3.0, count: model.items.count - aspects.count)
            }
            if model.index != visiblePage { pendingJump = model.index; visiblePage = model.index }
            layoutPages()
        }
        private func page(at y: CGFloat) -> Int {
            guard !starts.isEmpty else { return 0 }
            var low = 0, high = starts.count
            while low + 1 < high {
                let mid = (low + high) / 2
                if starts[mid] <= y { low = mid } else { high = mid }
            }
            return low
        }
        func layoutPages() {
            guard !updating, let scroll, let document = scroll.documentView,
                  scroll.contentSize.width > 0, !aspects.isEmpty else { return }
            updating = true
            defer { updating = false }
            let offset = scroll.contentView.bounds.minY
            let anchor = page(at: offset)
            let fraction = heights.indices.contains(anchor) ? max(0, (offset - starts[anchor]) / heights[anchor]) : 0
            viewportWidth = scroll.contentSize.width
            contentWidth = min(1000, viewportWidth)
            heights = aspects.map { contentWidth / max(0.01, $0) }
            starts = []; starts.reserveCapacity(heights.count)
            var total: CGFloat = 0
            for height in heights { starts.append(total); total += height }
            document.setFrameSize(NSSize(width: viewportWidth, height: max(total, scroll.contentSize.height)))
            let destination: CGFloat
            if let pendingJump, starts.indices.contains(pendingJump) {
                destination = starts[pendingJump]
                self.pendingJump = nil
            } else { destination = starts[anchor] + heights[anchor] * fraction }
            let limit = max(0, document.frame.height - scroll.contentSize.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(max(0, destination), limit)))
            scroll.reflectScrolledClipView(scroll.contentView)
            updateHosts()
        }
        func scrolled() {
            guard !updating, let scroll, !starts.isEmpty else { return }
            let line = scroll.contentView.bounds.minY + min(100, scroll.contentSize.height * 0.15)
            let current = page(at: line)
            visiblePage = current
            if model.index != current { model.goTo(index: current) }
            updateHosts()
        }
        private func updateHosts() {
            guard let scroll, let document = scroll.documentView, !starts.isEmpty else { return }
            let bounds = scroll.contentView.bounds
            let first = max(0, page(at: bounds.minY) - 1)
            let last = min(starts.count - 1, page(at: bounds.maxY) + 1)
            let wanted = Set(first...last)
            for index in Array(hosts.keys) where !wanted.contains(index) {
                hosts.removeValue(forKey: index)?.removeFromSuperview()
                tasks.removeValue(forKey: index)?.cancel()
            }
            for index in first...last {
                let host: ContinuousReaderPageHost
                if let existing = hosts[index] { host = existing }
                else {
                    host = ContinuousReaderPageHost(page: index)
                    host.image.makeContextMenu = { [weak self] in self?.makeContextMenu() }
                    host.retry = { [weak self] in self?.load(index) }
                    hosts[index] = host
                    document.addSubview(host)
                    load(index)
                }
                host.frame = CGRect(x: (viewportWidth - contentWidth) / 2,
                    y: starts[index], width: contentWidth, height: heights[index])
            }
        }
        private func load(_ index: Int) {
            guard tasks[index] == nil, let host = hosts[index] else { return }
            host.showLoading()
            let pixels = min(4096, Int(max(1, contentWidth) * (scroll?.window?.backingScaleFactor ?? 2) * 2))
            tasks[index] = Task { @MainActor [weak self] in
                guard let self else { return }
                let image = await model.continuousPage(at: index, maxPixel: pixels)
                guard !Task.isCancelled, let host = hosts[index] else { return }
                tasks[index] = nil
                if let image {
                    host.show(image.cgImage)
                    aspects[index] = CGFloat(image.cgImage.width) / CGFloat(image.cgImage.height)
                    layoutPages()
                } else { host.showFailure() }
            }
        }
    }
}

private final class ContinuousReaderDocument: NSView {
    var makeContextMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
    override var isFlipped: Bool { true }
}
private final class ContinuousReaderScrollView: NSScrollView {
    var makeContextMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
    var didLayout: (() -> Void)?
    override func layout() { super.layout(); didLayout?() }
}
private final class ContinuousReaderPageHost: NSView {
    let image = ContinuousReaderImageView()
    let label = NSTextField(labelWithString: "")
    let retryButton = NSButton(title: "Retry page", target: nil, action: nil)
    var retry: (() -> Void)?
    init(page: Int) {
        super.init(frame: .zero)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityLabel("Page \(page + 1)")
        label.stringValue = "Loading page \(page + 1)…"
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        retryButton.target = self; retryButton.action = #selector(retryClicked)
        retryButton.isHidden = true
        addSubview(image); addSubview(label); addSubview(retryButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        image.frame = bounds
        label.frame = CGRect(x: 0, y: bounds.midY, width: bounds.width, height: 24)
        retryButton.frame = CGRect(x: bounds.midX - 50, y: bounds.midY - 34, width: 100, height: 28)
    }
    func showLoading() { label.isHidden = false; retryButton.isHidden = true }
    func show(_ cg: CGImage) {
        image.image = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        label.isHidden = true; retryButton.isHidden = true
    }
    func showFailure() { label.stringValue = "This page couldn't load"; label.isHidden = false; retryButton.isHidden = false }
    @objc private func retryClicked() { retry?() }
}

/// Native and SwiftUI readers build their menus from the same actions and current settings.
private final class ContinuousReaderImageView: NSImageView {
    var makeContextMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
}

@MainActor
private struct ReaderMenuItem: Identifiable {
    let id = UUID()
    let title: String
    var key: KeyEquivalent?
    var modifiers: EventModifiers
    var enabled: Bool
    var isOn: Bool?
    var children: [ReaderMenuItem]?
    var action: () -> Void
    var isSeparator = false

    init(_ title: String, key: KeyEquivalent? = nil, modifiers: EventModifiers = [],
         enabled: Bool = true, isOn: Bool? = nil, children: [ReaderMenuItem]? = nil,
         action: @escaping () -> Void = {}) {
        self.title = title; self.key = key; self.modifiers = modifiers
        self.enabled = enabled; self.isOn = isOn; self.children = children; self.action = action
    }
    static var separator: ReaderMenuItem {
        var item = ReaderMenuItem(""); item.isSeparator = true; return item
    }
    var shortcut: KeyboardShortcut? { key.map { KeyboardShortcut($0, modifiers: modifiers) } }
}

private struct ReaderContextMenuContent: View {
    let items: [ReaderMenuItem]
    var body: some View {
        ForEach(items) { item in
            if item.isSeparator {
                Divider()
            } else if let children = item.children {
                Menu(item.title) { ReaderContextMenuContent(items: children) }.disabled(!item.enabled)
            } else if let isOn = item.isOn {
                Toggle(item.title, isOn: Binding(get: { isOn }, set: { _ in item.action() }))
                    .keyboardShortcut(item.shortcut).disabled(!item.enabled)
            } else {
                Button(item.title, action: item.action).keyboardShortcut(item.shortcut).disabled(!item.enabled)
            }
        }
    }
}

@MainActor
private final class NativeReaderContextMenu: NSMenu {
    init(items: [ReaderMenuItem]) {
        super.init(title: "")
        autoenablesItems = false
        for entry in items {
            if entry.isSeparator { addItem(.separator()); continue }
            let item = ReaderActionMenuItem(entry)
            if let children = entry.children { item.submenu = NativeReaderContextMenu(items: children) }
            addItem(item)
        }
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
private final class ReaderActionMenuItem: NSMenuItem {
    private let performAction: () -> Void
    init(_ entry: ReaderMenuItem) {
        performAction = entry.action
        super.init(title: entry.title, action: #selector(invoke), keyEquivalent: entry.key.map { String($0.character) } ?? "")
        target = self
        isEnabled = entry.enabled
        if let isOn = entry.isOn { state = isOn ? .on : .off }
        var flags: NSEvent.ModifierFlags = []
        if entry.modifiers.contains(.command) { flags.insert(.command) }
        if entry.modifiers.contains(.shift) { flags.insert(.shift) }
        if entry.modifiers.contains(.option) { flags.insert(.option) }
        if entry.modifiers.contains(.control) { flags.insert(.control) }
        keyEquivalentModifierMask = flags
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func invoke() { performAction() }
}
