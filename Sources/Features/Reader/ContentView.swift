import SwiftUI
import AppKit

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var keyMonitor = KeyMonitor()
    @State private var readerSettings = ReaderSettings.shared
    @Environment(LibraryModel.self) private var library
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

    @State private var viewport = ReaderViewport()
    @State private var showSlowPageLoading = false

    // Chapter thumbnail grid (toggled with T).
    @State private var showChapterGrid = false
    @State private var chapterGridPage = 0
    @State private var confirmDeleteReadChapters = false
    @State private var isTrimmingArchive = false
    @State private var archiveEditError: String?
    @State private var thumbnailTask: Task<Void, Never>?
    private let thumbCache = ThumbnailCache.shared

    private var navigation: ReaderIssueNavigator {
        ReaderIssueNavigator(model: model, router: router, library: library, flashToast: flashToast)
    }

    private var pageGeometry: ReaderPageGeometry {
        ReaderPageGeometry(model: model, settings: readerSettings, container: viewport.containerSize)
    }

    @ViewBuilder
    private var readerContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if readerSettings.readingLayout == .continuous, !model.items.isEmpty, !model.isOpening {
                NativeContinuousComicReader(model: model, makeContextMenu: {
                    NativeReaderContextMenu(items: readerMenuItems)
                }).id(model.openGeneration)
            } else if let image = model.current {
                ReaderPageCanvas(image: image, rotate: model.readingPortrait,
                                 fitWide: readerSettings.fitWideToWidth, viewport: viewport)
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
            .alert("Archive editing", isPresented: Binding(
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
            .overlay {
                rotatedToRead {
                    ReaderTimeline(navigation: navigation, readerSettings: readerSettings, thumbCache: thumbCache)
                }
            }
            .overlay {
                if model.current != nil {
                    rotatedToRead {
                        InterfaceClock()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if readerSettings.readingLayout == .pages {
                    rotatedToRead {
                        ReaderUpNextOverlay(navigation: navigation, showChapterGrid: showChapterGrid, thumbCache: thumbCache)
                    }
                }
            }
            .overlay { chapterGridOverlay }
            .overlay { shortcutOverlay }
    }

    private var readerContextMenu: some View {
        ReaderContextMenuContent(items: readerMenuItems)
    }

    private var readerMenuItems: [ReaderMenuItem] {
        ReaderMenu(model: model, router: router, readerSettings: readerSettings,
                   captionEnabled: captionEnabled, fitMode: viewport.fitMode,
                   showClock: $showClock, showResetReading: $showResetReading,
                   fit: { viewport.fit($0, in: pageGeometry) },
                   executeReaderCommand: { executeReaderCommand($0) }, flashToast: flashToast).items
    }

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
        if router.route == .reader { model.flushCurrentState() }
        else { model.closeReader() }
        cancelTransientTasks()
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    private func handleOpenGenerationChanged() {
        // A numeric issue jump keeps its prefix available for the next digit.
        if numberJumpGeneration != model.openGeneration { cancelNumberInput() }
        viewport.fit(.fit, in: pageGeometry, animated: false)
    }

    private func handleRenderTick() {
        viewport.fit(in: pageGeometry, animated: false)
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

    private func handleScroll(_ event: NSEvent) -> Bool {
        guard readerSettings.readingLayout == .pages, viewport.zoom > 1 else { return false }
        viewport.move(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY), in: pageGeometry)
        return true
    }

    private func panOrNavigate(dx: CGFloat = 0, dy: CGFloat = 0, navigate: () -> Void) {
        if readerSettings.readingLayout == .pages, viewport.zoom > 1,
           viewport.panBy(dx: dx, dy: dy, in: pageGeometry) { return }
        navigate()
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

    private var trimRequest: ReaderArchiveEditor.Request? {
        .init(key: model.currentComicKey, index: model.index, pages: model.items)
    }

    private var pagesBeforeCurrent: Int { trimRequest?.index ?? 0 }
    private var canTrimCurrentArchive: Bool { !isTrimmingArchive && trimRequest != nil }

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
        guard !isTrimmingArchive, let request = trimRequest else { return }
        let editor = AppDependencies.archiveEditor(model: model, library: library)
        isTrimmingArchive = true
        Task { @MainActor in
            defer { isTrimmingArchive = false }
            do {
                let completion = try await editor.deletePrevious(request)
                showChapterGrid = false
                if let retained = completion.result.retainedOriginalURL {
                    flashToast("Trimmed, but couldn’t remove original: \(retained.lastPathComponent)")
                } else {
                    flashToast("Deleted \(completion.result.removedPageCount) pages · original removed")
                }
                if let warning = completion.stateWarning {
                    archiveEditError = "Archive trimmed, but reading progress could not be saved. \(warning)"
                }
            } catch {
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

    private func executeReaderCommand(_ command: ReaderShortcutCommand, pan: Bool = false) {
        let rightArrowAdvances = readerSettings.readingDirection.rightArrowAdvances
        switch command {
        case .escape:
            if router.showShortcuts {
                withAnimation(.easeInOut(duration: 0.12)) { router.showShortcuts = false }
            } else { router.escapeBack() }
        case .leftArrow:
            panOrNavigate(dx: 1) { navigation.navigateIssueBoundary(backward: rightArrowAdvances) }
        case .rightArrow:
            panOrNavigate(dx: -1) { navigation.navigateIssueBoundary(backward: !rightArrowAdvances) }
        case .previousPage:
            if pan { panOrNavigate(dy: 1) { model.prev() } } else { model.prev() }
        case .nextPage:
            if pan { panOrNavigate(dy: -1) { model.next() } } else { model.next() }
        case .spaceAdvance: model.next()
        case .previousChapter: flashToast(model.prevChapter())
        case .nextChapter: flashToast(model.nextChapter())
        case .firstPage, .bookStart: model.first()
        case .lastPage, .bookEnd: model.last()
        case .chapterGrid: toggleChapterGrid()
        case .chapterStart: model.firstOfChapter()
        case .chapterEnd: model.lastOfChapter()
        case .toggleChapter: flashToast(model.toggleChapter())
        case .toggleCaption: toggleCaption()
        case .toggleReadingRotation: flashToast(model.toggleReadingRotation())
        case .toggleDefaultRotation: flashToast(model.toggleDefaultReadingRotation())
        case .cycleFit: flashToast(viewport.cycleFit(in: pageGeometry))
        case .zoomIn: viewport.zoomBy(1.25, in: pageGeometry)
        case .zoomOut: viewport.zoomBy(0.8, in: pageGeometry)
        case .showShortcuts:
            withAnimation(.easeInOut(duration: 0.12)) { router.showShortcuts.toggle() }
        }
    }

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

        // Resolve key meaning independently of reader effects; menus use this same executor.
        let rightArrowAdvances = readerSettings.readingDirection.rightArrowAdvances
        guard let command = ReaderShortcut.command(keyCode: event.keyCode, character: key, shift: shift,
                                                   rightArrowAdvances: rightArrowAdvances) else { return false }
        executeReaderCommand(command, pan: true)
        return true
    }

}
