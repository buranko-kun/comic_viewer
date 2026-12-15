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
    @State private var selectingComics = false
    @State private var selectedComicIDs: Set<String> = []
    @State private var keyboardFocusedComicID: String?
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
    @AppStorage("library.localFilter") private var localFilter: LocalFilter = .all
    @AppStorage("library.localSort") private var localSort: LocalSort = .title
    @State private var pendingTorrentSource: URL?

    private struct HomeRequest: Equatable {
        let version: HomeSnapshotVersion
        let active: Bool
    }

    private var homeSections: [HomeSection] {
        HomeSection.ordered(shelfOrder).filter { !hiddenShelves.split(separator: ",").contains(Substring($0.rawValue)) }
    }

    private enum LocalFilter: String, CaseIterable, Identifiable {
        case all
        case unread
        case inProgress
        case completed
        case hasChapters
        case available
        case missing

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return "All"
            case .unread: return "Unread"
            case .inProgress: return "In Progress"
            case .completed: return "Completed"
            case .hasChapters: return "Has Chapters"
            case .available: return "Downloaded"
            case .missing: return "Not Downloaded"
            }
        }

        var systemImage: String {
            switch self {
            case .all: return "books.vertical"
            case .unread: return "circle"
            case .inProgress: return "play.circle"
            case .completed: return "checkmark.circle"
            case .hasChapters: return "bookmark"
            case .available: return "checkmark.circle"
            case .missing: return "icloud.slash"
            }
        }
    }

    private enum LocalSort: String, CaseIterable, Identifiable {
        case title
        case manual
        case series
        case lastRead
        case recentlyAdded
        case progress

        var id: String { rawValue }

        var label: String {
            switch self {
            case .title: return "Title"
            case .manual: return "Custom Order"
            case .series: return "Series"
            case .lastRead: return "Last Read"
            case .recentlyAdded: return "Recently Added"
            case .progress: return "Progress"
            }
        }

        var systemImage: String {
            switch self {
            case .title: return "textformat"
            case .manual: return "hand.draw"
            case .series: return "rectangle.stack"
            case .lastRead: return "clock"
            case .recentlyAdded: return "calendar"
            case .progress: return "chart.bar"
            }
        }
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
        let comics = localSortComics(filteredLocalComics)
        guard !comics.isEmpty else { return false }
        let current = keyboardFocusedComicID.flatMap { id in comics.firstIndex { $0.id == id } }
        if e.keyCode == 36 || e.keyCode == 76 {
            guard let index = current else { return false }
            let comic = comics[index]
            if selectingComics {
                if selectedComicIDs.contains(comic.id) { selectedComicIDs.remove(comic.id) }
                else { selectedComicIDs.insert(comic.id) }
            } else { router.openIssue(comic, origin: .local) }
            return true
        }
        let contentWidth = max(0, (NSApp.keyWindow?.contentView?.bounds.width ?? 1000) - 110)
        let columns = max(1, Int((contentWidth - GridStyle.hPadding * 2 + GridStyle.spacing) / (GridStyle.tileTarget + GridStyle.spacing)))
        let start = current ?? 0
        let next: Int
        switch e.keyCode {
        case 123: next = start - 1
        case 124: next = current == nil ? 0 : start + 1
        case 125: next = current == nil ? 0 : start + columns
        case 126: next = current == nil ? 0 : start - columns
        default: return false
        }
        guard comics.indices.contains(next) else { return true }
        keyboardFocusedComicID = comics[next].id
        return true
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
        let comics = localSortComics(filteredLocalComics)
        RecyclingCoverGrid(ids: comics.map(\.id),
            revision: "\(library.contentRevision)|\(library.coverRevision)|\(localSort.rawValue)|select:\(selectingComics)|focus:\(keyboardFocusedComicID ?? "")",
            scrollToIndex: keyboardFocusedComicID.flatMap { id in comics.firstIndex { $0.id == id } }) { index in
                let comic = comics[index]
                return AnyView(CoverCell(comic: comic, cache: coverCache, action: {
                    if selectingComics {
                        if selectedComicIDs.contains(comic.id) { selectedComicIDs.remove(comic.id) }
                        else { selectedComicIDs.insert(comic.id) }
                    } else {
                        router.openIssue(comic, origin: .local)
                    }
                }, selecting: selectingComics, selected: selectedComicIDs.contains(comic.id),
                    focused: keyboardFocusedComicID == comic.id)
                    .contextMenu { comicMenu(comic) }
                    .environment(library).environment(router).preferredColorScheme(.dark))
        }
        .preservingVerticalScrollPosition("library:flat")
        .overlay {
            if comics.isEmpty {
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
        let candidates = filteredLocalComics.filter { !$0.isRemote }
        let grouped = Dictionary(grouping: candidates) { comic in
            let series = comic.series.trimmingCharacters(in: .whitespacesAndNewlines)
            return SeriesIdentity.key(series.isEmpty ? comic.title : series)
        }
        let groups = grouped.compactMapValues { issues -> (name: String, comics: [Comic])? in
            let names: [String] = issues.map { comic in
                let series = comic.series.trimmingCharacters(in: .whitespacesAndNewlines)
                return series.isEmpty ? comic.title : series
            }
            guard let name = names.sorted(by: { lhs, rhs in
                lhs.localizedStandardCompare(rhs) == .orderedAscending
            }).first else { return nil }
            return (name, issues)
        }
        let ordered = groups.keys.sorted {
            (groups[$0]?.name ?? $0).localizedStandardCompare(groups[$1]?.name ?? $1) == .orderedAscending
        }
        return RecyclingCoverGrid(ids: ordered, revision: "series|\(library.contentRevision)|\(library.coverRevision)") { index in
            let key = ordered[index]
            let name = groups[key]?.name ?? key
            let issues = groups[key]?.comics ?? []
            return AnyView(LibrarySeriesCard(name: name, issues: issues, cache: coverCache) {
                localSearchText = name
                presentation = "all"
            }.environment(library).environment(router).preferredColorScheme(.dark))
        }.preservingVerticalScrollPosition("library:series")
    }

    /// Search covers title, series, and ComicInfo-derived metadata, then applies a reading-state
    /// filter and sorts the remaining cards.
    private var filteredLocalComics: [Comic] {
        let query = localSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && localFilter == .all { return library.comics }
        let normalizedQuery = SeriesIdentity.key(query)
        let matched = library.comics.filter { comic in
            let searchFields = [comic.title, comic.series, comic.tooltip ?? ""]
            let textMatches = query.isEmpty || searchFields.contains { field in
                field.localizedCaseInsensitiveContains(query)
                    || (!normalizedQuery.isEmpty && SeriesIdentity.key(field).contains(normalizedQuery))
            }

            guard textMatches else { return false }

            switch localFilter {
            case .all:
                return true
            case .unread:
                return comic.progress.map { $0.count <= 0 || $0.page <= 1 } ?? true
            case .inProgress:
                guard let progress = comic.progress else { return false }
                return progress.count > 0 && progress.page > 1 && progress.page < progress.count
            case .completed:
                guard let progress = comic.progress, progress.count > 0 else { return false }
                return progress.page >= progress.count
            case .hasChapters:
                return comic.chapterCount > 0
            case .available:
                return comic.url.isFileURL && FileManager.default.fileExists(atPath: comic.url.path)
            case .missing:
                return !comic.url.isFileURL || !FileManager.default.fileExists(atPath: comic.url.path)
            }
        }

        return matched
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

    private func localSortComics(_ comics: [Comic]) -> [Comic] {
        func titleOrder(_ a: Comic, _ b: Comic) -> Bool {
            let title = a.title.localizedStandardCompare(b.title)
            if title != .orderedSame { return title == .orderedAscending }
            return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
        }

        switch localSort {
        case .manual:
            return comics
        case .title:
            return ComicTitleSort.ordered(comics)

        case .series:
            return comics.sorted {
                let series = $0.series.localizedStandardCompare($1.series)
                if series != .orderedSame { return series == .orderedAscending }
                return titleOrder($0, $1)
            }

        case .lastRead:
            return LibraryComicSort.ordered(comics, mode: .lastRead) { comic in
                CentralStore.lastReadDate(forKey: comic.readingKey)
            }

        case .recentlyAdded:
            return LibraryComicSort.ordered(comics, mode: .recentlyAdded) { comic in
                try? comic.url.resourceValues(forKeys: [.creationDateKey]).creationDate
            }

        case .progress:
            return comics.sorted {
                let a = $0.progress?.fraction ?? 0
                let b = $1.progress?.fraction ?? 0
                if a != b { return a > b }
                return titleOrder($0, $1)
            }
        }
    }

    /// The current folder level: sub-folder groups (series / sub-series) to drill into,
    /// followed by the comics that live directly here. Mirrors the on-disk folder tree.
    private func folderGrid(smartCollections: [(kind: SmartCollectionKind, comics: [Comic])]) -> some View {
        let unfiltered = !localOnly || (localFilter == .all && localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let entries = library.entries(at: router.currentDir, matching: unfiltered ? nil : filteredLocalComics, hideEmptyFolders: hideEmptyFolders)
        let atRoot = router.currentDir == nil
        let hasShelves = !smartCollections.isEmpty
        let visibleIssues = localOnly && localSort != .title ? localSortComics(entries.comics) : entries.comics
        let _ = historyRefresh
        let level = router.path.map { $0.standardizedFileURL.path }.joined(separator: "/")
        let scrollKey = localOnly
            ? "library:local:\(level.isEmpty ? "root" : level)"
            : "library:folder:\(level.isEmpty ? "root" : level)"
        let groups = cardOrder.sorted(entries.groups, at: scrollKey, id: { $0.url.path })
        let issues = localOnly && localSort != .manual ? visibleIssues : cardOrder.sorted(visibleIssues, at: scrollKey, id: { $0.url.path })
        let version = "\(library.contentRevision)|\(library.coverRevision)|\(organizing)|\(localSort.rawValue)|\(hideEmptyFolders)"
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
            Button("New Folder…") { newFolder(in: router.currentDir) }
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
        let completed = issues.filter { $0.progress.map { $0.count > 0 && $0.page >= $0.count } ?? false }.count
        let ordered = issues.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        let target = ordered.first { $0.progress.map { $0.page > 1 && $0.page < $0.count } ?? false }
            ?? ordered.first { $0.progress.map { $0.count <= 0 || $0.page < $0.count } ?? true }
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
                        guard let value = values.first, let source = draggedURL(value), source != group.url else { return false }
                        OrganizationPrompt.perform { try library.relocate(source, to: group.url.appendingPathComponent(source.lastPathComponent)) }
                        return true
                    }
                    .contextMenu {
                        Button("Choose cover…") { choosingCover = group }
                        ComicSeriesFormatMenu(folder: group.url)
                        Button("New Subfolder…") { newFolder(in: group.url) }
                        Button("Rename…") { rename(group.url) }
                        Button("Move to Folder…") { moveToFolder(group.url) }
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
                        guard let value = values.first, let source = draggedURL(value), source != comic.url else { return false }
                        if organizing {
                            cardOrder.move(source.path, before: comic.url.path, among: visibleIssues.map { $0.url.path }, at: scrollKey)
                        } else {
                            groupTogether(source, comic.url)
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
                Button("Rename…") { rename(comic.url) }
                Button("Move to Folder…") { moveToFolder(comic.url) }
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

    private func draggedURL(_ value: String) -> URL? {
        if let item = CollectionItem.fromDrag(value), item.kind == .library, let path = item.path { return URL(fileURLWithPath: path) }
        guard let url = URL(string: value), url.isFileURL else { return nil }
        return url
    }

    private func rename(_ url: URL) {
        guard let name = OrganizationPrompt.name(title: "Rename", value: url.lastPathComponent) else { return }
        OrganizationPrompt.perform {
            try LibraryModel.validateName(name)
            try library.relocate(url, to: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func moveToFolder(_ source: URL) {
        guard let parent = chooseFolder() else { return }
        OrganizationPrompt.perform { try library.relocate(source, to: parent.appendingPathComponent(source.lastPathComponent)) }
    }

    private func newFolder(in parent: URL?) {
        guard let parent = parent ?? (library.folders.count == 1 ? library.folders.first : chooseFolder()),
              let name = OrganizationPrompt.name(title: "New Folder") else { return }
        OrganizationPrompt.perform { _ = try library.createSubfolder(named: name, in: parent) }
    }

    private func groupTogether(_ source: URL, _ target: URL) {
        guard let name = OrganizationPrompt.name(title: "New Folder for These Comics") else { return }
        OrganizationPrompt.perform {
            let folder = try library.createSubfolder(named: name, in: target.deletingLastPathComponent())
            do {
                try library.relocate(source, to: folder.appendingPathComponent(source.lastPathComponent))
                do { try library.relocate(target, to: folder.appendingPathComponent(target.lastPathComponent)) }
                catch { try library.relocate(folder.appendingPathComponent(source.lastPathComponent), to: source); throw error }
            } catch {
                if (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                    try? FileManager.default.removeItem(at: folder)
                }
                throw error
            }
        }
    }

    private var organizationControls: some View {
        HStack(spacing: 12) {
            if organizing { Button("Done") { organizing = false } }
            Menu {
                Button("New Folder…") { newFolder(in: router.currentDir) }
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
            if selectingComics {
                Menu {
                    ForEach(collectionsStore.collections.filter { $0.readingOrder == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { collection in
                        Button(collection.name) {
                            for comic in selectedLocalItems { collectionsStore.add(CollectionItem(library: comic), to: collection.id) }
                        }
                    }
                    if !collectionsStore.collections.isEmpty { Divider() }
                    Button("New Collection…") { showBatchCollectionSheet = true }
                } label: { Image(systemName: "folder.badge.plus") }
                    .help("Add selected comics to a collection")
                    .disabled(selectedComicIDs.isEmpty)
                Button("Done") { exitComicSelection() }
            } else if presentation == "all" {
                Button("Select") { selectingComics = true; selectedComicIDs = [] }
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
                ForEach(LocalFilter.allCases) { filter in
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
                ForEach(LocalSort.allCases) { sort in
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
        let shown = filteredLocalComics.count
        let count = shown == total ? "\(total) comics" : "\(shown) of \(total)"
        return selectingComics ? "\(selectedComicIDs.count) selected · \(count)" : count
    }

    private var selectedLocalItems: [Comic] { library.comics.filter { selectedComicIDs.contains($0.id) } }

    private func exitComicSelection() {
        selectingComics = false
        selectedComicIDs.removeAll()
    }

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

/// Decorate-sort-undecorate for the library's metadata-backed orders. Metadata is resolved once
/// per candidate; the comparator only compares immutable values and never reads files or state.
enum LibraryComicSort {
    enum Mode: String {
        case recentlyAdded
        case lastRead
    }

    private struct Prepared {
        let comic: Comic
        let date: Date
        let originalIndex: Int
    }

    static func ordered(_ comics: [Comic], mode: Mode,
                        dateForComic: (Comic) -> Date?) -> [Comic] {
        let totalStart = ReaderPerformance.now()
        let totalID = ReaderPerformance.begin("library_sort_derivation")
        defer {
            ReaderPerformance.end("library_sort_derivation", totalID)
            ReaderPerformance.metric(
                "library_sort_total mode=\(mode.rawValue) items=\(comics.count)",
                milliseconds: ReaderPerformance.milliseconds(since: totalStart)
            )
        }

        let keyStart = ReaderPerformance.now()
        let keyID = ReaderPerformance.begin("library_sort_key_extraction")
        let prepared = comics.enumerated().map { index, comic in
            Prepared(comic: comic, date: dateForComic(comic) ?? .distantPast,
                     originalIndex: index)
        }
        ReaderPerformance.end("library_sort_key_extraction", keyID)
        ReaderPerformance.metric(
            "library_sort_key_extraction mode=\(mode.rawValue) items=\(comics.count)",
            milliseconds: ReaderPerformance.milliseconds(since: keyStart)
        )

        let sortStart = ReaderPerformance.now()
        let sortID = ReaderPerformance.begin("library_sort_prepared_values")
        let sorted = prepared.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }

            let title = lhs.comic.title.localizedStandardCompare(rhs.comic.title)
            if title != .orderedSame { return title == .orderedAscending }

            let path = lhs.comic.url.path.localizedStandardCompare(rhs.comic.url.path)
            if path != .orderedSame { return path == .orderedAscending }

            return lhs.originalIndex < rhs.originalIndex
        }
        ReaderPerformance.end("library_sort_prepared_values", sortID)
        ReaderPerformance.metric(
            "library_sort_prepared_values mode=\(mode.rawValue) items=\(comics.count)",
            milliseconds: ReaderPerformance.milliseconds(since: sortStart)
        )
        return sorted.map(\.comic)
    }
}

/// One sub-folder group (series / sub-series): representative cover + folder name + a badge
/// with how many comics it contains. Tapping drills into it.
/// A uniform 2:3 cover tile. The aspect ratio is fixed by a zero-intrinsic-size `Color`, so the
/// box is *exactly* the same size for every card regardless of the source image's proportions;
/// the image fills it (`scaledToFill`) and is cropped by the rounded clip. `bottomOverlay` (e.g.
/// a progress line) is attached to the visible tile bounds, independent of image cropping.
private struct CoverBox<Placeholder: View, BottomOverlay: View>: View {
    let cg: CGImage?
    var comicKey: String? = nil
    @ViewBuilder var placeholder: () -> Placeholder
    @ViewBuilder var bottomOverlay: () -> BottomOverlay

    var body: some View {
        // Built on the shared `CoverTile`, so local cards match every other grid. This variant takes
        // an already-decoded `cg` (its cards handle archive-cover extraction) plus a bottom overlay.
        CoverTile {
            Group {
                if let cg {
                    CroppedCoverImage(image: cg, comicKey: comicKey)
                } else {
                    placeholder()
                }
            }
        }
        .overlay(alignment: .bottom) { bottomOverlay() }
        .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
        .task(id: "\(comicKey ?? "")|\(ComicFormatStore.shared.generation)") {
            if let comicKey { await ComicFormatStore.shared.load(comicKey) }
        }
    }
}

private struct GroupCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let group: LibraryGroup
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: CentralStore.key(for: group.url), placeholder: {
                    Image(systemName: "books.vertical").font(.system(size: 40))
                        .foregroundStyle(.secondary)
                }, bottomOverlay: { EmptyView() })

                Text(group.name).font(.callout.weight(.semibold))
                    .lineLimit(1).cardCaptionAlignment()
                Label("\(group.count) \(group.count == 1 ? "issue" : "issues")", systemImage: "square.stack")
                    .font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
                if let progress = LibrarySeriesStatus.progress(in: library.comics, folder: group.url) {
                    HStack(spacing: 6) {
                        ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total))).tint(.red)
                        Text("\(progress.completed)/\(progress.total) complete").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .task(id: group.id + (group.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            cg = nil
            if let custom = CentralStore.loadState(forKey: CentralStore.key(for: group.url))?.customCover,
               let image = await cache.thumbnail(for: CoverArtwork.url(for: custom), maxPixel: coverPixels) {
                cg = image
                return
            }
            var url = group.coverURL
            if url == nil, let a = group.coverArchive { url = await ArchiveCover.make(for: a) }
            if let url { cg = await loadCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }
}

/// One chapter of a comic: its page thumbnail + "Chapter N" / page label.
/// A chapter cell, styled exactly like a comic `CoverCell`: 2:3 cover, left-aligned title,
/// and a bottom badge (here marking the chapter you're currently reading).
private struct ChapterCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    let chapter: ChapterRef
    var comicKey: String? = nil
    let progress: ChapterReadingProgress
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comicKey, placeholder: { ProgressView() }, bottomOverlay: {
                    ChapterReadingProgressBar(progress: progress)
                })

                ChapterCardTitle(title: chapter.label, pageCount: progress.total)
                    .font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .task(id: chapter.url.absoluteString + "|\(coverPixels)") { cg = await cache.thumbnail(for: chapter.url, maxPixel: coverPixels) }
        .onDisappear { cg = nil }
    }
}

struct ChapterReadingProgressBar: View {
    let progress: ChapterReadingProgress
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Color.red)
                    .frame(width: geometry.size.width * progress.fraction)
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// One comic cover in the grid: portrait 2:3 image + title + progress badge.
/// Load a cover thumbnail from the right cache: local files via `ThumbnailCache`, remote (http)
/// covers — e.g. a web comic's first page — via `RemoteImageCache`.
private func loadCover(_ url: URL, local: ThumbnailCache, maxPixel: Int = 500) async -> CGImage? {
    url.isFileURL
        ? await local.thumbnail(for: url, maxPixel: maxPixel)
        : await RemoteImageCache.shared.image(for: url, maxPixel: maxPixel)
}

private struct CoverCell: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let comic: Comic
    let cache: ThumbnailCache
    let action: () -> Void
    var selecting = false
    var selected = false
    var focused = false
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comic.readingKey, placeholder: {
                    if comic.isArchive {
                        Image(systemName: "doc.zipper").font(.system(size: 40))
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }, bottomOverlay: { progressBadge })
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: GridStyle.corner)
                            .stroke(Color.accentColor, lineWidth: 3)
                            .shadow(color: Color.accentColor.opacity(0.65), radius: 5)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let progress = comic.progress, progress.count > 0, progress.page >= progress.count {
                        CardCornerBadge(symbol: "checkmark", foreground: .white, background: .green)
                            .padding(GridStyle.badgeInset)
                            .accessibilityLabel("Completed")
                            .help("Completed")
                    }
                }
                .overlay(alignment: .topLeading) {
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: GridStyle.badgeSize))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                            .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                            .background(Circle().fill(selected ? .white : .black.opacity(0.25)))
                            .padding(GridStyle.badgeInset).shadow(radius: 2)
                            .accessibilityLabel(selected ? "Selected" : "Not selected")
                    }
                }

                Text(comic.title).font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .modifier(LibraryComicHoverDetails(comic: comic, focused: focused))
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cg = await loadCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }

    /// A thin red progress line hugging the cover's bottom edge (over a faint track). No text
    /// block — just the line. Archives (unknown total) show only the faint track to mark "opened".
    @ViewBuilder private var progressBadge: some View {
        if let p = comic.progress {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.25))
                    Rectangle().fill(Color.red)
                        .frame(width: g.size.width * CGFloat(p.fraction))
                }
            }
            .frame(height: 3)
        }
    }
}

/// A metadata detail popover for a library comic. Loads `ComicInfo.xml` on demand (folder or —
/// cheaply, via the streaming extraction — archive), then shows the credits/publisher/genre rows
/// and the story summary. Nothing is loaded until you open it, so scans stay fast.
private struct ComicDetailsView: View {
    let comic: Comic
    @Environment(\.dismiss) private var dismiss
    @State private var info: ComicInfo?
    @State private var cover: CGImage?
    @State private var loading = true
    @State private var refreshing = false
    @State private var showFetch = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Comic Details").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .top, spacing: 24) {
                        Group {
                            if let cover {
                                Image(decorative: cover, scale: 1)
                                    .resizable().scaledToFit()
                            } else {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(.white.opacity(0.05))
                                    .overlay { Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary) }
                            }
                        }
                        .frame(width: 136, height: 204)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(info?.displayTitle ?? comic.title)
                                .font(.system(size: 27, weight: .bold))
                                .fixedSize(horizontal: false, vertical: true)
                            if let writer = info?.writer, !writer.isEmpty {
                                Text(writer).font(.system(size: 16)).foregroundStyle(.secondary)
                            }
                            if let series = info?.series, !series.isEmpty, series != info?.displayTitle {
                                Text(series).font(.system(size: 15)).foregroundStyle(.secondary)
                            }
                            let pages = info?.pageCount ?? (comic.pageCount > 0 ? comic.pageCount : comic.progress?.count ?? 0)
                            if pages > 0 {
                                Label("\(pages) pages", systemImage: "book.pages")
                                    .font(.system(size: 14)).foregroundStyle(.secondary)
                            }
                            if loading {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text("Reading metadata…").font(.system(size: 14)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    metadataSection("Publication", keys: ["Series", "Issue", "Date", "Publisher", "Genre", "Language", "Rating"])
                    metadataSection("Creators", keys: ["Writer", "Pencils", "Inks", "Colors", "Letters", "Editor", "Cover"])
                    metadataSection("Characters & teams", keys: ["Characters", "Teams"], wide: true)

                    if let summary = info?.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionTitle("Synopsis")
                            Text(summary).font(.system(size: 16)).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if !loading, info?.metadataRows.isEmpty != false, info?.summary?.isEmpty != false {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No metadata yet").font(.system(size: 17, weight: .semibold))
                            Text("Find this comic online to add its synopsis, publication details, and credits.")
                                .font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let error, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.system(size: 14)).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24).textSelection(.enabled)
            }
            .scrollIndicators(.visible, axes: .vertical)
            Divider()
            HStack(spacing: 16) {
                if let web = info?.web, let url = URL(string: web),
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    Link("Metadata source", destination: url).font(.system(size: 14))
                }
                Spacer()
                if !loading {
                    if info?.comicVineVolumeID != nil {
                        Button {
                            Task { await refreshLinkedMetadata() }
                        } label: {
                            Label(refreshing ? "Refreshing…" : "Refresh metadata",
                                  systemImage: "arrow.clockwise")
                        }
                        .disabled(!ComicVine.hasKey || refreshing)
                    } else {
                        Button {
                            showFetch = true
                        } label: {
                            Label(info == nil ? "Fetch metadata online" : "Update metadata online",
                                  systemImage: "arrow.down.doc")
                        }
                    }
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 760, height: 700)
        .task(id: comic.id) { await reload() }
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "")) {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cover = await loadCover(url, local: .shared, maxPixel: 408) }
        }
        .sheet(isPresented: $showFetch) {
            MetadataFetchSheet(comic: comic) { Task { await reload() } }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 18, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func metadataSection(_ title: String, keys: [String], wide: Bool = false) -> some View {
        let rows = (info?.metadataRows ?? []).filter { keys.contains($0.key) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                sectionTitle(title)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: wide ? 1 : 2),
                          alignment: .leading, spacing: 20) {
                    ForEach(rows, id: \.key) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.key).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                            Text(row.value).font(.system(size: 16))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func reload() async {
        loading = true
        error = nil
        let isArchive = comic.isArchive, url = comic.url
        info = await Task.detached {
            ComicInfo.load(forComic: url, isArchive: isArchive)
        }.value
        loading = false
    }

    private func refreshLinkedMetadata() async {
        guard !refreshing else { return }
        refreshing = true
        error = nil
        defer { refreshing = false }

        do {
            _ = try await MetadataRefresh.refresh(comic)
            await reload()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Refresh failed."
        }
    }
}

/// Search ComicVine for a comic and save the chosen match as its `ComicInfo.xml`.
private struct MetadataFetchSheet: View {
    let comic: Comic
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [ComicVine.Volume] = []
    @State private var searching = false
    @State private var saving: Int?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fetch metadata").font(.headline)
            if !ComicVine.hasKey {
                Text("Add a ComicVine API key in Settings → Library first.")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                TextField("Search title…", text: $query).textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }.disabled(query.isEmpty || searching)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            if searching {
                HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 60)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(results) { v in
                            Button { Task { await pick(v) } } label: { row(v) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .frame(minHeight: 260)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 460, height: 460)
        .onAppear { query = TitleCleaner.clean(comic.title); Task { await search() } }
    }

    private func row(_ v: ComicVine.Volume) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: v.coverURL) { img in img.resizable().scaledToFill().frame(width: 40, height: 60, alignment: .trailing).contentShape(Rectangle()).clipped() } placeholder: {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            }
            .frame(width: 40, height: 60).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(v.name).font(.callout.weight(.medium)).lineLimit(2)
                Text(v.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if saving == v.id { ProgressView().controlSize(.small) }
            else { Image(systemName: "square.and.arrow.down").foregroundStyle(.secondary) }
        }
        .padding(8).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func search() async {
        guard !query.isEmpty else { return }
        error = nil; searching = true
        defer { searching = false }
        do { results = try await ComicVine.searchVolumes(query) }
        catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Search failed." }
    }

    private func pick(_ v: ComicVine.Volume) async {
        saving = v.id; error = nil
        defer { saving = nil }
        do {
            let info = try await ComicVine.comicInfo(forVolume: v.id)
            let url = comic.url, isArchive = comic.isArchive
            try await Task.detached(priority: .utility) { try info.save(forComic: url, isArchive: isArchive) }.value
            onSaved(); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// A compact fixed-width cover for the home "Continue Reading" shelf: cover + progress line +
/// a small percentage, and the comic's title beneath. Tapping resumes at the last page.
struct ContinueCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let comic: Comic
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?
    private static var width: CGFloat { GridStyle.shelfWidth }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comic.readingKey, placeholder: {
                    Image(systemName: comic.isArchive ? "doc.zipper" : "book.closed")
                        .font(.system(size: 30)).foregroundStyle(.secondary)
                }, bottomOverlay: {
                    if let p = comic.progress {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.25))
                                Rectangle().fill(Color.red).frame(width: g.size.width * CGFloat(p.fraction))
                            }
                        }
                        .frame(height: 3)
                    }
                })
                .frame(width: Self.width)

                Text(comic.title).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                    .frame(width: Self.width)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .modifier(LibraryComicHoverDetails(comic: comic))
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cg = await loadCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }
}

/// A delayed, local-only metadata preview shared by library grids and home shelves.
/// Only a settled hover reads metadata; moving through a grid does not extract every archive.
private struct LibraryComicHoverDetails: ViewModifier {
    let comic: Comic
    var focused = false
    @State private var hovering = false
    @State private var presented = false
    @State private var loading = false
    @State private var info: ComicInfo?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                if !inside { presented = false }
            }
            .simultaneousGesture(TapGesture().onEnded {
                hovering = false
                presented = false
            })
            .popover(isPresented: $presented, arrowEdge: .trailing) {
                LibraryComicHoverCard(comic: comic, info: info, loading: loading)
                    .preferredColorScheme(.dark)
            }
            .task(id: comic.url.absoluteString + "|\(hovering)|\(focused)") {
                guard hovering || focused else { return }
                do {
                    try await Task.sleep(for: .milliseconds(700))
                    try Task.checkCancellation()
                    info = nil
                    loading = true
                    let url = comic.url, isArchive = comic.isArchive
                    let loaded = await Task.detached(priority: .utility) {
                        ComicInfo.load(forComic: url, isArchive: isArchive)
                    }.value
                    try Task.checkCancellation()
                    info = loaded
                    loading = false
                    // Present the settled metadata size. Replacing the loading
                    // content inside an opening native popover can trigger an
                    // AppKit animated resize while its anchor is disappearing.
                    presented = true
                } catch { /* Leaving or recycling the card cancels the preview. */ }
            }
            .onDisappear {
                hovering = false
                presented = false
            }
    }
}

private struct LibraryComicHoverCard: View {
    let comic: Comic
    let info: ComicInfo?
    let loading: Bool

    private var pageCount: Int {
        [info?.pageCount ?? 0, comic.pageCount, comic.progress?.count ?? 0].first(where: { $0 > 0 }) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(info?.displayTitle ?? comic.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if pageCount > 0 {
                Label("\(pageCount) pages", systemImage: "doc.text")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let rows = [
                ("Author", info?.writer), ("Penciller", info?.penciller),
                ("Year", info?.year), ("Publisher", info?.publisher)
            ].compactMap { label, value -> (String, String)? in
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (label, value)
            }
            if !rows.isEmpty {
                Divider()
                ForEach(rows, id: \.0) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.0).font(.caption.weight(.semibold))
                            .frame(width: 90, alignment: .leading)
                        Text(row.1).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading details…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16).frame(width: 320, alignment: .leading)
    }
}

/// A fixed-width card for a collection item on a home shelf — matches the library cover size.
struct CollectionShelfCard: View {
    let item: CollectionItem
    let action: () -> Void
    private static var width: CGFloat { GridStyle.shelfWidth }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile(width: Self.width,
                          borderColor: item.mustRead ? .orange.opacity(0.9) : GridStyle.hairline,
                          borderWidth: item.mustRead ? 2 : 1) {
                    CollectionCover(item: item)
                }
                .overlay(alignment: .topLeading) {
                    if item.mustRead {
                        CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
                    }
                }
                .overlay { DownloadOverlay(item: item) }
                Text(TitleCleaner.clean(item.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                    .frame(width: Self.width)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

/// Hand-cursor support for library cards; CoverTile supplies the hover highlight.
private struct HoverLift: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if !hovering { hovering = true }
                    NSCursor.pointingHand.set()
                case .ended:
                    hovering = false
                    NSCursor.arrow.set()
                }
            }
    }
}

private extension View {
    func hoverLift() -> some View { modifier(HoverLift()) }
}

/// Confirms removing a comic from the library, with an opt-in to also delete the file from disk.
private struct DeleteFolderSheet: View {
    let group: LibraryGroup
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete folder “\(group.name)”?").font(.headline)
            Text("This folder and everything inside it will be moved to the Trash, including all issues and subfolders.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(group.url.path).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive, action: onDelete)
            }
        }
        .padding(20).frame(width: 440)
    }
}

private struct DeleteComicSheet: View {
    let comic: Comic
    let onCancel: () -> Void
    let onDelete: (_ fromDisk: Bool) -> Void
    @State private var alsoDeleteFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete “\(comic.title)”?").font(.headline)
            Text(alsoDeleteFile
                 ? "The comic will be removed from your library and its file moved to the Trash."
                 : "The comic will be removed from your library. The file stays on disk — it just "
                   + "won't be shown until you add it back.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Also delete the file from disk (moves it to the Trash)", isOn: $alsoDeleteFile)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(alsoDeleteFile ? "Delete File" : "Remove", role: .destructive) {
                    onDelete(alsoDeleteFile)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Reset progress, with an explicit opt-in to erase chapter markers as well.
struct ResetReadingSheet: View {
    let title: String
    var includesFolder = false
    let onReset: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var resetChapters = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reset reading for \(title)?")
                .font(.headline)
            Text("Reading progress and its Continue Reading / Recently Read entries will be cleared. Chapter markers are kept unless you select the option below.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if includesFolder {
                Text("Applies to every comic in this folder and its subfolders.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Local covers will be refreshed from the current first page.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Also reset chapter markers", isOn: $resetChapters)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Reset Reading", role: .destructive) {
                    onReset(resetChapters)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}


private struct SeriesCredits: View {
    let comic: Comic
    @State private var credits = ""
    var body: some View {
        Group {
            if !credits.isEmpty { Text(credits).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .task(id: comic.id) {
            credits = ""
            let url = comic.url
            let archive = comic.isArchive
            let value = await Task.detached(priority: .utility) {
                guard let info = ComicInfo.load(forComic: url, isArchive: archive) else { return "" }
                return [info.writer, info.penciller, info.publisher].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            }.value
            guard !Task.isCancelled else { return }
            credits = value
        }
    }
}


enum HomeSection: String, CaseIterable, Identifiable {
    case continueReading, upNext, recentlyAdded, pinned, rediscover, recentlyRead
    var id: String { rawValue }
    var kind: SmartCollectionKind? { SmartCollectionKind(rawValue: rawValue) }
    var title: String { kind?.title ?? "Pinned Collections" }

    static func ordered(_ saved: String) -> [HomeSection] {
        var seen = Set<HomeSection>()
        return (saved.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) } + allCases)
            .filter { seen.insert($0).inserted }
    }

    static func moving(_ section: HomeSection, by offset: Int, in saved: String) -> String {
        var order = ordered(saved)
        guard let from = order.firstIndex(of: section), order.indices.contains(from + offset) else { return saved }
        order.swapAt(from, from + offset)
        return order.map(\.rawValue).joined(separator: ",")
    }
}

private struct HomeCustomizationView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("home.hiddenShelves") private var hidden = ""
    @AppStorage("home.shelfOrder") private var savedOrder = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Customize Home").font(.title2.bold())
            Text("Choose which shelves appear and arrange their order.")
                .foregroundStyle(.secondary)
            let order = HomeSection.ordered(savedOrder)
            ForEach(Array(order.enumerated()), id: \.element.id) { index, section in
                HStack {
                    Toggle(section.title, isOn: Binding(get: {
                        !hidden.split(separator: ",").contains(Substring(section.rawValue))
                    }, set: { visible in
                        var values = Set(hidden.split(separator: ",").map(String.init))
                        if visible { values.remove(section.rawValue) } else { values.insert(section.rawValue) }
                        hidden = values.sorted().joined(separator: ",")
                    }))
                    Spacer()
                    Button { savedOrder = HomeSection.moving(section, by: -1, in: savedOrder) } label: {
                        Image(systemName: "arrow.up")
                    }.disabled(index == 0).help("Move \(section.title) up")
                    Button { savedOrder = HomeSection.moving(section, by: 1, in: savedOrder) } label: {
                        Image(systemName: "arrow.down")
                    }.disabled(index == order.count - 1).help("Move \(section.title) down")
                }
            }
            HStack {
                Button("Restore Defaults") { hidden = ""; savedOrder = "" }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.top, 8)
        }.padding(24).frame(width: 430).preferredColorScheme(.dark)
    }
}


private enum LibrarySeriesStatus {
    static func progress(in comics: [Comic], folder: URL) -> (completed: Int, total: Int)? {
        let path = folder.standardizedFileURL.path
        let members = comics.filter { $0.url.standardizedFileURL.deletingLastPathComponent().path == path }
        guard members.count > 1 else { return nil }
        let completed = members.filter { $0.progress.map { $0.count > 0 && $0.page >= $0.count } ?? false }.count
        return (completed, members.count)
    }
}

private struct LibrarySeriesCard: View {
    let name: String
    let issues: [Comic]
    let cache: ThumbnailCache
    let action: () -> Void
    private var completed: Int { issues.filter { $0.progress.map { $0.count > 0 && $0.page >= $0.count } ?? false }.count }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile {
                    if let url = issues.first?.coverURL {
                        LocalComicCover(url: url, archive: nil, comicKey: issues.first?.readingKey)
                    } else if let comic = issues.first, comic.isArchive {
                        LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                    } else { Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.secondary) }
                }
                Text(name).font(.callout.weight(.semibold)).lineLimit(1).cardCaptionAlignment()
                Text("\(issues.count) issues · \(completed) read").font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
                ProgressView(value: Double(completed), total: Double(max(1, issues.count))).tint(.red)
            }
        }.buttonStyle(.plain).help("Show issues in \(name)")
    }
}
