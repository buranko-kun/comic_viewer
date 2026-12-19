import SwiftUI
import AppKit
import Observation

/// Shared state for the app-wide Online search field. Keeping the query here lets Home and
/// the results screen hand off the same text without coupling the two views.
@MainActor
@Observable
final class OnlineSearchState {
    static let shared = OnlineSearchState()
    var query = ""
    var results: [RemoteComic] = []
    var resultsToken = ""
    var resultsQuery = ""
    var windowStart = 0
    var windowCount = 400
    var anchorID: String?
    var lastOpenedID: String?
    var selectedSourceKey: String? = nil
}

/// Unified search across every loaded online catalog.
/// The search remains indexed and local after the configured sources have loaded.
struct OnlineSearchView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppRouter.self) private var router
    @Environment(LibraryModel.self) private var library
    @State private var searchState = OnlineSearchState.shared
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0
    @Environment(CatalogAggregator.self) private var aggregator

    private var allResults: [RemoteComic] {
        get { searchState.results }
        nonmutating set { searchState.results = newValue }
    }
    private var sourceNames: [String] {
        Array(Set(aggregator.comics.map(\.sourceName))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    private var results: [RemoteComic] {
        if searchState.selectedSourceKey == "__library__" { return [] }
        guard let selected = searchState.selectedSourceKey else { return allResults }
        let scoped = allResults.filter { $0.sourceName == selected }
        return hideInLibrary && libraryIdentityRevision == library.contentRevision
            ? scoped.filter { !isInLibrary($0) } : scoped
    }
    private var displayedResults: [RemoteComic] {
        guard hideInLibrary, searchState.selectedSourceKey == nil,
              libraryIdentityRevision == library.contentRevision else { return results }
        return results.filter { !isInLibrary($0) }
    }
    @State private var libraryIdentityKeys: Set<String> = []
    @State private var libraryIdentityRevision = -1
    @State private var hideInLibrary = false
    @State private var localResults: [Comic] = []
    @State private var localResultsToken = ""
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var openTask: Task<Void, Never>?
    @State private var opening = false
    @State private var openError: String?
    @State private var retryItem: RemoteComic?

    var body: some View {
        @Bindable var state = searchState
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.zIndex(2)
                Divider().overlay(.white.opacity(0.12))
                if let openError {
                    HStack {
                        Text(openError).font(.caption)
                        Button("Retry") { if let item = retryItem { open(item) } }
                        Button("Dismiss") { self.openError = nil }
                    }.padding()
                }
                if opening {
                    HStack { ProgressView(); Text("Opening source…"); Button("Cancel") { openTask?.cancel(); opening = false } }
                        .padding()
                }
                content
            }
        }
        .tint(.white)
        .task {
            await downloads.refreshCompletedDownloads()
            await downloads.offlineStore.refreshAvailability()
        }
        .task(id: library.contentRevision) {
            let revision = library.contentRevision
            let comics = library.comics
            let keys = await Task.detached(priority: .utility) {
                LocalComicSearch.identityKeys(in: comics)
            }.value
            guard !Task.isCancelled, revision == library.contentRevision else { return }
            libraryIdentityKeys = keys
            libraryIdentityRevision = revision
            runSearch()
        }
        .onAppear { runSearch() }
        .task { if !aggregator.loadedOnce { await aggregator.loadRoots() } }
        .onReceive(NotificationCenter.default.publisher(for: .refreshCurrentSection)) { _ in
            Task { await aggregator.loadRoots(refresh: true) }
        }
        .onDisappear { searchTask?.cancel(); openTask?.cancel() }
        .onChange(of: state.query) { _, _ in runSearch() }
        .onChange(of: state.selectedSourceKey) { _, _ in runSearch() }
        .onChange(of: aggregator.revision) { _, _ in runSearch() }
    }

    private var topBar: some View {
        @Bindable var state = searchState
        return SectionToolbar {
            HStack(spacing: 10) {
                Button { router.escapeBack() } label: { Image(systemName: "chevron.left") }
                    .help("Back to Online").pointingHandCursor()
                SectionHeading(title: "Search", detail: searchState.selectedSourceKey == "__library__" ? "\(localResults.count) books" : "\(displayedResults.count) results")
            }
        } search: {
            NavigationSearchField(prompt: "Search all loaded catalogs", text: $state.query, onlineSuggestions: true, suggestionComics: aggregator.comics, suggestionRevision: String(aggregator.revision))
        } actions: {
            HStack(spacing: 10) {
                CoverSizeMenu(width: $coverWidth)
                NavigationHistoryButtons()
                Picker("Source", selection: $state.selectedSourceKey) {
                    Text("All sources").tag(String?.none)
                    ForEach(sourceNames, id: \.self) { name in Text(name).tag(Optional(name)) }
                    Text("My Library").tag(Optional("__library__"))
                }.frame(maxWidth: 170).help("Search online catalogs or your local library")
                if state.selectedSourceKey != "__library__" {
                    Menu {
                        Toggle("Hide books already in My Library", isOn: $hideInLibrary)
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .help("Filter results already in your library")
                }
                Button { NotificationCenter.default.post(name: .refreshCurrentSection, object: nil) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh (⌘R)")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if searchState.query.trimmingCharacters(in: .whitespaces).isEmpty {
            centered {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 44)).foregroundStyle(.white.opacity(0.35))
                    Text("Search your online catalogs")
                        .font(.title3.bold()).foregroundStyle(.white)
                    Text("Searches entries currently loaded from your sources.")
                        .font(.callout).foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                .padding(40)
            }
        } else if searchState.selectedSourceKey == "__library__" {
            if localResults.isEmpty {
                centered { Text("No matches in your library").font(.title3.bold()).foregroundStyle(.white.opacity(0.55)) }
            } else { localGrid }
        } else if searching && displayedResults.isEmpty && searchState.selectedSourceKey != "__library__" {
            centered { ProgressView().controlSize(.large) }
        } else if displayedResults.isEmpty {
            centered {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 38)).foregroundStyle(.white.opacity(0.3))
                    Text("No matches").font(.title3.bold())
                    Text("Try a title, series name, or character.")
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        } else {
            grid
        }
    }

    private var localGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 205))], spacing: 20) {
                ForEach(localResults) { comic in
                    Button { router.openComic(comic, origin: .local) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverTile { CollectionCover(item: CollectionItem(library: comic)) }
                            Text(comic.title).font(.callout.weight(.medium)).lineLimit(2).cardCaptionAlignment()
                        }
                    }.buttonStyle(.plain).pointingHandCursor().help("Open \(comic.title)")
                }
            }.padding(22)
        }
    }

    private var grid: some View {
        @Bindable var state = searchState
        return WindowedCoverGrid(items: displayedResults, letters: [], windowStart: $state.windowStart,
            windowCount: $state.windowCount, resetKey: "search:\(state.resultsQuery)|\(state.selectedSourceKey ?? "all")|\(hideInLibrary)", showRail: false,
            restoreID: state.anchorID, onActiveIndex: { index in
                if displayedResults.indices.contains(index) { state.anchorID = displayedResults[index].id }
            }, onReset: { state.anchorID = nil }, header: { EmptyView() }, leading: { EmptyView() }) { item in
                UnifiedSearchCard(item: item, lastOpened: state.lastOpenedID == item.id) { open(item) }
            }
    }

    private func isInLibrary(_ comic: RemoteComic) -> Bool {
        if libraryIdentityKeys.contains("title:" + LocalComicSearch.titleKey(comic.title)) { return true }
        return LocalComicSearch.issueIdentity(title: comic.title, series: comic.series).map(libraryIdentityKeys.contains) ?? false
    }

    private func open(_ item: RemoteComic) {
        searchState.lastOpenedID = item.id
        OnlineSearchHistory.shared.record(searchState.query)
        openTask?.cancel()
        retryItem = item
        openError = nil
        opening = true
        openTask = Task { @MainActor in
            do {
                try await PluginComicOpener.open(item, router: router, origin: .onlineSearch)
            } catch {
                guard !Task.isCancelled else { return }
                openError = error.localizedDescription
            }
            if !Task.isCancelled { opening = false }
        }
    }

    private func runSearch() {
        searchTask?.cancel()
        let q = searchState.query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            allResults = []; searchState.resultsToken = ""
            localResults = []
            localResultsToken = ""
            searching = false
            return
        }

        let libraryRevision = library.contentRevision
        let localToken = q + "|" + String(libraryRevision)
        let needsLocalSearch = localResultsToken != localToken
        let catalogRevision = aggregator.revision
        let catalogToken = q + "|" + String(catalogRevision)
        let needsCatalogSearch = searchState.resultsToken != catalogToken
        if !needsLocalSearch && (!needsCatalogSearch || searchState.selectedSourceKey == "__library__") {
            searching = false
            return
        }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            if Task.isCancelled { return }

            if needsLocalSearch {
                let localSnapshot = library.comics
                let localMatches = await Task.detached(priority: .userInitiated) {
                    LocalComicSearch.results(in: localSnapshot, query: q)
                }.value
                guard !Task.isCancelled,
                      q == searchState.query.trimmingCharacters(in: .whitespaces),
                      libraryRevision == library.contentRevision else { return }
                localResults = localMatches
                localResultsToken = localToken
            }
            if searchState.selectedSourceKey == "__library__" {
                searching = false
                return
            }
            guard needsCatalogSearch else { searching = false; return }

            let catalogItems = aggregator.comics
            let revision = catalogRevision
            let ranked: [RemoteComic]
            do {
                ranked = try await CatalogSearchCache.shared.search(comics: catalogItems, scope: "unified",
                    revision: String(revision), query: q, mode: .unified)
            } catch {
                if !Task.isCancelled,
                   q == searchState.query.trimmingCharacters(in: .whitespaces),
                   revision == aggregator.revision { searching = false }
                return
            }
            guard revision == aggregator.revision else { return }
            if Task.isCancelled { return }
            guard q == searchState.query.trimmingCharacters(in: .whitespaces) else { return }
            if searchState.resultsQuery != q {
                searchState.windowStart = 0; searchState.windowCount = 400; searchState.anchorID = nil; searchState.lastOpenedID = nil
                searchState.resultsQuery = q
            }
            allResults = ranked
            searchState.resultsToken = catalogToken
            searching = false
        }
    }

    private func centered<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum LocalComicSearch {
    private static let issueNumberRegex = try! NSRegularExpression(
        pattern: "#\\s*0*(\\d{1,4})\\b|\\b(?:issue|no\\.?|number)\\s*0*(\\d{1,4})\\b",
        options: [.caseInsensitive]
    )

    static func results(in comics: [Comic], query: String) -> [Comic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let normalized = SeriesIdentity.key(term)
        return comics.filter { comic in
            guard !comic.isRemote else { return false }
            return [comic.title, comic.series, comic.tooltip ?? ""].contains { field in
                field.localizedCaseInsensitiveContains(term)
                    || (!normalized.isEmpty && SeriesIdentity.key(field).contains(normalized))
            }
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func identityKeys(in comics: [Comic]) -> Set<String> {
        var keys = Set<String>()
        for comic in comics where !comic.isRemote {
            keys.insert("title:" + titleKey(comic.title))
            if let issue = issueIdentity(title: comic.title, series: comic.series) { keys.insert(issue) }
        }
        return keys
    }

    static func titleKey(_ title: String) -> String {
        TitleCleaner.clean(title).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    static func issueIdentity(title: String, series: String?) -> String? {
        let nsTitle = title as NSString
        let fullRange = NSRange(location: 0, length: nsTitle.length)
        guard let match = issueNumberRegex.firstMatch(in: title, range: fullRange) else { return nil }
        let numberRange = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
        guard numberRange.location != NSNotFound, let number = Int(nsTitle.substring(with: numberRange)) else { return nil }
        let inferred = series ?? nsTitle.substring(to: match.range.location)
        let seriesKey = titleKey(inferred)
        guard !seriesKey.isEmpty else { return nil }
        return "issue:\(seriesKey)#\(number)"
    }
}

/// A result card that makes the available action visible on the cover:
/// a book badge means the source plugin can stream the comic; the download control marks
/// catalog entries that have a direct downloadable file.
private struct UnifiedSearchCard: View {
    let item: RemoteComic
    var lastOpened = false
    let onTap: () -> Void
    @State private var hovering = false

    private var dragValue: String {
        CollectionItem(remote: item).dragValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverTile(borderColor: lastOpened ? .white.opacity(0.65) : GridStyle.hairline, borderWidth: lastOpened ? 2 : 1) {
                PluginComicCover(comic: item)
            }
            .overlay(alignment: .topLeading) {
                if item.mustRead {
                    CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.canRead {
                    CardCornerBadge(symbol: "book.fill")
                        .help("Read online")
                }
            }
            .overlay {
                DownloadOverlay(item: CollectionItem(remote: item), hovering: hovering)
            }
            .contentShape(Rectangle())
            .pointingHandCursor()
            .onTapGesture(perform: onTap)

            VStack(alignment: .leading, spacing: 3) {
                Text(TitleCleaner.clean(item.title))
                    .font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2).cardCaptionAlignment()
                Text(item.sourceName)
                    .font(.caption2).foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1).cardCaptionAlignment()
            }
        }
        .draggable(dragValue)
        .brightness(hovering ? 0.08 : 0)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
    }
}
