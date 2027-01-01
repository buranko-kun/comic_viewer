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

    @State private var feedback = ReaderFeedback()
    @State private var numbers = ReaderNumberJump()
    @State private var viewport = ReaderViewport()

    // Chapter thumbnail grid (toggled with T).
    @State private var showChapterGrid = false
    @State private var chapterGridPage = 0
    @Environment(\.thumbnails) private var thumbCache

    private var navigation: ReaderIssueNavigator {
        ReaderIssueNavigator(model: model, router: router, library: library, flashToast: feedback.flashToast)
    }

    private var pageGeometry: ReaderPageGeometry {
        ReaderPageGeometry(model: model, settings: readerSettings, container: viewport.containerSize)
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
                    feedback.flashToast("Reading reset")
                }
            }
            .onDisappear(perform: handleReaderDisappear)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                numbers.cancelNumberInput()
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
            // ChapterGridOverlay requests its six visible thumbnails on demand.
    }

    private var readerEvents: some View {
        readerSurface
            .dropDestination(for: URL.self) { urls, _ in
                handleDrop(urls)
            }
            .navigationTitle(model.comicTitle ?? "Comic Viewer")
    }

    private var readerSurface: some View {
        ReaderPageSurface(readerSettings: readerSettings, viewport: viewport, menu: { readerMenuItems })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .contextMenu { readerContextMenu }
            .overlay { ReaderPinnedOverlays(feedback: feedback, isPortrait: isPortrait) }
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
            .modifier(ReaderChapterPanel(showChapterGrid: $showChapterGrid, chapterGridPage: $chapterGridPage,
                                         thumbCache: thumbCache, flashToast: feedback.flashToast, isPortrait: isPortrait))
            .overlay { shortcutOverlay }
    }

    private var readerContextMenu: some View {
        ReaderContextMenuContent(items: readerMenuItems)
    }

    private var readerMenuItems: [ReaderMenuItem] {
        ReaderMenu(model: model, router: router, readerSettings: readerSettings,
                   captionEnabled: feedback.captionEnabled, fitMode: viewport.fitMode,
                   showClock: $showClock, showResetReading: $showResetReading,
                   fit: { viewport.fit($0, in: pageGeometry) },
                   executeReaderCommand: { executeReaderCommand($0) }, flashToast: feedback.flashToast).items
    }

    private func toggleChapterGrid() {
        guard !model.chapterEntries.isEmpty else { feedback.flashToast("No chapters"); return }
        let current = model.chapterEntries.lastIndex { $0.index <= model.index } ?? 0
        chapterGridPage = current / ChapterGridOverlay.pageSize(isPortrait: isPortrait)
        withAnimation(.easeInOut(duration: 0.12)) { showChapterGrid.toggle() }
    }

    private func handleReaderAppear() {
        keyMonitor.start(key: handleKey, scroll: handleScroll)
    }

    private func handleReaderDisappear() {
        keyMonitor.stop()
        if router.route == .reader { model.flushCurrentState() }
        else { model.closeReader() }
        feedback.cancel()
        numbers.cancelNumberInput()
    }

    private func handleOpenGenerationChanged() {
        // A numeric issue jump keeps its prefix available for the next digit.
        if numbers.numberJumpGeneration != model.openGeneration { numbers.cancelNumberInput() }
        viewport.fit(.fit, in: pageGeometry, animated: false)
    }

    private func handleRenderTick() {
        viewport.fit(in: pageGeometry, animated: false)
        feedback.flashCaption()
    }

    private func handleTransientMessage(_ message: String?) {
        if let message {
            feedback.flashToast(message)
        }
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

    /// Uses the model's reading orientation for the HUD.
    private var isPortrait: Bool {
        readerSettings.readingLayout == .pages && model.readingPortrait
    }

    /// Wrap a full-screen overlay so it is oriented the same way as the page.
    @ViewBuilder
    private func rotatedToRead<Content: View>(
        @ViewBuilder _ content: @escaping () -> Content
    ) -> some View {
        ReaderOrientedOverlay(isPortrait: isPortrait, content: content)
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
        case .previousChapter: feedback.flashToast(model.prevChapter())
        case .nextChapter: feedback.flashToast(model.nextChapter())
        case .firstPage, .bookStart: model.first()
        case .lastPage, .bookEnd: model.last()
        case .chapterGrid: toggleChapterGrid()
        case .chapterStart: model.firstOfChapter()
        case .chapterEnd: model.lastOfChapter()
        case .toggleChapter: feedback.flashToast(model.toggleChapter())
        case .toggleCaption: feedback.toggleCaption()
        case .toggleReadingRotation: feedback.flashToast(model.toggleReadingRotation())
        case .toggleDefaultRotation: feedback.flashToast(model.toggleDefaultReadingRotation())
        case .cycleFit: feedback.flashToast(viewport.cycleFit(in: pageGeometry))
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
            feedback.flashToast(model.copyCurrentPage() ? "Page copied" : "Wait for the page to finish loading")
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
                let maxPage = max(0, (model.chapterEntries.count - 1) / ChapterGridOverlay.pageSize(isPortrait: isPortrait))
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

        if numbers.handle(event, key: key, shift: shift, model: model, router: router,
                          library: library, grid: $showChapterGrid, flashToast: feedback.flashToast) { return true }

        // Resolve key meaning independently of reader effects; menus use this same executor.
        let rightArrowAdvances = readerSettings.readingDirection.rightArrowAdvances
        guard let command = ReaderShortcut.command(keyCode: event.keyCode, character: key, shift: shift,
                                                   rightArrowAdvances: rightArrowAdvances) else { return false }
        executeReaderCommand(command, pan: true)
        return true
    }

}
