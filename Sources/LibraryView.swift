import SwiftUI
import AppKit

/// The library home screen: configured folders scanned into a grid of comic covers,
/// grouped into series sections. Clicking a cover opens the reader (via `onOpen`). Rendered
/// in the reading orientation (portrait by default) to match the reader's overlays.
struct LibraryView: View {
    let localOnly: Bool

    init(localOnly: Bool = false) {
        self.localOnly = localOnly
    }

    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router

    private let coverCache = ThumbnailCache.shared
    @State private var keyMonitor = KeyMonitor()
    @State private var pendingNewCollectionItem: CollectionItem?
    @State private var pendingDelete: Comic?
    @State private var metadataComic: Comic?
    @State private var choosingCover: LibraryGroup?
    @AppStorage("library.hideEmptyFolders") private var hideEmptyFolders = false
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0
    @State private var pendingDeleteFolder: LibraryGroup?
    @State private var folderDeleteError: String?
    @State private var pendingReset: Comic?
    @State private var pendingResetFolder: LibraryGroup?
    // Chapters of the currently opened comic, loaded async (archives need extraction).
    @State private var chapterRefs: [ChapterRef] = []
    @State private var loadingChapters = false
    // Chapter rename dialog (the chapter being renamed + working text).
    @State private var renamingChapter: ChapterRef?
    @State private var chapterRenameText = ""
    @State private var historyRefresh = 0
    @State private var organizing = false
    @State private var gridSelection = LibraryGridSelection()
    private var fileActions: LibraryFileActions { LibraryFileActions(library: library) }
    @State private var showBatchCollectionSheet = false
    @AppStorage("library.presentation") private var presentation = "folders"
    @AppStorage("home.hiddenShelves") private var hiddenShelves = ""
    @AppStorage("home.shelfOrder") private var shelfOrder = ""
    @State private var customizingHome = false
    private let collectionsStore = CollectionStore.shared
    private let cardOrder = LibraryCardOrder.shared

    private var localSearchText: String {
        get { router.localQuery }
        nonmutating set { router.localQuery = newValue }
    }
    @AppStorage("library.localFilter") private var localFilter: LocalLibraryFilter = .all
    @AppStorage("library.localSort") private var localSort: LocalLibrarySort = .title
    @State private var localResultSet: LocalLibraryResultSet?
    @State private var pendingTorrentSource: URL?

    private struct HomeRequest: Equatable {
        let version: HomeSnapshotVersion
        let active: Bool
    }

    private var homeSections: [HomeSection] {
        HomeSection.ordered(shelfOrder).filter { !hiddenShelves.split(separator: ",").contains(Substring($0.rawValue)) }
    }

    private var localResultRequest: LocalLibraryResultRequest {
        LocalLibraryResultRequest(libraryRevision: library.contentRevision,
                                  query: localSearchText,
                                  filter: localFilter,
                                  sort: localSort,
                                  groupBySeries: presentation == "series" && localSearchText.isEmpty)
    }

    private var isPortrait: Bool { router.libraryPortrait }

    /// Shared cover width and insets keep section headings, cards, and controls on the same guides.
    private static var cardWidth: CGFloat { GridStyle.shelfWidth }
    private static let gridSpacing = GridStyle.spacing
    private static let gridHPadding = GridStyle.hPadding

    /// A scrolling, width-filling grid of same-size cards, with an optional header above it
    /// (used for the home "Continue Reading" shelf).
    @ViewBuilder
    private func comicGrid<Content: View>(header: AnyView? = nil, scrollKey: String,
                                          @ViewBuilder _ content: @escaping () -> Content) -> some View {
        GeometryReader { geo in
            let cols = GridStyle.columns(geo.size.width)
            ScrollView {
                VStack(spacing: 0) {
                    if let header { header.padding(.top, 60) }
                    LazyVGrid(columns: cols, alignment: .leading, spacing: 24) {
                        content()
                    }
                    .padding(.horizontal, Self.gridHPadding)
                    .padding(.top, header == nil ? 60 : 20)
                    .padding(.bottom, 24)
                }
            }
            .preservingVerticalScrollPosition(scrollKey)
        }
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
        .sheet(isPresented: $customizingHome) { HomeCustomizationView() }
        .sheet(isPresented: $showBatchCollectionSheet) {
            NewCollectionSheet(item: nil, additionalItems: selectedLocalItems.map { CollectionItem(library: $0) })
        }
        .sheet(item: $pendingNewCollectionItem) { NewCollectionSheet(item: $0) }
        .sheet(item: $choosingCover) { group in
            CoverPickerSheet(title: group.name, candidates: [], apply: {
                try library.setCustomCover($0, for: group.url)
            }, localFolder: group.url)
        }
        .sheet(item: $pendingReset) { comic in
            ResetReadingSheet(title: comic.title) { removeChapters in
                library.resetState(comic, removingChapters: removeChapters)
            }
        }
        .sheet(item: $pendingResetFolder) { folder in
            ResetReadingSheet(title: folder.name, includesFolder: true) { removeChapters in
                library.resetFolder(folder.url, removingChapters: removeChapters)
            }
        }
        .sheet(item: $metadataComic) { comic in
            ComicDetailsView(comic: comic).preferredColorScheme(.dark)
        }
        .sheet(item: $pendingDelete) { comic in
            DeleteComicSheet(comic: comic,
                             onCancel: { pendingDelete = nil },
                             onDelete: { fromDisk in
                                 library.delete(comic, fromDisk: fromDisk)
                                 pendingDelete = nil
                             })
        }
        .sheet(item: $pendingDeleteFolder) { group in
            DeleteFolderSheet(group: group, onCancel: { pendingDeleteFolder = nil }) {
                do {
                    try library.deleteFolder(group.url)
                    pendingDeleteFolder = nil
                } catch {
                    pendingDeleteFolder = nil
                    folderDeleteError = error.localizedDescription
                }
            }
        }
        .alert("Couldn't delete folder", isPresented: Binding(
            get: { folderDeleteError != nil },
            set: { if !$0 { folderDeleteError = nil } }
        )) {
            Button("OK") { folderDeleteError = nil }
        } message: {
            Text(folderDeleteError ?? "")
        }
        .sheet(isPresented: Binding(
            get: { pendingTorrentSource != nil },
            set: { if !$0 { pendingTorrentSource = nil } }
        )) {
            if let source = pendingTorrentSource {
                CreateTorrentSheet(sourceURL: source)
            }
        }
        .onAppear {
            keyMonitor.start(key: handleKey)
        }
        .onDisappear { keyMonitor.stop() }
        .onAppear { historyRefresh += 1 }
        .task(id: router.selectedComic?.id) { await loadChapters() }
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
        // Derive once for both the empty-state decision and the shelf content.
        let atHome = !localOnly && router.currentDir == nil && router.selectedComic == nil
        let homeShelves: [(kind: SmartCollectionKind, comics: [Comic])] = []
        if atHome && library.homeSnapshot == nil {
            ProgressView("Loading library…").frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { toolbar }
        } else if atHome && !library.folders.isEmpty {
            comicGrid(header: AnyView(homeHeader()), scrollKey: "home:dashboard") {
                EmptyView()
            }
            .overlay(alignment: .top) { toolbar }
        } else if library.folders.isEmpty {
            emptyState
        } else if let comic = router.selectedComic {
            chapterGrid(comic: comic)
        } else if localOnly && router.currentDir == nil && (presentation == "all" || presentation == "series" || !localSearchText.isEmpty) {
            localGrid
        } else {
            folderGrid(smartCollections: homeShelves)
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
            scrollToIndex: gridSelection.focusedIndex(in: localResultSet)) { index in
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
        .overlay(alignment: .top) { localToolbar }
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
    private func folderGrid(smartCollections: [(kind: SmartCollectionKind, comics: [Comic])]) -> some View {
        let unfiltered = !localOnly || (localFilter == .all && localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let entries = library.entries(at: router.currentDir, matching: unfiltered ? nil : filteredLocalComics, hideEmptyFolders: hideEmptyFolders)
        let atRoot = router.currentDir == nil
        let hasShelves = !smartCollections.isEmpty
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
                seriesHeader(library.entries(at: router.currentDir).comics).padding(.top, 50)
            }
            if hasShelves {
                comicGrid(header: AnyView(homeHeader()), scrollKey: scrollKey) {
                    ForEach(groups) { folderCard($0) }
                    ForEach(issues) { issueCard($0, in: visibleIssues, at: scrollKey) }
                }
            } else {
                RecyclingCoverGrid(ids: groups.map { "folder:" + $0.id } + issues.map { "comic:" + $0.id }, revision: version,
                    topInset: !atRoot && groups.isEmpty && !issues.isEmpty ? 16 : 60) { index in
                    if index < groups.count {
                        return AnyView(folderCard(groups[index]).environment(library).environment(router).preferredColorScheme(.dark))
                    }
                    return AnyView(issueCard(issues[index - groups.count], in: visibleIssues, at: scrollKey)
                        .environment(library).environment(router).preferredColorScheme(.dark))
                }
                .preservingVerticalScrollPosition(scrollKey)
            }
        }
        .contextMenu {
            if let folder = router.currentDir { ComicSeriesFormatMenu(folder: folder) }
            Button("New Folder…") { fileActions.newFolder(in: router.currentDir) }
        }
        .overlay(alignment: .top) {
            if atRoot {
                localOnly ? AnyView(localToolbar) : AnyView(toolbar)
            } else {
                AnyView(folderToolbar)
            }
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
                if let first = ordered.first { Button("Issue Details…") { metadataComic = first } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).help("Series options")
        }
        .padding(.horizontal, Self.gridHPadding).padding(.vertical, 16)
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
                        Button("Choose cover…") { choosingCover = group }
                        ComicSeriesFormatMenu(folder: group.url)
                        Button("New Subfolder…") { fileActions.newFolder(in: group.url) }
                        Button("Rename…") { fileActions.rename(group.url) }
                        Button("Move to Folder…") { fileActions.moveToFolder(group.url) }
                        Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([group.url]) }
                        Button("Reset Reading…") { pendingResetFolder = group }
                        Button("Delete Folder…", role: .destructive) { pendingDeleteFolder = group }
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

    private func homeHeader() -> some View {
        LazyVStack(alignment: .leading, spacing: 26) {
            ForEach(homeSections) { section in
                if section == .pinned {
                    pinnedCollectionsShelf
                } else if let kind = section.kind,
                          let shelf = library.homeSnapshot?.shelves.first(where: { $0.kind == kind }) {
                    readingShelf(kind: kind, comics: shelf.comics)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Library").font(.title3.bold())
                    Text("\(library.comics.count) comics ready to explore").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Browse Library", systemImage: "books.vertical") { router.showLocalRoot() }
            }.padding(Self.gridHPadding)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, Self.gridHPadding)
        }
    }

    private func readingShelf(kind: SmartCollectionKind, comics: [Comic]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(kind.title).font(.title3.bold()).foregroundStyle(.white)
                Spacer()
                if kind == .rediscover {
                    Button("Shuffle", systemImage: "shuffle") { library.reshuffleDiscovery() }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Button("See All", systemImage: "chevron.right") { router.showShelf(kind) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(.horizontal, Self.gridHPadding)
            let added = kind == .recentlyAdded ? library.homeSnapshot?.recentlyAddedEntries ?? [] : []
            RecyclingCoverGrid(ids: kind == .recentlyAdded ? added.map(\.id) : comics.map(\.id),
                revision: "\(library.contentRevision)|\(library.coverRevision)|\(library.homeSnapshotBuildCount)",
                horizontal: true, topInset: 0) { index in
                if kind == .recentlyAdded {
                    return AnyView(RecentlyAddedCard(entry: added[index]) { router.openRecentlyAdded(added[index]) }
                        .environment(library).environment(router).preferredColorScheme(.dark))
                }
                let comic = comics[index]
                return AnyView(ContinueCard(comic: comic, cache: coverCache) { router.openFromShelf(comic) }
                    .contextMenu {
                        comicMenu(comic)
                        Divider()
                        Button("Hide from \(kind.title)") { SmartCollectionDismissalStore.shared.hide(comic, from: kind) }
                    }.environment(library).environment(router).preferredColorScheme(.dark))
            }.frame(height: Self.cardWidth * 1.5 + 48)
        }.frame(height: Self.cardWidth * 1.5 + 80, alignment: .topLeading)
    }

    private var pinnedCollectionsShelf: some View {
        let pinned = collectionsStore.collections.filter { $0.pinned == true }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pinned Collections").font(.title3.bold())
                Spacer()
                Button("Collections", systemImage: "chevron.right") { router.showCollections() }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(.horizontal, Self.gridHPadding)
            if pinned.isEmpty {
                Text("Pin a collection from its options menu to keep it here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, Self.gridHPadding).padding(.vertical, 12)
            } else {
                RecyclingCoverGrid(ids: pinned.map(\.id), revision: "\(collectionsStore.revision)",
                                   horizontal: true, topInset: 0) { index in
                    let collection = pinned[index]
                    return AnyView(CollectionFolderCard(collection: collection) {
                        router.openCollection(collection.id)
                    }.contextMenu { PinCollectionButton(collection: collection) }
                        .preferredColorScheme(.dark))
                }.frame(height: Self.cardWidth * 1.5 + 48)
            }
        }
    }

    /// Third level: the chapters of one comic (only shown when it has chapters). The chapter
    /// you're currently in (last chapter starting at/before your resume page) is highlighted.
    private func chapterGrid(comic: Comic) -> some View {
        let chapters = chapterRefs
        let state = CentralStore.loadState(forKey: comic.readingKey)
        let currentIndex = state != nil ? state?.lastIndex : comic.progress.map { $0.page - 1 }
        let pageCount = state?.pageCount ?? max(comic.pageCount, comic.progress?.count ?? 0)
        let currentOrdinal = currentIndex.flatMap { ci in
            chapters.last { $0.index <= ci }?.ordinal
        }
        return comicGrid(scrollKey: "library:chapters:\(comic.readingKey)") {
            ForEach(chapters) { ch in
                let end = chapters.first { $0.index > ch.index }?.index ?? pageCount
                ChapterCard(chapter: ch, comicKey: comic.readingKey, progress: ChapterReadingProgress(start: ch.index, end: end, currentIndex: currentIndex),
                            cache: coverCache) {
                    router.openChapter(in: comic,
                                       at: resumeTarget(for: ch, in: chapters, resume: currentIndex))
                }
                .contextMenu {
                    AddToReadingListMenu(entry: ReadingListEntry(title: ch.label, comicPath: comic.url.path, chapterKey: ch.key))
                    if ch.isManual {
                        Button("Rename…") { renamingChapter = ch; chapterRenameText = ch.label }
                        Button("Delete", role: .destructive) {
                            LibraryModel.deleteChapter(comicKey: comic.readingKey, key: ch.key)
                            Task { await loadChapters() }
                        }
                    }
                }
            }
        }
        .overlay(alignment: .top) { chapterToolbar(comic, currentOrdinal: currentOrdinal) }
        .overlay { if loadingChapters { ProgressView().controlSize(.large) } }
        .alert("Rename chapter", isPresented: Binding(
            get: { renamingChapter != nil },
            set: { if !$0 { renamingChapter = nil } })) {
            TextField("Name", text: $chapterRenameText)
            Button("Cancel", role: .cancel) { renamingChapter = nil }
            Button("Save") {
                if let ch = renamingChapter {
                    LibraryModel.renameChapter(comicKey: comic.readingKey,
                                               key: ch.key, to: chapterRenameText)
                    Task { await loadChapters() }
                }
                renamingChapter = nil
            }
        } message: {
            Text("Leave blank to reset to the default name.")
        }
    }

    /// Load the selected comic's chapters (extracting the archive off-main if needed).
    private func loadChapters() async {
        guard let comic = router.selectedComic else { chapterRefs = []; return }
        loadingChapters = true
        let refs = await library.resolveChapters(of: comic)
        guard router.selectedComic?.id == comic.id else { return }   // still viewing it
        chapterRefs = refs
        loadingChapters = false
        await coverCache.preload(refs.map(\.url), maxPixel: 500)
    }

    /// Where opening `ch` should land: if your last-read page falls inside this chapter (from
    /// its start up to the next chapter's start), resume there; otherwise start at the chapter.
    private func resumeTarget(for ch: ChapterRef, in chapters: [ChapterRef], resume: Int?) -> Int {
        guard let r = resume, r >= ch.index else { return ch.index }
        let nextStart = chapters.first { $0.index > ch.index }?.index ?? Int.max
        return r < nextStart ? r : ch.index
    }

    /// Right-click menu shared by every library comic cell.
    @ViewBuilder private func comicMenu(_ comic: Comic) -> some View {
        Button(comic.progress == nil ? "Read" : "Continue Reading") {
            router.openComic(comic, origin: localOnly ? .local : router.path.isEmpty ? .home : .library(path: router.path))
        }
        Button("Comic Details…") { metadataComic = comic }
        Divider()
        AddToCollectionMenu(item: CollectionItem(library: comic), pendingNew: $pendingNewCollectionItem)
        if !comic.isRemote {
            AddToReadingListMenu(entry: ReadingListEntry(title: comic.title, comicPath: comic.url.path))
        }
        Divider()
        Menu("Reading") {
            ComicFormatMenu(comicKey: comic.readingKey)
            if comic.progress != nil { Button("Reset Reading…") { pendingReset = comic } }
        }
        let parent = comic.url.deletingLastPathComponent().standardizedFileURL
        if comic.url.isFileURL, LibraryIssueNavigation.isSeriesFolder(parent, roots: library.folders) {
            Menu("Series") { ComicSeriesFormatMenu(folder: parent) }
        }
        if !comic.isRemote {
            Menu("Organize") {
                Button("Rename…") { fileActions.rename(comic.url) }
                Button("Move to Folder…") { fileActions.moveToFolder(comic.url) }
                Button("Create Torrent…") { pendingTorrentSource = comic.url }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([comic.url]) }
        }
        Divider()
        if let entry = OfflineComicStore.shared.displayEntry(for: comic.url) {
            Button("Remove offline copy", role: .destructive) { DownloadManager.shared.removeOffline(entry) }
        }
        Button("Delete…", role: .destructive) { pendingDelete = comic }
    }


    private var organizationControls: some View {
        HStack(spacing: 12) {
            if organizing { Button("Done") { organizing = false } }
            Menu {
                Button("New Folder…") { fileActions.newFolder(in: router.currentDir) }
                Button(organizing ? "Finish Arranging" : "Arrange Thumbnails") {
                    organizing.toggle()
                    if organizing && localOnly { localSort = .manual }
                }
            } label: { Image(systemName: "folder.badge.plus") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).help("Organize library")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        SectionToolbar {
            HStack { NavigationHistoryButtons(); Text("Home").font(.headline) }
        } search: { librarySearchField } actions: {
            HStack(spacing: 14) {
                CoverSizeMenu(width: $coverWidth)
                Button { customizingHome = true } label: { Image(systemName: "slider.horizontal.3") }
                    .help("Customize Home")
                if library.isScanning { ProgressView().controlSize(.small) }
                Button { library.rescan() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh library").pointingHandCursor()
            }
        }
    }

    private var librarySearchField: some View {
        NavigationSearchField(prompt: "Search library", text: Binding(get: { localSearchText }, set: { localSearchText = $0 })) {
            router.showLocalRoot()
        }
    }

    /// Toolbar for the explicit Local destination.
    private var localToolbar: some View {
        SectionToolbar {
            HStack { NavigationHistoryButtons(); SectionHeading(title: "Library", detail: localCountLabel) }
        } search: { librarySearchField } actions: {
            HStack(spacing: 12) {
            CoverSizeMenu(width: $coverWidth)
            if gridSelection.isSelecting {
                Menu {
                    ForEach(collectionsStore.collections.filter { $0.readingOrder == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { collection in
                        Button(collection.name) {
                            collectionsStore.add(selectedLocalItems.map { CollectionItem(library: $0) }, to: collection.id)
                        }
                    }
                    if !collectionsStore.collections.isEmpty { Divider() }
                    Button("New Collection…") { showBatchCollectionSheet = true }
                } label: { Image(systemName: "folder.badge.plus") }
                    .help("Add selected comics to a collection")
                    .disabled(gridSelection.ids.isEmpty)
                Button("Done") { gridSelection.setSelecting(false) }
            } else if presentation == "all" {
                Button("Select") { gridSelection.setSelecting(true) }
                    .help("Select multiple comics")
            }
            Menu {
                Picker("View", selection: $presentation) {
                    Text("Folders").tag("folders")
                    Text("All Comics").tag("all")
                    Text("Series").tag("series")
                }
            } label: { Image(systemName: presentation == "series" ? "rectangle.stack" : presentation == "all" ? "square.grid.2x2" : "folder") }
            .help("Library view")
            organizationControls
            Button { library.rescan() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh (⌘R)")
            Menu {
                ForEach(LocalLibraryFilter.allCases) { filter in
                    Button {
                        localFilter = filter
                    } label: {
                        Label(filter.label, systemImage: filter == localFilter ? "checkmark" : filter.systemImage)
                    }
                }
                Divider()
                Button("Offline Downloads") { router.showShelf(.offline) }
                Button("Downloaded only") { localFilter = .available }
                Button("Unavailable only") { localFilter = .missing }
            } label: {
                Image(systemName: localFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Filter local comics")
            .pointingHandCursor()

            Menu {
                ForEach(LocalLibrarySort.allCases) { sort in
                    Button {
                        localSort = sort
                    } label: {
                        Label(sort.label, systemImage: sort == localSort ? "checkmark" : sort.systemImage)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Sort local comics")
            .pointingHandCursor()

            }
        }
    }

    private var localCountLabel: String {
        let total = library.comics.count
        let count: String
        if let results = localResultSet, results.request == localResultRequest {
            count = results.count == total ? "\(total) comics" : "\(results.count) of \(total)"
        } else { count = "Updating…" }
        return gridSelection.isSelecting ? "\(gridSelection.ids.count) selected · \(count)" : count
    }

    private var selectedLocalItems: [Comic] { library.comics.filter { gridSelection.ids.contains($0.id) } }


    /// Toolbar while drilled into a sub-folder: back one level + the folder's name + count.
    private var folderToolbar: some View {
        let dir = router.currentDir
        let unfiltered = !localOnly || (localFilter == .all && localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let entries = library.entries(at: dir, matching: unfiltered ? nil : filteredLocalComics, hideEmptyFolders: hideEmptyFolders)
        let issues = entries.comics.count
        let subs = entries.groups.count
        return SectionToolbar {
            HStack(spacing: 10) {
                Button { router.escapeBack() } label: { Image(systemName: "chevron.left") }
                    .help("Back to \(parentLabel)").pointingHandCursor()
                Menu {
                    Button(localOnly ? "Library" : "Home") {
                        if localOnly { router.showLocalRoot() } else { router.showHome() }
                    }
                    ForEach(Array(router.path.dropLast().enumerated()), id: \.element) { index, folder in
                        Button(LibraryModel.displayName(for: folder)) { router.navigateToAncestor(index) }
                    }
                } label: {
                    SectionHeading(title: dir.map { LibraryModel.displayName(for: $0) } ?? "Library",
                                   detail: countLabel(subs: subs, issues: issues))
                }.help("Go to a parent folder")
            }
        } search: { librarySearchField } actions: {
            CoverSizeMenu(width: $coverWidth)
            organizationControls
            Button { library.rescan() } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh library").pointingHandCursor()
        }
    }

    /// Name of the level one step up: the parent folder, or "Home" at the first level.
    private var parentLabel: String {
        let p = router.path
        return p.count >= 2 ? LibraryModel.displayName(for: p[p.count - 2]) : (localOnly ? "Library" : "Home")
    }

    private func countLabel(subs: Int, issues: Int) -> String {
        if subs > 0 && issues == 0 { return "\(subs) series" }
        if subs > 0 { return "\(subs) series · \(issues) issues" }
        return "\(issues) issues"
    }

    /// Toolbar while viewing one comic's chapters: back + title + where-you-left-off + a
    /// "Continue" (resume) shortcut.
    private func chapterToolbar(_ comic: Comic, currentOrdinal: Int?) -> some View {
        SectionToolbar {
            HStack(spacing: 10) {
                Button { router.closeComic() } label: { Image(systemName: "chevron.left") }
                    .help("Back to issues").pointingHandCursor()
                SectionHeading(title: comic.title, detail: "\(comic.chapterCount) chapters")
            }
        } search: { librarySearchField } actions: {
            Button(comic.progress == nil ? "Read" : "Continue") { router.openComic(comic, origin: router.selectedComicOrigin) }
        }
    }

    // MARK: Empty states

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical").font(.system(size: 54)).foregroundStyle(.secondary)
            Text("No library folders yet").font(.title2.bold())
            Text("Add a folder of comics to get started.").foregroundStyle(.secondary)
            Button { addFolder() } label: { Label("Add Library Folder…", systemImage: "plus") }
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
        .overlay(alignment: .top) { localOnly ? AnyView(localToolbar) : AnyView(toolbar) }
    }

    private var emptyScan: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("No comics found in your folders").font(.title3.bold())
            Button { library.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                .pointingHandCursor()
        }
        .overlay(alignment: .top) { localOnly ? AnyView(localToolbar) : AnyView(toolbar) }
    }

    private var defaultComicsFolder: URL? {
        let d = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Comics")
        return (try? d.checkResourceIsReachable()) == true ? d : nil
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        if panel.runModal() == .OK { panel.urls.forEach { library.addFolder($0) } }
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
