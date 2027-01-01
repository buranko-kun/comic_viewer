import SwiftUI
import AppKit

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
        guard selectedSourceKey == "plugin:" + id || stack.contains(where: { $0.sourceID == id }) else { return }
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
