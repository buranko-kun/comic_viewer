import SwiftUI

@MainActor
struct ReaderMenu {
    let model: AppModel
    let router: AppRouter
    let readerSettings: ReaderSettings
    let captionEnabled: Bool
    let fitMode: ReaderFitMode
    @Binding var showClock: Bool
    @Binding var showResetReading: Bool
    let fit: (ReaderFitMode?) -> Void
    let executeReaderCommand: (ReaderShortcutCommand) -> Void
    let flashToast: (String) -> Void

    var items: [ReaderMenuItem] {
        let ready = canUseReaderMenu
        let paged = ready && readerSettings.readingLayout == .pages
        return [
            ReaderMenuItem("Copy page", key: "c", modifiers: .command,
                enabled: model.current != nil && !model.isLoadingPage) {
                flashToast(model.copyCurrentPage() ? "Page copied" : "Wait for the page to finish loading")
            },
            ReaderMenuItem(model.isCurrentChapter ? "Remove chapter marker" : "Mark chapter start",
                key: "c", enabled: ready) { executeReaderCommand(.toggleChapter) },
            ReaderMenuItem("Chapter thumbnails", key: "t", enabled: ready && !model.chapterEntries.isEmpty) {
                executeReaderCommand(.chapterGrid)
            },
            .separator,
            ReaderMenuItem("Go to", enabled: ready, children: [
                ReaderMenuItem("Previous page", key: .upArrow) { executeReaderCommand(.previousPage) },
                ReaderMenuItem("Next page", key: .downArrow) { executeReaderCommand(.nextPage) },
                .separator,
                ReaderMenuItem("Start of book", key: "o") { executeReaderCommand(.bookStart) },
                ReaderMenuItem("End of book", key: "p") { executeReaderCommand(.bookEnd) },
                .separator,
                ReaderMenuItem("Start of chapter", key: "q") { executeReaderCommand(.chapterStart) },
                ReaderMenuItem("End of chapter", key: "w") { executeReaderCommand(.chapterEnd) },
                ReaderMenuItem("Previous chapter", key: .upArrow, modifiers: .shift) { executeReaderCommand(.previousChapter) },
                ReaderMenuItem("Next chapter", key: .downArrow, modifiers: .shift) { executeReaderCommand(.nextChapter) }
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
                key: "r", enabled: paged) { executeReaderCommand(.toggleReadingRotation) },
            ReaderMenuItem("Default rotation: \(readerSettings.defaultView.label)",
                key: "r", modifiers: .shift, enabled: ready) { executeReaderCommand(.toggleDefaultRotation) },
            ReaderMenuItem("Fit and zoom", enabled: paged, children:
                ReaderFitMode.allCases.map { mode in
                    ReaderMenuItem(mode.label, isOn: fitMode == mode) {
                        fit(mode)
                    }
                } + [
                    .separator,
                    ReaderMenuItem("Zoom in", key: "+") { executeReaderCommand(.zoomIn) },
                    ReaderMenuItem("Zoom out", key: "-") { executeReaderCommand(.zoomOut) },
                    ReaderMenuItem("Reset zoom") { fit(nil) }
                ]),
            ReaderMenuItem("Display", children: [
                ReaderMenuItem("Show progress bar", isOn: readerSettings.showProgressBar) { readerSettings.showProgressBar.toggle() },
                ReaderMenuItem("Show chapter markers", isOn: readerSettings.showChapterMarkers) { readerSettings.showChapterMarkers.toggle() },
                ReaderMenuItem("Show clock", isOn: showClock) { showClock.toggle() },
                ReaderMenuItem("Show page number", key: "h", isOn: captionEnabled) { executeReaderCommand(.toggleCaption) },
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
}

@MainActor
struct ReaderMenuItem: Identifiable {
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

struct ReaderContextMenuContent: View {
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
final class NativeReaderContextMenu: NSMenu {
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
