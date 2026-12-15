import SwiftUI
import AppKit

/// The Online section: switches between configured catalog sources in one browsable view —
/// covers, titles, descriptions, metadata, and mirror downloads — and lets you drill into a
/// source's sub-catalogs (folders). Downloads land in the local library. Styled to match the
/// library (black bars, white text, red accents). Keeps its own folder back stack; the visible
/// back control pops it, then returns to the library.
struct BrowseView: View {
    @Environment(AppRouter.self) private var router
    private let sources = CatalogSourceStore.shared
    private let plugins = SourcePluginStore.shared
    private let aggregator = CatalogAggregator.shared

    /// Persistent Online state (search, drilled folders, sort/filter, scroll window + anchor). Lives
    /// in a singleton so leaving Online for the Library and coming back restores where you were —
    /// same search, same comics, same scroll position. `RootView` recreates this view on every route
    /// change, so anything that must survive that can't be plain `@State`.
    @State private var browseState = BrowseState.shared
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0
    @State private var loadingChild = false
    @State private var childError: String?
    @State private var choosingCover: CollectionItem?
    @State private var recoveryPlugin: SourcePlugin?
    @State private var sessionRecovery = SourceSessionRecovery()
    @State private var childRecoveryPlugin: SourcePlugin?
    @State private var childTask: Task<Void, Never>?
    @State private var childGeneration = UUID()
    @State private var retryChild: (() -> Void)?
    /// True while a debounce is pending or a background filter is running (drives the "Searching…"
    /// feedback so the grid never just freezes).
    @State private var isFiltering = false
    @State private var keyMonitor = KeyMonitor()
    /// Multi-select mode: tapping toggles selection instead of opening the page.
    private var selecting: Bool {
        get { browseState.selecting }
        nonmutating set { browseState.selecting = newValue }
    }
    private var selectedIDs: Set<String> {
        get { browseState.selectedIDs }
        nonmutating set { browseState.selectedIDs = newValue }
    }
    /// Memoizes the sorted list + letter index so the 18k-comic grid isn't re-sorted per render.
    @State private var displayCache = DisplayCache()
    @State private var randomLetters: [AZLetter] = []
    @State private var randomLettersToken = ""
    private var shelf: RandomShelf { browseState.randomShelf }
    static let pageSize = 400
    // Set when the user picks "New Collection…" from a card, to present the naming sheet.
    @State private var pendingNewCollectionItem: CollectionItem?
    // Presents the Downloads queue panel.
    @State private var showDownloads = false
    private let downloadManager = DownloadManager.shared

    private struct CatalogOption: Identifiable {
        let id: String
        let name: String
    }
    private var catalogOptions: [CatalogOption] {
        sources.sources.map { CatalogOption(id: $0.id, name: $0.name) }
            + plugins.enabledPlugins.map { CatalogOption(id: "plugin:" + $0.id, name: $0.name) }
    }
    private var selectedCatalog: CatalogOption? {
        let key = browseState.selectedSourceKey
            ?? browseState.stack.first?.sourceID.map { "plugin:" + $0 }
        return catalogOptions.first { $0.id == key } ?? catalogOptions.first
    }
    private var rootCatalog: RemoteCatalog? {
        selectedCatalog.flatMap { aggregator.catalog(forSourceKey: $0.id) }
    }
    private var levelComics: [RemoteComic] {
        let comics = browseState.stack.last?.comics ?? rootCatalog?.comics ?? []
        guard browseState.stack.isEmpty, browseState.section == .recentlyAdded,
              let firstSeen = rootCatalog?.firstSeenAt else { return comics }
        let cutoff = Date().timeIntervalSince1970 - 30 * 24 * 60 * 60
        return comics.filter { (firstSeen[$0.id] ?? 0) >= cutoff }
    }
    private var allLevelFolders: [RemoteCatalog.ChildCatalog] { browseState.stack.last?.childCatalogs ?? rootCatalog?.childCatalogs ?? [] }
    private func isPagination(_ folder: RemoteCatalog.ChildCatalog) -> Bool {
        folder.name.lowercased().hasPrefix("next page")
    }
    private var levelFolders: [RemoteCatalog.ChildCatalog] { allLevelFolders.filter { !isPagination($0) } }
    private var nextPage: RemoteCatalog.ChildCatalog? { allLevelFolders.first(where: isPagination) }
    private var sourceFailures: [SourceFailure] { aggregator.sourceFailures.filter { $0.id == selectedCatalog?.id } }
    private var showingCachedSource: Bool { selectedCatalog.map { aggregator.cachedSources.contains($0.id) } ?? false }
    private var levelTitle: String { browseState.stack.last?.name ?? "Online" }

    /// "1000 comics · 22 without mirror" — reflects what's currently shown (respects search).
    /// In select mode, shows how many are selected instead.
    private var countSummary: String {
        if selecting { return "\(selectedIDs.count) selected · tap covers to choose" }
        if isFiltering { return "Searching…" }
        if aggregator.previewSources.contains(selectedCatalog?.id ?? "") {
            if selectedCatalog.map({ !aggregator.isLoadingSource($0.id) }) == true {
                return "\(filteredComics.count) comics · Catalog incomplete"
            }
            return shuffling ? "\(min(200, filteredComics.count)) comics · Loading catalog…"
                : "\(filteredComics.count) matches · Searching catalog…"
        }
        if shuffling { return "Random \(min(200, filteredComics.count)) of \(filteredComics.count)" }
        let shown = filteredComics.count
        let noun = shown == 1 ? "comic" : "comics"
        if browseState.mustReadOnly { return "\(shown) must-read \(noun)" }
        let noMirror = displayCache.missingMirrors(in: filteredComics, token: displayToken)
        return "\(shown) \(noun) · \(noMirror) without mirror"
    }

    /// A key that changes whenever the displayed set changes (level, search, filter, sort) —
    /// used to memoize sorting and to reset the scroll window.
    private var displayToken: String {
        "\(catalogRevision)|\(browseState.activeQuery)|\(browseState.section.rawValue)|\(browseState.sortMode.rawValue)"
    }

    /// Identifies the current browse level (home or a drilled-in folder).
    private var levelKey: String {
        "\(selectedCatalog?.id ?? "")|\(browseState.stack.count)|\(browseState.stack.last?.sourceURL.absoluteString ?? "home")"
    }

    /// Re-run the background filter whenever the level, must-read toggle, or debounced query change.
    private var catalogRevision: String {
        let rootRevision = aggregator.sourceRevisions[selectedCatalog?.id ?? "", default: 0]
        return "\(levelKey)|\(rootRevision)|\(browseState.revision)"
    }
    private var searchContext: String { "\(catalogRevision)|\(browseState.section.rawValue)" }


    /// The base set for the grid, then sorted + letter-indexed (memoized). The expensive text
    /// filter runs off the main thread (see `runSearchFilter`) and lands in `searchResults`; the
    /// cheap must-read Bool scan stays here.
    private var display: DisplayResult {
        if !browseState.activeQuery.isEmpty {
            // Search results arrive pre-ranked by relevance (see runSearchFilter); keep that order
            // and drop the A–Z rail, which only makes sense for an alphabetical list.
            return DisplayResult(comics: browseState.searchResults ?? [], letters: [])
        }
        let base = levelComics
        if shuffling {
            return DisplayResult(comics: base, letters: randomLettersToken == displayToken ? randomLetters : [])
        }
        return displayCache.compute(base: base, sort: browseState.sortMode, token: displayToken, mustReadOnly: browseState.mustReadOnly)
    }

    private var filteredComics: [RemoteComic] { display.comics }

    var body: some View {
        @Bindable var browseState = browseState
        return ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.zIndex(2)
                if browseState.stack.isEmpty { catalogSections }
                Divider().overlay(.white.opacity(0.12))
                content
                    .id(levelKey)
                    .transition(.asymmetric(insertion: .move(edge: .leading),
                                            removal: .move(edge: .trailing)))
                    .clipped()
            }
        }
        .tint(.white)
        .task(id: "\(displayToken)|random:\(shuffling)") {
            guard shuffling, !aggregator.previewSources.contains(selectedCatalog?.id ?? "") else { return }
            let token = displayToken
            let base = levelComics
            let sort = browseState.sortMode
            let prepared = await displayCache.prepare(base: base, sort: sort, token: token)
            guard !Task.isCancelled else { return }
            randomLetters = prepared.letters
            randomLettersToken = token
        }
        .sheet(item: $recoveryPlugin, onDismiss: { sessionRecovery.browserClosed() }) {
            SourcePluginSessionSheet(plugin: $0)
        }
        .sheet(item: $choosingCover) { RemoteCoverPickerSheet(item: $0) }
        .sheet(item: $pendingNewCollectionItem) { NewCollectionSheet(item: $0) }
        .task {
            await downloadManager.refreshCompletedDownloads()
            await OfflineComicStore.shared.refreshAvailability()
        }
        .onAppear {
            if browseState.selectedSourceKey == nil { browseState.selectedSourceKey = selectedCatalog?.id }
            else if browseState.selectedSourceKey != selectedCatalog?.id { selectCatalog(selectedCatalog?.id) }
            keyMonitor.start(key: handleKey)
            if !aggregator.loadedOnce { Task { await aggregator.loadRoots() } }
        }
        .onDisappear { keyMonitor.stop(); cancelChild(); sessionRecovery.cancel() }
        .onChange(of: catalogOptions.map(\.id)) { _, _ in
            if browseState.selectedSourceKey != selectedCatalog?.id { selectCatalog(selectedCatalog?.id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshCurrentSection)) { _ in
            if let current = browseState.stack.last { reopen(current) }
            else if let selectedCatalog { Task { await aggregator.retrySource(selectedCatalog.id) } }
            else { Task { await aggregator.loadRoots(refresh: true) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .browseBack)) { _ in back() }
        .onChange(of: browseState.invalidationRevision) { _, _ in cancelChild(); childError = nil }
        .background {
            BrowseSearchDriver(state: browseState, context: searchContext) { query, token in
                if query.isEmpty {
                    browseState.activeQuery = ""
                    browseState.searchResults = nil
                    browseState.resultsToken = ""
                    isFiltering = false
                    return
                }
                guard token != browseState.resultsToken else { isFiltering = false; return }
                isFiltering = true
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    let matches = try await CatalogSearchCache.shared.search(comics: levelComics, scope: "browse:" + levelKey,
                        revision: catalogRevision, query: query, mode: .browse, mustReadOnly: browseState.mustReadOnly)
                    try Task.checkCancellation()
                    guard query == browseState.searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                          token == searchContext + "|" + query else { return }
                    browseState.activeQuery = query
                    browseState.searchResults = matches
                    browseState.resultsToken = token
                    isFiltering = false
                } catch { /* A newer request owns the result and busy state. */ }
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if sources.sources.isEmpty && plugins.enabledPlugins.isEmpty {
            emptyNoSources
        } else if loadingChild {
            centered {
                VStack { ProgressView().controlSize(.large); Button("Cancel") { cancelChild() } }
            }
        } else if browseState.stack.isEmpty && selectedCatalog.map({ aggregator.isLoadingSource($0.id) }) == true && levelComics.isEmpty && levelFolders.isEmpty {
            centered { ProgressView().controlSize(.large) }
        } else if let childError {
            errorView(childError) { self.childError = nil; retryChild?() }
        } else {
            grid
        }
    }

    private var emptyNoSources: some View {
        centered {
            VStack(spacing: 14) {
                Image(systemName: "externaldrive.badge.plus").font(.system(size: 48))
                    .foregroundStyle(.white.opacity(0.5))
                Text("No online sources yet").font(.title2.bold())
                Text("Add a catalog URL or install a source plugin in Settings.")
                    .foregroundStyle(.white.opacity(0.6))
                SettingsLink { Label("Open Settings", systemImage: "gearshape") }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            .padding(40)
        }
    }

    /// Random landing applies only at the home level with no search / must-read / select mode.
    private var canShuffle: Bool {
        browseState.stack.isEmpty && browseState.activeQuery.isEmpty
            && !browseState.mustReadOnly && !selecting
    }
    private var shuffling: Bool { canShuffle && shelf.active }

    private var grid: some View {
        @Bindable var bs = browseState
        let d = display
        let startup = browseState.stack.isEmpty ? selectedCatalog.flatMap { aggregator.startupShelves[$0.id] } : nil
        let items = shuffling ? shelf.sampleCatalog(d.comics, startup: startup, scope: levelKey) : d.comics
        return WindowedCoverGrid(
            items: items,
            letters: d.letters,
            windowStart: $bs.windowStart,
            windowCount: $bs.windowCount,
            resetKey: "\(levelKey)|\(browseState.activeQuery)|\(browseState.mustReadOnly)|\(browseState.sortMode.rawValue)|order:\(browseState.orderingRevision)",
            pageSize: Self.pageSize,
            showRail: !selecting,
            restoreID: shuffling ? nil : browseState.anchorID,
            onActiveIndex: { idx in
                // Remember the top-visible comic (so returning to Online lands here) and warm the
                // next ~12 rows of covers ahead. In shuffle mode the order is random, so skip the
                // A–Z anchor and just prefetch.
                if !shuffling, d.comics.indices.contains(idx) { browseState.anchorID = d.comics[idx].id }
                let base = max(0, idx - 8), end = min(items.count, idx + 60)
                guard base < end, idx >= 0, idx < end else { return }
                let ordered = Array(items[idx..<end]) + Array(items[base..<idx])
                let urls = Array(ordered.compactMap { $0.coverRequest.map { PluginResourceRegistry.shared.boundURL(for: $0) } })
                Task { await RemoteImageCache.shared.setPrefetchTarget(urls, maxPixel: 320) }
            },
            onReset: { browseState.anchorID = nil },
            shuffleActive: shuffling,
            onShuffle: canShuffle
                ? { browseState.toggleShuffle() } : nil,
            onReshuffle: canShuffle ? { browseState.reshuffle() } : nil,
            onBeforeLetterJump: { browseState.disableShuffle() },
            header: {
                if browseState.stack.isEmpty, let selectedCatalog,
                   aggregator.isLoadingSource(selectedCatalog.id), !levelComics.isEmpty,
                   aggregator.startupShelves[selectedCatalog.id] == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading more comics… \(levelComics.count) loaded")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, GridStyle.hPadding).padding(.top, 12)
                }
                if (!sourceFailures.isEmpty || showingCachedSource) && browseState.stack.isEmpty { errorBanner }
                if d.comics.isEmpty && levelFolders.isEmpty {
                    if isFiltering {
                        ProgressView().controlSize(.small).padding(.top, 60)
                    } else {
                        Text(aggregator.previewSources.contains(selectedCatalog?.id ?? "")
                             ? (selectedCatalog.map { aggregator.isLoadingSource($0.id) } == true
                                ? "Searching available comics… More results may appear."
                                : "Catalog incomplete. Retry to search all comics.")
                             : (browseState.activeQuery.isEmpty ? "Nothing here." : "No matches."))
                            .foregroundStyle(.white.opacity(0.5)).padding(.top, 60)
                    }
                }
            },
            leading: {
                ForEach(levelFolders) { folder in
                    FolderCard(name: folder.name) { open(folder) }
                }
            },
            cell: { comic in
                let seenAt = rootCatalog?.firstSeenAt?[comic.id] ?? 0
                let isNew = seenAt > Date().timeIntervalSince1970 - 30 * 24 * 60 * 60
                ComicCard(comic: comic, selecting: selecting,
                          selected: selectedIDs.contains(comic.id), lastOpened: browseState.lastOpenedID == comic.id,
                          isNew: isNew,
                          onTap: { tapComic(comic) })
                .draggable(CollectionItem(remote: comic).dragValue)
                .contextMenu {
                    Button("Choose cover…") { choosingCover = CollectionItem(remote: comic) }
                    if let key = CollectionItem(remote: comic).comicReadingKey { ComicFormatMenu(comicKey: key) }
                    AddToCollectionMenu(item: CollectionItem(remote: comic),
                                        pendingNew: $pendingNewCollectionItem)
                    if comic.canRead && !comic.opensCatalog {
                        Divider()
                        if let entry = OfflineComicStore.shared.displayEntry(for: comic) {
                            Button("Remove offline copy", role: .destructive) { downloadManager.removeOffline(entry) }
                        } else {
                            Button("Download for offline reading") { downloadManager.download(CollectionItem(remote: comic)) }
                        }
                    }
                }
            }
        )
    }

    private var errorBanner: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(sourceFailures) { failure in
                HStack {
                    if SourceErrorPresentation(failure.detail).statusCode == 403 {
                        SourceVerificationIllustration()
                            .scaleEffect(0.4).frame(width: 64, height: 60)
                    }
                    VStack(alignment: .leading) {
                        Text("\(failure.name): \(failure.summary)").font(.caption.bold())
                        Text(failure.detail).font(.caption2).textSelection(.enabled)
                    }
                    Spacer()
                    if failure.id.hasPrefix("plugin:"), let plugin = plugins.plugin(id: String(failure.id.dropFirst(7))) {
                        Button("Open source browser") {
                            recover(plugin) { Task { await aggregator.retrySource(failure.id) } }
                        }
                    } else if let url = URL(string: failure.id) {
                        Button("Retry") { Task { await aggregator.retrySource(failure.id) } }
                            .disabled(aggregator.isLoadingSource(failure.id))
                        Button("Open source") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            if showingCachedSource { Text(aggregator.loading ? "Showing saved catalog while it refreshes." : "Showing saved catalog. The source could not refresh.").font(.caption2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(sourceFailures.isEmpty ? Color.white.opacity(0.08) : Color.red.opacity(0.25))
        .padding(.horizontal, 30).padding(.top, 12)
    }

    private func centered<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        v().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ text: String, retry: @escaping () -> Void) -> some View {
        let message = SourceErrorPresentation(text)
        return centered {
            VStack(spacing: 10) {
                if message.statusCode == 403 {
                    SourceVerificationIllustration()
                    Text("A little checkpoint")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle)
                }
                Text(message.title).font(.title2.weight(.semibold))
                Text(message.detail).font(.caption).multilineTextAlignment(.center)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                if let plugin = childRecoveryPlugin {
                    Button("Open source browser") { recover(plugin, retry: retry) }
                    Text("Complete any verification, then close the browser to reconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                } else { Button("Try again", action: retry).tint(.red) }
            }.padding(40)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        @Bindable var browseState = browseState
        return SectionToolbar {
            HStack(spacing: 10) {
                if !browseState.stack.isEmpty {
                    Button { back() } label: { Image(systemName: "chevron.left") }.help("Back to previous catalog")
                }
                SectionHeading(
                    title: browseState.stack.isEmpty ? "Online" : levelTitle,
                    detail: countSummary
                )
            }
        } search: {
            NavigationSearchField(prompt: selectedCatalog.map { "Search " + $0.name } ?? "Search this catalog", text: $browseState.searchText, onlineSuggestions: true, suggestionComics: levelComics, suggestionRevision: catalogRevision)
        } actions: {
            HStack(spacing: 12) {
                CoverSizeMenu(width: $coverWidth)
                NavigationHistoryButtons()
                if let selectedCatalog {
                    Menu {
                        ForEach(catalogOptions) { option in
                            Button { selectCatalog(option.id) } label: {
                                if option.id == selectedCatalog.id { Label(option.name, systemImage: "checkmark") }
                                else { Text(option.name) }
                            }
                        }
                    } label: {
                        Text(selectedCatalog.name).lineLimit(1).truncationMode(.tail)
                    }
                    .help("Choose online catalog")
                }
                if let nextPage {
                    Button { open(nextPage) } label: { Label("Next page", systemImage: "chevron.right") }
                        .disabled(loadingChild).help("Next page")
                }
                if selecting {
                    Button("Open \(selectedIDs.count)") { openSelected() }.disabled(selectedIDs.isEmpty)
                    Button("Done") { exitSelection() }
                } else {
                    Menu {
                        ForEach(SortMode.allCases, id: \.self) { mode in
                            Button { browseState.chooseSort(mode) } label: {
                                if browseState.sortMode == mode && !shuffling { Label(mode.title, systemImage: "checkmark") }
                                else { Text(mode.title) }
                            }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    .help("Sort comics")
                    Menu {
                        Button("Select comics") { selecting = true }
                        Button("Search all loaded catalogs") { router.showOnlineSearch(query: browseState.searchText) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .help("Catalog actions")
                    Button {
                        if let current = browseState.stack.last { reopen(current) }
                        else if let selectedCatalog { Task { await aggregator.retrySource(selectedCatalog.id) } }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh catalog · Incremental sources check for new comics")
                    .contextMenu {
                        if browseState.stack.isEmpty, let sourceID = selectedCatalog?.id,
                           sourceID.hasPrefix("plugin:"),
                           let plugin = plugins.plugin(id: String(sourceID.dropFirst(7))),
                           plugin.capabilities?.contains("incremental-catalog") == true {
                            Button("Rebuild full catalog") { Task { await aggregator.refreshPlugin(plugin.id, full: true) } }
                        }
                    }
                    Menu {
                        Button("Check for Updates") {
                            if let current = browseState.stack.last { reopen(current) }
                            else if let selectedCatalog { Task { await aggregator.retrySource(selectedCatalog.id) } }
                        }
                        if browseState.stack.isEmpty, let sourceID = selectedCatalog?.id,
                           sourceID.hasPrefix("plugin:"),
                           let plugin = plugins.plugin(id: String(sourceID.dropFirst(7))),
                           plugin.capabilities?.contains("incremental-catalog") == true {
                            Button("Rebuild full catalog") { Task { await aggregator.refreshPlugin(plugin.id, full: true) } }
                        }
                    } label: { Image(systemName: "chevron.down").font(.caption2) }
                    .menuIndicator(.hidden).help("Catalog refresh options")
                }
            }
        }
    }

    private var catalogSections: some View {
        HStack(spacing: 8) {
            ForEach(OnlineCatalogSection.allCases) { section in
                Button { browseState.chooseSection(section) } label: {
                    Text(section.title).font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(browseState.section == section ? Color.white.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .foregroundStyle(browseState.section == section ? .primary : .secondary)
                .accessibilityAddTraits(browseState.section == section ? .isSelected : [])
            }
            Spacer()
            if let lastSync = rootCatalog?.lastSyncedAt {
                Text("Updated " + Date(timeIntervalSince1970: lastSync).formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 8)
    }

    // MARK: Actions

    private func recover(_ plugin: SourcePlugin, retry: @escaping () -> Void) {
        sessionRecovery.prepare(retry)
        recoveryPlugin = plugin
    }

    private func selectCatalog(_ key: String?) {
        guard browseState.selectedSourceKey != key else { return }
        cancelChild()
        sessionRecovery.cancel()
        childError = nil; childRecoveryPlugin = nil; retryChild = nil
        exitSelection()
        browseState.selectedSourceKey = key
        browseState.resetNavigation()
        browseState.revision += 1
    }

    private func cancelChild() {
        childTask?.cancel()
        childTask = nil
        childGeneration = UUID()
        loadingChild = false
    }

    private func runChild(retry: @escaping () -> Void,
                          operation: @escaping @MainActor () async throws -> Void) {
        cancelChild()
        let generation = childGeneration
        retryChild = retry
        childError = nil
        loadingChild = true
        childTask = Task { @MainActor in
            do {
                try await operation()
            } catch {
                guard !Task.isCancelled, childGeneration == generation else { return }
                childError = error.localizedDescription
            }
            guard childGeneration == generation else { return }
            loadingChild = false
            childTask = nil
        }
    }

    private func open(_ folder: RemoteCatalog.ChildCatalog) {
        childRecoveryPlugin = folder.sourceID.flatMap { plugins.plugin(id: $0) }
        runChild(retry: { open(folder) }) {
            let catalog: RemoteCatalog
            if let sourceID = folder.sourceID, let plugin = plugins.plugin(id: sourceID) {
                catalog = try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: folder.url)
            } else {
                catalog = try await CatalogClient.catalog(at: folder.url)
            }
            try Task.checkCancellation()
            browseState.push(catalog)
        }
    }

    private func reopen(_ cat: RemoteCatalog) {
        childRecoveryPlugin = cat.sourceID.flatMap { plugins.plugin(id: $0) }
        runChild(retry: { reopen(cat) }) {
            let catalog: RemoteCatalog
            if let sourceID = cat.sourceID, let plugin = plugins.plugin(id: sourceID) {
                catalog = try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: cat.sourceURL, refresh: true)
            } else {
                catalog = try await CatalogClient.catalog(at: cat.sourceURL)
            }
            try Task.checkCancellation()
            guard let last = browseState.stack.indices.last,
                  browseState.stack[last].sourceURL == cat.sourceURL else { return }
            browseState.stack[last] = catalog
            browseState.revision += 1
        }
    }

    private func back() {
        sessionRecovery.cancel()
        cancelChild(); childError = nil
        if selecting { exitSelection(); return }
        router.escapeBack()
    }

    /// Tap a remote card. Plugins can turn cards into sub-catalogs or stream their page images
    /// directly into the reader; ordinary catalogs keep the existing browser-open behavior.
    private func tapComic(_ comic: RemoteComic) {
        OnlineSearchHistory.shared.record(browseState.searchText)
        if selecting {
            if selectedIDs.contains(comic.id) { selectedIDs.remove(comic.id) }
            else { selectedIDs.insert(comic.id) }
            return
        }

        browseState.lastOpenedID = comic.id
        if PluginComicOpener.openDownloaded(comic, router: router) { return }
        guard let url = comic.pageURL else { return }

        guard let sourceID = comic.sourceID,
              let plugin = plugins.plugin(id: sourceID) else {
            NSWorkspace.shared.open(url)
            return
        }

        if comic.opensCatalog {
            openPluginCatalog(plugin, at: url)
        } else if comic.canRead {
            openPluginComic(plugin, comic: comic)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func openPluginCatalog(_ plugin: SourcePlugin, at url: URL) {
        open(RemoteCatalog.ChildCatalog(name: plugin.name, url: url, sourceID: plugin.id))
    }

    private func openPluginComic(_ plugin: SourcePlugin, comic: RemoteComic) {
        childRecoveryPlugin = plugin
        runChild(retry: { openPluginComic(plugin, comic: comic) }) {
            try await PluginComicOpener.open(comic, router: router)
        }
    }

    /// Open every selected comic's source page in the browser.
    private func openSelected() {
        for url in filteredComics.filter({ selectedIDs.contains($0.id) }).compactMap(\.pageURL) {
            NSWorkspace.shared.open(url)
        }
    }

    private func exitSelection() { selecting = false; selectedIDs = [] }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard !e.modifierFlags.contains(.command), e.keyCode == 53, NSApp.modalWindow == nil
        else { return false }
        back()
        return true
    }
}

// MARK: - Persistent Online state

/// The Online section's state that must outlive `BrowseView` (which `RootView` recreates on every
/// route change). Holding it in a singleton is what lets you leave for the Library and come back to
/// the same search, the same comics, and the same scroll position.
@MainActor
@Observable
final class BrowseState {
    static let shared = BrowseState()
    var selecting = false
    var selectedIDs: Set<String> = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var restoringOrdering = false
    let randomShelf = RandomShelf()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var selectedSourceKey: String? {
        didSet {
            guard selectedSourceKey != oldValue else { return }
            restoringOrdering = true
            defer { restoringOrdering = false }
            let saved = selectedSourceKey.flatMap { defaults.dictionary(forKey: "online.browse." + $0) }
            sortMode = (saved?["sort"] as? String).flatMap(SortMode.init(rawValue:)) ?? .title
            randomShelf.active = saved?["shuffle"] as? Bool ?? true
            mustReadOnly = saved?["mustRead"] as? Bool ?? false
            recentOnly = saved?["recent"] as? Bool ?? false
        }
    }

    private func saveOrdering() {
        guard !restoringOrdering, stack.isEmpty, let selectedSourceKey else { return }
        defaults.set(["sort": sortMode.rawValue, "shuffle": randomShelf.active, "mustRead": mustReadOnly, "recent": recentOnly],
                     forKey: "online.browse." + selectedSourceKey)
    }

    var section: OnlineCatalogSection {
        if recentOnly { return .recentlyAdded }
        if mustReadOnly { return .mustRead }
        return randomShelf.active ? .discover : .all
    }

    func chooseSection(_ section: OnlineCatalogSection) {
        recentOnly = section == .recentlyAdded
        mustReadOnly = section == .mustRead
        randomShelf.active = section == .discover
        saveOrdering()
        resetScroll()
        orderingRevision += 1
    }

    var orderingRevision = 0

    func chooseSort(_ mode: SortMode) {
        sortMode = mode
        disableShuffle()
        resetScroll(); orderingRevision += 1
    }

    func disableShuffle() {
        randomShelf.active = false
        saveOrdering()
    }

    func toggleShuffle() {
        if randomShelf.active { randomShelf.active = false }
        else { randomShelf.reshuffle() }
        saveOrdering(); resetScroll(); orderingRevision += 1
    }

    func reshuffle() {
        randomShelf.reshuffle()
        saveOrdering(); resetScroll(); orderingRevision += 1
    }

    /// Folders drilled into. Empty = the selected catalogue's root.
    var stack: [RemoteCatalog] = []
    var returnToSearch = false
    var returnRoute: AppRouter.Route?
    private var parentViews: [Position] = []
    private var externalBackup: (stack: [RemoteCatalog], parents: [Position], position: Position)?

    private struct Position {
        let source: String?
        let search: String
        let query: String
        let results: [RemoteComic]?
        let token: String
        let start: Int
        let count: Int
        let anchor: String?
        let lastOpened: String?
        let sort: SortMode
        let mustRead: Bool
        let recentOnly: Bool
        let shuffle: Bool
        let revision: Int
    }
    private var position: Position {
        Position(source: selectedSourceKey, search: searchText, query: activeQuery,
                 results: searchResults, token: resultsToken, start: windowStart, count: windowCount,
                 anchor: anchorID, lastOpened: lastOpenedID, sort: sortMode, mustRead: mustReadOnly,
                 recentOnly: recentOnly, shuffle: randomShelf.active, revision: revision)
    }

    /// Find the neighboring issue in the deepest open series that contains the current page.
    /// Plugin catalogs already supply their intended reading order (RCO orders numbered issues
    /// numerically), so keep that order instead of sorting titles again here.
    func adjacentIssue(currentPage: String, offset: Int) -> RemoteComic? {
        let currentURLKey = URL(string: currentPage)?.standardizedFileURL.path ?? currentPage
        for catalog in stack.reversed() {
            let issues = catalog.comics
            guard let index = issues.firstIndex(where: { issue in
                guard let url = issue.pageURL else { return false }
                return url.absoluteString == currentPage || url.standardizedFileURL.path == currentURLKey
            }) else { continue }
            let target = index + offset
            return issues.indices.contains(target) ? issues[target] : nil
        }
        return nil
    }
    private func restore(_ saved: Position) {
        selectedSourceKey = saved.source; searchText = saved.search; activeQuery = saved.query
        searchResults = saved.results; resultsToken = saved.token
        windowStart = saved.start; windowCount = saved.count; anchorID = saved.anchor; lastOpenedID = saved.lastOpened
        sortMode = saved.sort; randomShelf.active = saved.shuffle
        mustReadOnly = saved.mustRead; recentOnly = saved.recentOnly; revision = saved.revision
    }
    func push(_ catalog: RemoteCatalog) {
        parentViews.append(position)
        stack.append(catalog)
        mustReadOnly = false
        clearSearch(); resetScroll(); revision += 1
    }
    func beginExternal(_ catalog: RemoteCatalog, returningTo route: AppRouter.Route) {
        externalBackup = (stack, parentViews, position)
        returnRoute = route
        returnToSearch = false
        stack = [catalog]; parentViews = []
        if let source = catalog.sourceID { selectedSourceKey = "plugin:" + source }
        mustReadOnly = false
        clearSearch(); resetScroll(); revision += 1
    }
    @discardableResult
    func pop() -> AppRouter.Route? {
        guard !stack.isEmpty else { return nil }
        stack.removeLast()
        if stack.isEmpty, let destination = returnRoute {
            if let saved = externalBackup {
                stack = saved.stack; parentViews = saved.parents; restore(saved.position)
            }
            returnRoute = nil; externalBackup = nil
            return destination
        }
        if let saved = parentViews.popLast() { restore(saved) }
        else { clearSearch(); resetScroll(); revision += 1 }
        return nil
    }
    func resetNavigation() {
        stack = []; parentViews = []; externalBackup = nil; returnRoute = nil; returnToSearch = false
        clearSearch(); resetScroll()
    }
    var revision = 0
    var invalidationRevision = 0

    func invalidatePlugin(_ id: String) {
        if let first = stack.firstIndex(where: { $0.sourceID == id }) {
            stack.removeSubrange(first...)
            parentViews = Array(parentViews.prefix(first))
            resetScroll()
        }
        searchResults = nil; resultsToken = ""
        revision += 1
        invalidationRevision += 1
    }

    /// What the user is typing — bound to the field so text appears instantly.
    var searchText = ""
    /// The debounced query actually used for filtering (updated ~250 ms after typing stops).
    var activeQuery = ""
    /// The off-main filter result for `activeQuery`; nil when no search is active.
    var searchResults: [RemoteComic]?
    /// The filter token `searchResults` was computed for, so a re-entry can skip recomputing.
    var resultsToken = ""

    /// When on, only curated "must read" essentials are shown.
    var mustReadOnly = false { didSet { saveOrdering() } }
    var recentOnly = false { didSet { saveOrdering() } }
    /// Sort order for the grid; drives the A–Z jump bar (letters only make sense by title).
    var sortMode: SortMode = .title

    /// The rendered window into the sorted list: [windowStart, windowStart+windowCount).
    var windowStart = 0
    var windowCount = BrowseView.pageSize
    /// The id of the top-visible comic, remembered so the scroll position can be restored.
    var anchorID: String?
    var lastOpenedID: String?

    func clearSearch() {
        searchText = ""; activeQuery = ""; searchResults = nil; resultsToken = ""
    }

    func resetScroll() {
        windowStart = 0; windowCount = BrowseView.pageSize; anchorID = nil; lastOpenedID = nil
    }
}

// MARK: - Cards

/// A sub-catalog folder to drill into.
private struct FolderCard: View {
    let name: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverTile {
                Image(systemName: "folder.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.6))
            }
            Text(TitleCleaner.clean(name)).font(.callout.weight(.semibold)).foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .pointingHandCursor()
        .onTapGesture(perform: action)
    }
}

/// A catalog comic: clicking the cover opens its details and source actions.
private struct ComicCard: View {
    let comic: RemoteComic
    var selecting = false
    var selected = false
    var lastOpened = false
    var isNew = false
    var onTap: () -> Void = {}
    private let downloads = DownloadManager.shared
    @State private var hovering = false
    @State private var showDetail = false

    private var borderColor: Color {
        if selected { return .accentColor }
        if lastOpened { return .white.opacity(0.65) }
        if downloads.hasCompletedDownload(for: CollectionItem(remote: comic)) { return .white.opacity(0.12) }
        return comic.hasMirrors || comic.opensCatalog || comic.canRead ? .white.opacity(0.12) : .red.opacity(0.9)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The shared `CoverTile` drives the 2:3 layout/clip; this card adds its own badges.
            CoverTile(borderColor: borderColor, borderWidth: (selected || lastOpened || !comic.hasMirrors) ? 2 : 1) {
                cover
            }
            .overlay { if selected { Color.accentColor.opacity(0.22).clipShape(RoundedRectangle(cornerRadius: GridStyle.corner)) } }
            .overlay(alignment: .topLeading) {
                if selecting { selectionMark } else if comic.mustRead { mustReadBadge }
            }
            .overlay(alignment: .topTrailing) {
                if isNew {
                    CardCornerBadge(symbol: "sparkles", foreground: .black, background: .mint)
                        .accessibilityLabel("Recently added")
                        .help("Recently added")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !comic.hasMirrors && !comic.opensCatalog && !comic.canRead,
                   !downloads.hasCompletedDownload(for: CollectionItem(remote: comic)) { noMirrorBadge }
            }
            .overlay { if !selecting { DownloadOverlay(item: CollectionItem(remote: comic), hovering: hovering) } }
            .contentShape(Rectangle())
            .pointingHandCursor()
            .onTapGesture {
                if selecting { onTap() }
                else if comic.sourceID == nil,
                        downloads.downloadedURL(for: CollectionItem(remote: comic), libraryComics: LibraryModel.shared.comics) == nil { showDetail = true }
                else { onTap() }
            }
            .popover(isPresented: $showDetail, arrowEdge: .trailing) { detail }

            Text(TitleCleaner.clean(comic.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            if let d = comic.description {
                Text(d).font(.caption).foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2).cardCaptionAlignment()
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
    }

    private var selectionMark: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: GridStyle.badgeSize)).symbolRenderingMode(.palette)
            .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
            .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
            .background(Circle().fill(selected ? .white : .black.opacity(0.25)))
            .padding(GridStyle.badgeInset).shadow(radius: 2)
    }

    private var cover: some View { PluginComicCover(comic: comic) }

    /// Corner badge marking a curated must-read essential.
    private var mustReadBadge: some View {
        CardCornerBadge(symbol: "bookmark.fill", foreground: .black, background: .orange)
            .accessibilityLabel("Must read").help("Must read")
    }

    /// Corner badge marking a comic that has no download links.
    private var noMirrorBadge: some View {
        CardCornerBadge(symbol: "link", background: .red, slashed: true)
            .accessibilityLabel("No download links")
            .help("No download links")
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pageURL = comic.pageURL {
                Button {
                    showDetail = false
                    NSWorkspace.shared.open(pageURL)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(TitleCleaner.clean(comic.title))
                            .font(.headline)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Open source page in browser")
            } else {
                Text(TitleCleaner.clean(comic.title)).font(.headline)
            }
            if comic.mustRead {
                Label("Must read" + (comic.mustReadTitle.map { " · \($0)" } ?? ""),
                      systemImage: "bookmark.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
            if let d = comic.description { Text(d).font(.callout).foregroundStyle(.secondary) }
            if !comic.metadataRows.isEmpty {
                Divider()
                ForEach(comic.metadataRows, id: \.key) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.key).font(.caption.weight(.semibold)).frame(width: 90, alignment: .leading)
                        Text(row.value).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                if let size = comic.size, !size.isEmpty {
                    Label(size, systemImage: "internaldrive")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("from \(comic.sourceName)").font(.caption2).foregroundStyle(.secondary)
            }
            downloadRow
        }
        .padding(16).frame(width: 320)
    }

    /// The single download control (mirrors are tried automatically by the downloader).
    @ViewBuilder private var downloadRow: some View {
        if !comic.hasMirrors {
            Text("No download links.").font(.caption2).foregroundStyle(.secondary)
        } else {
            let item = CollectionItem(remote: comic)
            switch downloads.status(forItem: comic.id) {
            case .downloading(let f):
                HStack(spacing: 8) {
                    if let f {
                        DownloadFractionBar(fraction: f)
                            .frame(maxWidth: .infinity)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Downloading…").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            case .needsBrowser:
                Button { downloads.openInBrowser(item) } label: {
                    Label("Open in Browser", systemImage: "arrow.up.forward.square")
                }.pointingHandCursor()
            case .done:
                Label("Downloaded to library", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            default:
                Button { downloads.download(item) } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }.pointingHandCursor()
            }
        }
    }
}

enum OnlineCatalogSection: String, CaseIterable, Identifiable {
    case discover, recentlyAdded, mustRead, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .discover: "Discover"
        case .recentlyAdded: "Recently Added"
        case .mustRead: "Must Read"
        case .all: "All Comics"
        }
    }
}

enum SortMode: String, CaseIterable {
    case title, yearDesc, yearAsc
    var title: String {
        switch self {
        case .title: "Title A–Z"
        case .yearDesc: "Date: newest first"
        case .yearAsc: "Date: oldest first"
        }
    }
}

/// Observe draft edits independently of the results grid.
private struct BrowseSearchDriver: View {
    let state: BrowseState
    let context: String
    let run: (String, String) async -> Void

    var body: some View {
        let query = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = context + "|" + query
        Color.clear.task(id: token) { await run(query, token) }
    }
}

struct DisplayResult {
    let comics: [RemoteComic]
    let letters: [AZLetter]
}

/// Memoizes `DisplayResult` for a given (filtered comics, sort) input so scrolling/hovering
/// doesn't re-sort the whole catalog on every SwiftUI render. Reference type: safe to update
/// from within a computed property (it isn't SwiftUI state).
@MainActor final class DisplayCache {
    private var key = ""
    private var cached = DisplayResult(comics: [], letters: [])

    private var mirrorSummary: (token: String, count: Int)?

    func missingMirrors(in comics: [RemoteComic], token: String) -> Int {
        if let mirrorSummary, mirrorSummary.token == token { return mirrorSummary.count }
        let count = comics.lazy.filter { !$0.hasMirrors && !$0.opensCatalog && !$0.canRead }.count
        mirrorSummary = (token, count)
        return count
    }

    func compute(base: [RemoteComic], sort: SortMode, token: String, mustReadOnly: Bool = false) -> DisplayResult {
        let k = "\(token)|\(sort.rawValue)|\(base.count)"
        if k == key { return cached }

        cached = Self.build(base: mustReadOnly ? base.filter(\.mustRead) : base, sort: sort)
        key = k
        return cached
    }

    /// Populate the same cache used by letter jumps without delaying the random landing grid.
    func prepare(base: [RemoteComic], sort: SortMode, token: String) async -> DisplayResult {
        let k = "\(token)|\(sort.rawValue)|\(base.count)"
        if k == key { return cached }
        let result = await Task.detached(priority: .userInitiated) { Self.build(base: base, sort: sort) }.value
        guard !Task.isCancelled else { return result }
        cached = result
        key = k
        return result
    }

    nonisolated private static func build(base: [RemoteComic], sort: SortMode) -> DisplayResult {
        let sorted: [RemoteComic]
        switch sort {
        case .title:
            sorted = base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .yearDesc, .yearAsc:
            // Parse once per issue, never from the O(n log n) comparison callback.
            sorted = base.map { (comic: $0, date: CatalogIssueDate.key(for: $0)) }.sorted { a, b in
                switch (a.date, b.date) {
                case let (left?, right?) where left != right:
                    // Keep issues with only a known year after precisely dated issues in that year.
                    if left / 10000 == right / 10000, (left % 10000 == 0 || right % 10000 == 0) {
                        return left % 10000 != 0
                    }
                    return sort == .yearDesc ? left > right : left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    let order = a.comic.title.localizedStandardCompare(b.comic.title)
                    return order == .orderedSame ? a.comic.id < b.comic.id : order == .orderedAscending
                }
            }.map(\.comic)
        }

        // A–Z index from the shared builder (only meaningful for title sort).
        let letters = sort == .title
            ? AZLetter.index(sorted, id: \.id, title: \.title) : []

        return DisplayResult(comics: sorted, letters: letters)
    }

}

/// Publication date fallback for catalogs whose issue dates are carried in filenames.
/// Upload/archive identifiers are deliberately excluded: they may describe an entire collection.
enum CatalogIssueDate {
    private static let numeric = try! NSRegularExpression(pattern: #"(?<![0-9])((?:19|20)[0-9]{2})(?:[-_./](0?[1-9]|1[0-2])(?=$|[^0-9])(?:[-_./](0?[1-9]|[12][0-9]|3[01])(?=$|[^0-9]))?)?(?![0-9])"#)
    private static let parenthesizedYear = try! NSRegularExpression(pattern: #"[\[(]((?:19|20)[0-9]{2})[\])]"#)
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let named = try! NSRegularExpression(pattern: #"(?i)\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)[ ._-]+((?:19|20)[0-9]{2})\b"#)
    private static let reverseNamed = try! NSRegularExpression(pattern: #"(?i)(?<![0-9])((?:19|20)[0-9]{2})[ ._-]+(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b"#)

    static func key(for comic: RemoteComic) -> Int? {
        let metadata = Dictionary(comic.metadata.map { ($0.key.lowercased().filter { $0.isLetter }, $0.value) }, uniquingKeysWith: { first, _ in first })
        for field in ["publicationdate", "releasedate", "datepublished", "issued", "date"] {
            if let value = metadata[field], let date = parse(value) { return date }
        }
        if let year = metadata["year"].flatMap(Int.init), (1900...2099).contains(year) {
            let month = metadata["month"].flatMap { Int($0) ?? monthNumber($0) } ?? 0
            return year * 10000 + ((1...12).contains(month) ? month * 100 : 0)
        }
        let titleDate = parse(comic.title)
        let fileDate = metadata["filename"].flatMap { filename in
            parse((filename as NSString).lastPathComponent) ?? parse(filename)
        }
        if let titleDate, titleDate % 10000 != 0 { return titleDate }
        return fileDate ?? titleDate
    }

    private static func monthNumber(_ text: String) -> Int? {
        months.firstIndex(of: String(text.lowercased().prefix(3))).map { $0 + 1 }
    }

    private static func parse(_ text: String) -> Int? {
        let string = text as NSString
        let range = NSRange(location: 0, length: string.length)
        for (regex, yearGroup, monthGroup) in [(named, 2, 1), (reverseNamed, 1, 2)] {
            if let match = regex.firstMatch(in: text, range: range),
               let year = Int(string.substring(with: match.range(at: yearGroup))),
               let month = monthNumber(string.substring(with: match.range(at: monthGroup))) {
                return year * 10000 + month * 100
            }
        }
        let numericMatches = numeric.matches(in: text, range: range)
        // Prefer an explicit year-month over unrelated standalone numbers in a book title.
        let dated = numericMatches.first { $0.range(at: 2).location != NSNotFound }
        if dated == nil, let match = parenthesizedYear.firstMatch(in: text, range: range),
           let year = Int(string.substring(with: match.range(at: 1))) { return year * 10000 }
        guard let match = dated ?? numericMatches.first,
              let year = Int(string.substring(with: match.range(at: 1))) else { return nil }
        func component(_ group: Int) -> Int {
            let range = match.range(at: group)
            return range.location == NSNotFound ? 0 : Int(string.substring(with: range)) ?? 0
        }
        return year * 10000 + component(2) * 100 + component(3)
    }
}

/// Shows the web-style pointing-hand cursor while the pointer is over a clickable element,
/// and restores the arrow on exit. Uses `set()` (not push/pop) to avoid a stuck cursor when
/// lazy cells are destroyed mid-hover.
struct PointingHandCursor: ViewModifier {
    func body(content: Content) -> some View {
        // onContinuousHover re-asserts the cursor on every move, so it persists while the pointer
        // is over the element (a one-shot onHover + set() gets reset to the arrow on mouse-move).
        content.onContinuousHover { phase in
            switch phase {
            case .active: NSCursor.pointingHand.set()
            case .ended: NSCursor.arrow.set()
            }
        }
    }
}

extension View {
    /// Show the pointing-hand cursor on hover (for clickable elements).
    func pointingHandCursor() -> some View { modifier(PointingHandCursor()) }
}
