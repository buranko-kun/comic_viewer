import SwiftUI
import AppKit

/// The Online section: switches between configured catalog sources in one browsable view —
/// covers, titles, descriptions, metadata, and mirror downloads — and lets you drill into a
/// source's sub-catalogs (folders). Downloads land in the local library. Styled to match the
/// library (black bars, white text, red accents). Keeps its own folder back stack; the visible
/// back control pops it, then returns to the library.
struct BrowseView: View {
    @Environment(AppRouter.self) private var router
    private var sources: CatalogSourceStore { aggregator.sourceStore }
    private var plugins: SourcePluginStore { aggregator.pluginStore }
    @Environment(CatalogAggregator.self) private var aggregator

    /// Persistent Online state (search, drilled folders, sort/filter, scroll window + anchor). Lives
    /// in a singleton so leaving Online for the Library and coming back restores where you were —
    /// same search, same comics, same scroll position. `RootView` recreates this view on every route
    /// change, so anything that must survive that can't be plain `@State`.
    @State private var browseState = BrowseState.shared
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0
    @State private var previousTop: Int?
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
    @Environment(DownloadManager.self) private var downloadManager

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
    private func countSummary(_ filteredComics: [RemoteComic]) -> String {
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
    private func display(base: [RemoteComic]) -> DisplayResult {
        if !browseState.activeQuery.isEmpty {
            // Search results arrive pre-ranked by relevance (see runSearchFilter); keep that order
            // and drop the A–Z rail, which only makes sense for an alphabetical list.
            return DisplayResult(comics: browseState.searchResults ?? [], letters: [])
        }
        if shuffling {
            return DisplayResult(comics: base, letters: randomLettersToken == displayToken ? randomLetters : [])
        }
        return displayCache.compute(base: base, sort: browseState.sortMode, token: displayToken, mustReadOnly: browseState.mustReadOnly)
    }


    var body: some View {
        @Bindable var browseState = browseState
        let base = levelComics
        let result = display(base: base)
        return ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar(base: base, result: result).zIndex(2)
                if browseState.stack.isEmpty { catalogSections }
                Divider().overlay(.white.opacity(0.12))
                content(base: base, result: result)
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
            let sort = browseState.sortMode
            let letters = await DisplayCache.shuffleLetters(base: base, sort: sort)
            guard !Task.isCancelled else { return }
            randomLetters = letters
            randomLettersToken = token
        }
        .sheet(item: $recoveryPlugin, onDismiss: { sessionRecovery.browserClosed() }) {
            SourcePluginSessionSheet(plugin: $0)
        }
        .sheet(item: $choosingCover) { RemoteCoverPickerSheet(item: $0) }
        .sheet(item: $pendingNewCollectionItem) { NewCollectionSheet(item: $0) }
        .task {
            await downloadManager.refreshCompletedDownloads()
            await downloadManager.offlineStore.refreshAvailability()
        }
        .onAppear {
            if browseState.selectedSourceKey == nil { browseState.selectedSourceKey = selectedCatalog?.id }
            else if browseState.selectedSourceKey != selectedCatalog?.id { selectCatalog(selectedCatalog?.id) }
            keyMonitor.start(key: handleKey)
        }
        .task(id: selectedCatalog?.id) {
            if let id = selectedCatalog?.id { await aggregator.loadSelected(id) }
        }
        .onDisappear {
            keyMonitor.stop(); cancelChild(); sessionRecovery.cancel()
            previousTop = nil
            Task { await RemoteImageCache.shared.setPrefetchTarget([], maxPixel: 320) }
        }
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

    @ViewBuilder private func content(base: [RemoteComic], result: DisplayResult) -> some View {
        if sources.sources.isEmpty && plugins.enabledPlugins.isEmpty {
            emptyNoSources
        } else if loadingChild {
            centered {
                VStack { ProgressView().controlSize(.large); Button("Cancel") { cancelChild() } }
            }
        } else if browseState.stack.isEmpty && selectedCatalog.map({ aggregator.isLoadingSource($0.id) }) == true && base.isEmpty && levelFolders.isEmpty {
            centered { ProgressView().controlSize(.large) }
        } else if let childError {
            errorView(childError) { self.childError = nil; retryChild?() }
        } else {
            grid(base: base, result: result)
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

    private func grid(base: [RemoteComic], result d: DisplayResult) -> some View {
        @Bindable var bs = browseState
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
                guard items.indices.contains(idx), previousTop != idx else { return }
                if !shuffling { browseState.anchorID = items[idx].id }
                let ahead = CoverLookahead.targets(visible: idx...idx, previous: previousTop,
                                                    count: items.count, limit: 40)
                previousTop = idx
                let requests = ahead.compactMap { items[$0].coverRequest }
                Task { await RemoteImageCache.shared.setPrefetchTarget(requests, maxPixel: 320) }
            },
            onReset: { previousTop = nil; browseState.anchorID = nil },
            shuffleActive: shuffling,
            onShuffle: canShuffle
                ? { browseState.toggleShuffle() } : nil,
            onReshuffle: canShuffle ? { browseState.reshuffle() } : nil,
            onBeforeLetterJump: { browseState.disableShuffle() },
            header: {
                if browseState.stack.isEmpty, let selectedCatalog,
                   aggregator.isLoadingSource(selectedCatalog.id), !base.isEmpty,
                   aggregator.startupShelves[selectedCatalog.id] == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading more comics… \(base.count) loaded")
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
                        if let entry = downloadManager.offlineStore.displayEntry(for: comic) {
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

    private func topBar(base: [RemoteComic], result: DisplayResult) -> some View {
        @Bindable var browseState = browseState
        return SectionToolbar {
            HStack(spacing: 10) {
                if !browseState.stack.isEmpty {
                    Button { back() } label: { Image(systemName: "chevron.left") }.help("Back to previous catalog")
                }
                SectionHeading(
                    title: browseState.stack.isEmpty ? "Online" : levelTitle,
                    detail: countSummary(result.comics)
                )
            }
        } search: {
            NavigationSearchField(prompt: selectedCatalog.map { "Search " + $0.name } ?? "Search this catalog", text: $browseState.searchText, onlineSuggestions: true, suggestionComics: base, suggestionRevision: catalogRevision)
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
        for url in display(base: levelComics).comics.filter({ selectedIDs.contains($0.id) }).compactMap(\.pageURL) {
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
