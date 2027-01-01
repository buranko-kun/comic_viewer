import SwiftUI
import AppKit

/// Coordinates library navigation, local filtering and grid selection.
struct LibraryView: View {
    let localOnly: Bool

    init(localOnly: Bool = false) {
        self.localOnly = localOnly
    }

    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router

    @Environment(\.displayScale) private var displayScale
    private func prefetchCard(_ comic: Comic) -> ThumbnailCache.Card? {
        guard comic.coverURL?.isFileURL != false, comic.url.isFileURL else { return nil }
        return .init(kind: .comic, source: comic.url, cover: comic.coverURL,
                     archive: comic.isArchive ? comic.url : nil, revision: library.coverRevision,
                     pixels: GridStyle.coverPixelSize(scale: displayScale))
    }

    @Environment(\.thumbnails) private var coverCache
    @State private var keyMonitor = KeyMonitor()
    @State private var dialogs = LibraryDialogState()
    @AppStorage("library.hideEmptyFolders") private var hideEmptyFolders = false
    @State private var historyRefresh = 0
    @State private var organizing = false
    @State private var gridSelection = LibraryGridSelection()
    private var fileActions: LibraryFileActions { LibraryFileActions(library: library) }

    @AppStorage("library.presentation") private var presentation = "folders"

    @Environment(DownloadManager.self) private var downloads
    private let cardOrder = LibraryCardOrder.shared

    private var localSearchText: String {
        get { router.localQuery }
        nonmutating set { router.localQuery = newValue }
    }
    @AppStorage("library.localFilter") private var localFilter: LocalLibraryFilter = .all
    @AppStorage("library.localSort") private var localSort: LocalLibrarySort = .title
    @State private var localResultSet: LocalLibraryResultSet?

    private struct HomeRequest: Equatable {
        let version: HomeSnapshotVersion
        let active: Bool
    }

    private var localResultRequest: LocalLibraryResultRequest {
        LocalLibraryResultRequest(libraryRevision: library.contentRevision,
                                  query: localSearchText,
                                  filter: localFilter,
                                  sort: localSort,
                                  groupBySeries: presentation == "series" && localSearchText.isEmpty)
    }

    private var isPortrait: Bool { router.libraryPortrait }

    private func toolbar(folderCounts: (groups: Int, issues: Int)? = nil) -> some View {
        LibraryToolbar(localOnly: localOnly, dialogs: dialogs, organizing: $organizing,
                       gridSelection: $gridSelection, presentation: $presentation,
                       localSort: $localSort, localFilter: $localFilter,
                       localResultSet: localResultSet, localResultRequest: localResultRequest,
                       folderCounts: folderCounts)
    }

    var body: some View {
        rotatedToRead {
            ZStack {
                Color.black.ignoresSafeArea()
                content
                    .id("\(router.path.count)/\(router.selectedComic?.id ?? "")")
                    .transition(.asymmetric(insertion: .move(edge: .leading),
                                            removal: .move(edge: .trailing)))
                    .clipped()
            }
        }
        .modifier(LibraryDialogs(dialogs: dialogs, selection: gridSelection))
        .onAppear {
            keyMonitor.start(key: handleKey)
        }
        .onDisappear { keyMonitor.stop() }
        .onAppear { historyRefresh += 1 }
        .task(id: HomeRequest(version: library.homeSnapshotID,
                             active: !localOnly && router.currentDir == nil && router.selectedComic == nil)) {
            if !localOnly && router.currentDir == nil && router.selectedComic == nil { await library.refreshHomeSnapshot() }
        }
        .task(id: localResultRequest) {
            guard localOnly else { return }
            let request = localResultRequest
            if !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            let snapshot = library.comics
            let worker = Task.detached(priority: .userInitiated) {
                try LocalLibraryResultBuilder.build(snapshot, request: request)
            }
            let result: LocalLibraryResultSet
            do {
                result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                              onCancel: { worker.cancel() })
            } catch { return }
            guard !Task.isCancelled,
                  request == localResultRequest,
                  request.libraryRevision == library.contentRevision else { return }
            localResultSet = result
        }
    }

    /// Escape moves up one library level, matching the visible back control.
    private func handleKey(_ e: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil,
              !e.modifierFlags.contains(.command), !e.modifierFlags.contains(.control),
              !e.modifierFlags.contains(.option) else { return false }
        if e.keyCode == 53 { router.escapeBack(); return true }
        guard localOnly, router.currentDir == nil, router.selectedComic == nil, presentation == "all",
              let responder = NSApp.keyWindow?.firstResponder,
              !(responder is NSTextView), !(responder is NSTextField) else { return false }
        guard let resultSet = localResultSet, resultSet.request == localResultRequest else { return false }
        let comics = resultSet.comics
        guard !comics.isEmpty else { return false }
        if e.keyCode == 36 || e.keyCode == 76 {
            guard let index = gridSelection.focusedIndex(in: resultSet) else { return false }
            activate(comics[index])
            return true
        }
        let contentWidth = max(0, (NSApp.keyWindow?.contentView?.bounds.width ?? 1000) - 110)
        let columns = max(1, Int((contentWidth - GridStyle.hPadding * 2 + GridStyle.spacing) / (GridStyle.tileTarget + GridStyle.spacing)))
        return gridSelection.move(keyCode: e.keyCode, columns: columns, in: resultSet)
    }

    private func activate(_ comic: Comic) {
        if let issue = gridSelection.activate(comic) { router.openIssue(issue, origin: .local) }
    }

    @ViewBuilder private var content: some View {
        let atHome = !localOnly && router.currentDir == nil && router.selectedComic == nil
        if atHome && library.homeSnapshot == nil {
            ProgressView("Loading library…").frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { toolbar() }
        } else if library.folders.isEmpty {
            emptyState
        } else if atHome {
            ScrollView {
                LibraryHomeShelves(comicMenu: comicMenu)
                    .padding(.top, 60)
                    .padding(.bottom, 44)
            }
            .preservingVerticalScrollPosition("home:dashboard")
            .overlay(alignment: .top) { toolbar() }
        } else if let comic = router.selectedComic {
            LibraryChapterGrid(comic: comic).id(comic.id)
        } else if localOnly && router.currentDir == nil && (presentation == "all" || presentation == "series" || !localSearchText.isEmpty) {
            localGrid
        } else {
            folderGrid()
        }
    }

    /// Flat local-library destination: every downloaded/on-disk comic, without Home shelves or
    /// the folder hierarchy. This is the explicit Local section in the app chrome.
    @ViewBuilder private var localGrid: some View {
        if presentation == "series" && localSearchText.isEmpty {
            seriesGrid
        } else {
        let comics = localResultSet?.comics ?? []
        RecyclingCoverGrid(ids: localResultSet?.ids ?? [],
            revision: "\(library.coverRevision)|\(localResultSet?.request.token ?? "")|select:\(gridSelection.revision)|focus:\(gridSelection.focusedID ?? "")",
            scrollToIndex: gridSelection.focusedIndex(in: localResultSet),
            prefetchCard: { prefetchCard(comics[$0]) }) { index in
                let comic = comics[index]
                return AnyView(CoverCell(comic: comic, cache: coverCache, action: {
                    activate(comic)
                }, selecting: gridSelection.isSelecting, selected: gridSelection.ids.contains(comic.id),
                    focused: gridSelection.focusedID == comic.id)
                    .contextMenu { comicMenu(comic) }
                    .environment(library).environment(router).preferredColorScheme(.dark))
        }
        .preservingVerticalScrollPosition("library:flat")
        .overlay {
            if comics.isEmpty && localResultSet?.request != localResultRequest {
                ProgressView("Updating library…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if comics.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          && localFilter == .all ? "books.vertical" : "magnifyingglass")
                        .font(.system(size: 34))
                        .foregroundStyle(.white.opacity(0.35))
                    Text(localEmptyMessage)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.65))
                    if !localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || localFilter != .all {
                        Button("Clear Search & Filters") {
                            localSearchText = ""
                            localFilter = .all
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.white)
                        .pointingHandCursor()
                    }
                }
            }
        }
        .overlay(alignment: .top) { toolbar() }
        }
    }

    private var seriesGrid: some View {
        let groups = localResultSet?.series ?? []
        return RecyclingCoverGrid(ids: groups.map(\.id), revision: "series|\(library.coverRevision)|\(localResultSet?.request.token ?? "")") { index in
            let group = groups[index]
            return AnyView(LibrarySeriesCard(name: group.name, issues: group.issues, cache: coverCache) {
                localSearchText = group.name
                presentation = "all"
            }.environment(library).environment(router).preferredColorScheme(.dark))
        }.preservingVerticalScrollPosition("library:series")
        .overlay {
            if groups.isEmpty && localResultSet?.request != localResultRequest {
                ProgressView("Updating library…")
            }
        }
    }

    private var filteredLocalComics: [Comic] {
        localResultSet?.comics ?? []
    }

    private var localEmptyMessage: String {
        let hasQuery = !localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuery { return "No comics match your search" }
        switch localFilter {
        case .all: return "No comics in your library"
        case .unread: return "No unread comics"
        case .inProgress: return "No comics in progress"
        case .completed: return "No completed comics"
        case .hasChapters: return "No comics with chapters"
        case .available: return "No downloaded comics"
        case .missing: return "No unavailable comics"
        }
    }

    /// The current folder level: sub-folder groups (series / sub-series) to drill into,
    /// followed by the comics that live directly here. Mirrors the on-disk folder tree.
    private func folderGrid() -> some View {
        let unfiltered = !localOnly || (localFilter == .all && localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let entries = library.entries(at: router.currentDir, matching: unfiltered ? nil : filteredLocalComics, hideEmptyFolders: hideEmptyFolders)
        let atRoot = router.currentDir == nil

        let visibleIssues = localOnly && localSort != .title
            ? LocalLibraryResultBuilder.ordered(entries.comics, by: localSort)
            : entries.comics
        let _ = historyRefresh
        let level = router.path.map { $0.standardizedFileURL.path }.joined(separator: "/")
        let scrollKey = localOnly
            ? "library:local:\(level.isEmpty ? "root" : level)"
            : "library:folder:\(level.isEmpty ? "root" : level)"
        let groups = cardOrder.sorted(entries.groups, at: scrollKey, id: { $0.url.path })
        let issues = localOnly && localSort != .manual ? visibleIssues : cardOrder.sorted(visibleIssues, at: scrollKey, id: { $0.url.path })
        let version = "\(library.coverRevision)|\(localResultRequest.token)|\(organizing)|\(hideEmptyFolders)"
        return VStack(spacing: 0) {
            if !atRoot && groups.isEmpty && !issues.isEmpty {
                seriesHeader(unfiltered ? entries.comics : library.entries(at: router.currentDir).comics).padding(.top, 50)
            }

            RecyclingCoverGrid(ids: groups.map { "folder:" + $0.id } + issues.map { "comic:" + $0.id }, revision: version,
                topInset: !atRoot && groups.isEmpty && !issues.isEmpty ? 16 : 60,
                prefetchCard: { index in
                    if index >= groups.count { return prefetchCard(issues[index - groups.count]) }
                    let group = groups[index]
                    guard group.coverURL?.isFileURL != false else { return nil }
                    return .init(kind: .folder, source: group.url, cover: group.coverURL,
                                 archive: group.coverArchive, revision: library.coverRevision,
                                 pixels: GridStyle.coverPixelSize(scale: displayScale))
                }) { index in
                if index < groups.count {
                    return AnyView(folderCard(groups[index]).environment(library).environment(router).preferredColorScheme(.dark))
                }
                return AnyView(issueCard(issues[index - groups.count], in: visibleIssues, at: scrollKey)
                    .environment(library).environment(router).preferredColorScheme(.dark))
            }
            .preservingVerticalScrollPosition(scrollKey)
        }
        .contextMenu {
            if let folder = router.currentDir { ComicSeriesFormatMenu(folder: folder) }
            Button("New Folder…") { fileActions.newFolder(in: router.currentDir) }
        }
        .overlay(alignment: .top) {
            toolbar(folderCounts: atRoot ? nil : (groups.count, issues.count))
        }
    }

    private func seriesHeader(_ issues: [Comic]) -> some View {
        let completed = issues.filter { ReadingStatus.of($0.progress) == .completed }.count
        let ordered = issues.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        let target = ordered.first { ReadingStatus.of($0.progress) == .inProgress }
            ?? ordered.first { ReadingStatus.of($0.progress) == .unread }
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(issues.count) issues · \(completed) completed").font(.subheadline).foregroundStyle(.secondary)
                if let first = ordered.first { SeriesCredits(comic: first) }
            }
            Spacer()
            if let target {
                Button {
                    router.openComic(target, origin: localOnly ? .local : .library(path: router.path))
                } label: {
                    Label(target.progress.map { $0.page > 1 } == true ? "Continue Reading" : "Read Next", systemImage: "play.fill")
                }.buttonStyle(.bordered)
                .help(target.title)
            }
            Menu {
                if let folder = router.currentDir { ComicSeriesFormatMenu(folder: folder) }
                if let first = ordered.first { Button("Issue Details…") { dialogs.metadataComic = first } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).help("Series options")
        }
        .padding(.horizontal, GridStyle.hPadding).padding(.vertical, 16)
        .background(.white.opacity(0.035))
    }

    private func folderCard(_ group: LibraryGroup) -> some View {
                GroupCard(group: group, cache: coverCache) { router.openGroup(group) }
                    .draggable(group.url.absoluteString)
                    .dropDestination(for: String.self) { values, _ in
                        guard let value = values.first, let source = fileActions.draggedURL(value), source != group.url else { return false }
                        fileActions.move(source, into: group.url)
                        return true
                    }
                    .contextMenu {
                        Button("Choose cover…") { dialogs.choosingCover = group }
                        ComicSeriesFormatMenu(folder: group.url)
                        Button("New Subfolder…") { fileActions.newFolder(in: group.url) }
                        Button("Rename…") { fileActions.rename(group.url) }
                        Button("Move to Folder…") { fileActions.moveToFolder(group.url) }
                        Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([group.url]) }
                        Button("Reset Reading…") { dialogs.pendingResetFolder = group }
                        Button("Delete Folder…", role: .destructive) { dialogs.pendingDeleteFolder = group }
                    }
    }

    private func issueCard(_ comic: Comic, in visibleIssues: [Comic], at scrollKey: String) -> some View {
                CoverCell(comic: comic, cache: coverCache) {
                    if !organizing { router.openIssue(comic, origin: localOnly ? .local : router.path.isEmpty ? .home : .library(path: router.path)) }
                }
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                        organizing = true
                        if localOnly { localSort = .manual }
                    })
                    .overlay(alignment: .topLeading) {
                        if organizing { Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").padding(8).background(.regularMaterial, in: Circle()).allowsHitTesting(false) }
                    }
                    .draggable(CollectionItem(library: comic).dragValue)
                    .dropDestination(for: String.self) { values, _ in
                        guard let value = values.first, let source = fileActions.draggedURL(value), source != comic.url else { return false }
                        if organizing {
                            cardOrder.move(source.path, before: comic.url.path, among: visibleIssues.map { $0.url.path }, at: scrollKey)
                        } else {
                            fileActions.groupTogether(source, comic.url)
                        }
                        return true
                    }
                    .contextMenu { comicMenu(comic) }
    }

    private func comicMenu(_ comic: Comic) -> some View {
        LibraryComicMenu(comic: comic, localOnly: localOnly, library: library,
                         router: router, downloads: downloads, dialogs: dialogs)
    }

    // MARK: Empty states

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical").font(.system(size: 54)).foregroundStyle(.secondary)
            Text("No library folders yet").font(.title2.bold())
            Text("Add a folder of comics to get started.").foregroundStyle(.secondary)
            Button { fileActions.addFolders() } label: { Label("Add Library Folder…", systemImage: "plus") }
                .controlSize(.large).pointingHandCursor()
            if defaultComicsFolder != nil {
                Button("Add ~/Comics") {
                    if let d = defaultComicsFolder { library.addFolder(d) }
                }
                .pointingHandCursor()
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { toolbar() }
    }

    private var defaultComicsFolder: URL? {
        let d = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Comics")
        return (try? d.checkResourceIsReachable()) == true ? d : nil
    }

    // MARK: Orientation

    @ViewBuilder
    private func rotatedToRead<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        GeometryReader { geo in
            content()
                .frame(width: isPortrait ? geo.size.height : geo.size.width,
                       height: isPortrait ? geo.size.width : geo.size.height)
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
