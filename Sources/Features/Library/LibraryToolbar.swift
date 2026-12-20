import SwiftUI

struct LibrarySearchField: View {
    @Environment(AppRouter.self) private var router
    var body: some View {
        @Bindable var router = router
        NavigationSearchField(prompt: "Search library", text: $router.localQuery) {
            router.showLocalRoot()
        }
    }
}

struct LibraryToolbar: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(CollectionStore.self) private var collectionsStore
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0
    private var fileActions: LibraryFileActions { LibraryFileActions(library: library) }
    let localOnly: Bool
    let dialogs: LibraryDialogState
    @Binding var organizing: Bool
    @Binding var gridSelection: LibraryGridSelection
    @Binding var presentation: String
    @Binding var localSort: LocalLibrarySort
    @Binding var localFilter: LocalLibraryFilter
    let localResultSet: LocalLibraryResultSet?
    let localResultRequest: LocalLibraryResultRequest
    var folderCounts: (groups: Int, issues: Int)? = nil

    var body: some View {
        if let counts = folderCounts {
            folderToolbar(subs: counts.groups, issues: counts.issues)
        } else if localOnly {
            localToolbar
        } else {
            homeToolbar
        }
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

    private var homeToolbar: some View {
        SectionToolbar {
            HStack { NavigationHistoryButtons(); Text("Home").font(.headline) }
        } search: { LibrarySearchField() } actions: {
            HStack(spacing: 14) {
                CoverSizeMenu(width: $coverWidth)
                Button { dialogs.customizingHome = true } label: { Image(systemName: "slider.horizontal.3") }
                    .help("Customize Home")
                if library.isScanning { ProgressView().controlSize(.small) }
                Button { library.rescan() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh library").pointingHandCursor()
            }
        }
    }

    /// Toolbar for the explicit Local destination.
    private var localToolbar: some View {
        SectionToolbar {
            HStack { NavigationHistoryButtons(); SectionHeading(title: "Library", detail: localCountLabel) }
        } search: { LibrarySearchField() } actions: {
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
                    Button("New Collection…") { dialogs.showBatchCollectionSheet = true }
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
    private func folderToolbar(subs: Int, issues: Int) -> some View {
        let dir = router.currentDir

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
        } search: { LibrarySearchField() } actions: {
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
}
