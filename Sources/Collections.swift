import SwiftUI
import AppKit
import CoreGraphics

// MARK: - Add-to-collection menu (used in .contextMenu on cards)

/// A submenu listing collections (with a check for membership) plus "New Collection…". Toggling
/// adds/removes the item; "New Collection…" sets `pendingNew` so the host view can prompt a name.
struct AddToCollectionMenu: View {
    let item: CollectionItem
    @Binding var pendingNew: CollectionItem?
    private let store = CollectionStore.shared

    var body: some View {
        Menu("Add to Collection") {
            ForEach(store.collections.filter { $0.readingOrder == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { col in
                Button {
                    store.toggle(item, in: col.id)
                } label: {
                    if store.contains(item, in: col.id) {
                        Label(col.name, systemImage: "checkmark")
                    } else {
                        Text(col.name)
                    }
                }
            }
            if !store.collections.isEmpty { Divider() }
            Button("New Collection…") { pendingNew = item }
        }
    }
}

struct AddToReadingListMenu: View {
    let entry: ReadingListEntry
    private let store = CollectionStore.shared
    var body: some View {
        if store.collections.contains(where: { $0.readingOrder != nil }) {
            Menu("Add to Reading List") {
                ForEach(store.collections.filter { $0.readingOrder != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { list in
                    Button(list.name) {
                        var entries = list.readingOrder ?? []
                        var copy = entry
                        copy.id = UUID().uuidString
                        entries.append(copy)
                        store.setReadingOrder(entries, in: list.id)
                    }
                }
            }
        }
    }
}

/// Sheet to name a new collection; if `item` is set, it's added to the new collection.
struct NewCollectionSheet: View {
    let item: CollectionItem?
    var additionalItems: [CollectionItem] = []
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saveError: String?
    private let store = CollectionStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    let items = ([item].compactMap { $0 } + additionalItems)
                    let id = store.create(name: name, items: items)
                    guard !id.isEmpty else { saveError = store.persistenceError; return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t create collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

/// Sheet to rename an existing collection.
struct RenameCollectionSheet: View {
    let collection: Collection
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saveError: String?
    private let store = CollectionStore.shared

    init(collection: Collection) {
        self.collection = collection
        _name = State(initialValue: collection.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    do { try store.rename(collection.id, to: name); dismiss() }
                    catch { saveError = error.localizedDescription }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t save collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

// MARK: - Cover

// MARK: - Reading lists

// MARK: - Collections screen

/// Browse and manage collections. Top level lists the collections; tapping one shows its items.
struct CollectionsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.undoManager) private var undoManager
    private let store = CollectionStore.shared
    @State private var savedRules = SavedSmartCollectionStore.shared
    @State private var keyMonitor = KeyMonitor()

    private var searchText: String {
        get { router.collectionQuery }
        nonmutating set { router.collectionQuery = newValue }
    }
    @State private var showNew = false
    @State private var organizing = false
    @State private var showNewReadingList = false
    @State private var showNewSmartRule = false
    @State private var editingSmartRule: SavedSmartCollection?
    @State private var renaming: Collection?
    @State private var choosingItemCover: CollectionItem?
    @State private var choosingCover: Collection?
    @State private var pendingDelete: Collection?
    @State private var openTask: Task<Void, Never>?
    @State private var opening = false
    @State private var openError: String?
    @State private var failedItem: CollectionItem?
    @State private var recoveryPlugin: SourcePlugin?
    @State private var sessionRecovery = SourceSessionRecovery()
    @AppStorage("collections.displayMode") private var displayModeRawValue = CollectionDisplayMode.grid.rawValue
    @AppStorage("collections.order") private var collectionOrderRawValue = CollectionOrder.titleAscending.rawValue
    @AppStorage("collections.itemOrder") private var itemOrderRawValue = CollectionItemOrder.added.rawValue
    @AppStorage("grid.coverWidth") private var coverWidth = 200.0

    private var displayMode: CollectionDisplayMode {
        CollectionDisplayMode(rawValue: displayModeRawValue) ?? .grid
    }

    private var collectionOrder: CollectionOrder {
        CollectionOrder(rawValue: collectionOrderRawValue) ?? .titleAscending
    }

    private var itemOrder: CollectionItemOrder {
        CollectionItemOrder(rawValue: itemOrderRawValue) ?? .added
    }

    private var openErrorTitle: String {
        if SourceErrorPresentation(openError ?? "").statusCode == 403 { return "Error 403" }
        return "Couldn’t open comic"
    }

    private var orderedCollections: [Collection] {
        CollectionSortSupport.ordered(store.collections, by: collectionOrder)
    }

    private func orderedItems(_ items: [CollectionItem]) -> [CollectionItem] {
        switch itemOrder {
        case .added: return items
        case .titleAscending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleDescending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .downloadedFirst:
            return items.sorted { ($0.kind == .library) == ($1.kind == .library)
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.kind == .library }
        case .recentlyRead:
            return items.sorted { readDate(for: $0) > readDate(for: $1) }
        case .mostProgress:
            return items.sorted { progress(for: $0) > progress(for: $1) }
        }
    }

    private func readDate(for item: CollectionItem) -> Date {
        guard let path = item.path else { return .distantPast }
        return CentralStore.lastReadDate(forKey: CentralStore.key(for: URL(fileURLWithPath: path))) ?? .distantPast
    }

    private func progress(for item: CollectionItem) -> Double {
        guard let path = item.path,
              let state = CentralStore.loadState(forKey: CentralStore.key(for: URL(fileURLWithPath: path))),
              let index = state.lastIndex, let count = state.pageCount, count > 0 else { return 0 }
        return Double(index + 1) / Double(count)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if opening {
                    HStack { ProgressView(); Text("Opening source…"); Button("Cancel") { openTask?.cancel(); opening = false } }
                        .padding(12)
                }
                Divider().overlay(.white.opacity(0.12))
                content
                    .dropDestination(for: String.self) { values, _ in
                        let items = values.compactMap(CollectionItem.fromDrag)
                        guard !items.isEmpty else { return false }
                        if let current, current.readingOrder == nil {
                            guard store.add(items, to: current.id) else { return false }
                        } else if current == nil, let name = OrganizationPrompt.name(title: "New Collection") {
                            let id = store.create(name: name, items: items)
                            guard !id.isEmpty else { return false }
                            router.selectedCollection = id
                        } else { return false }
                        return true
                    }
            }
        }
        .tint(.white)
        .sheet(isPresented: $showNew) { NewCollectionSheet(item: nil) }
        .sheet(isPresented: $showNewReadingList) { NewReadingListSheet() }
        .sheet(isPresented: $showNewSmartRule) {
            SmartCollectionRuleSheet { savedRules.save($0) }
        }
        .sheet(item: $editingSmartRule) { rule in
            SmartCollectionRuleSheet(existing: rule) { savedRules.save($0) }
        }
        .alert(openErrorTitle, isPresented: Binding(get: {
            openError != nil
        }, set: {
            if !$0 { openError = nil; failedItem = nil }
        })) {
            if SourceErrorPresentation(openError ?? "").statusCode == 403,
               let item = failedItem,
               let pluginID = item.openingPluginID(in: SourcePluginStore.shared.plugins),
               let plugin = SourcePluginStore.shared.plugin(id: pluginID) {
                Button("Open source browser") { recover(plugin, retrying: item) }
            }
            Button("OK", role: .cancel) { openError = nil; failedItem = nil }
        } message: { Text(openError ?? "") }
        .sheet(item: $recoveryPlugin, onDismiss: { sessionRecovery.browserClosed() }) {
            SourcePluginSessionSheet(plugin: $0)
        }
        .sheet(item: $choosingItemCover) { RemoteCoverPickerSheet(item: $0) }
        .sheet(item: $renaming) { RenameCollectionSheet(collection: $0) }
        .sheet(item: $choosingCover) { collection in
            CoverPickerSheet(title: collection.name, candidates: CoverPickerCandidate.items(in: collection)) {
                try store.setCustomCover($0, in: collection.id)
            }
        }
        .confirmationDialog("Delete collection?", isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { col in
            Button("Delete “\(col.name)”", role: .destructive) {
                store.delete(col.id)
                if store.persistenceError == nil { pendingDelete = nil }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { col in
            Text("This removes the “\(col.name)” collection (\(col.items.count) item\(col.items.count == 1 ? "" : "s")). "
                 + "The comics themselves are not deleted.")
        }
        .onAppear {
            keyMonitor.start(key: handleKey)
        }
        .onDisappear { keyMonitor.stop(); openTask?.cancel(); sessionRecovery.cancel() }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard !e.modifierFlags.contains(.command), e.keyCode == 53, NSApp.modalWindow == nil
        else { return false }
        router.escapeBack()
        return true
    }

    // MARK: Top bar

    private var current: Collection? { router.selectedCollection.flatMap { store.collection($0) } }
    private var selectedSavedRule: SavedSmartCollection? {
        guard let key = router.selectedSmartCollection, key.hasPrefix("rule:") else { return nil }
        return savedRules.collection(String(key.dropFirst(5)))
    }

    private var topBarTitle: String {
        if let selectedSavedRule { return selectedSavedRule.name }
        if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) { return kind.title }
        if let current { return current.name }
        return "Collections"
    }

    private var topBarSubtitle: String {
        if let selectedSavedRule {
            return "\(selectedSavedRule.comics(in: LibraryModel.shared).count) comics · \(selectedSavedRule.readState.title.lowercased())"
        }
        if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) { return kind.subtitle }
        if let current {
            let noun = current.readingOrder == nil
                ? (current.entryCount == 1 ? "item" : "items")
                : (current.entryCount == 1 ? "story" : "stories")
            return "\(current.entryCount) \(noun)"
        }
        let count = store.collections.count + savedRules.collections.count
        return String(count) + " collection" + (count == 1 ? "" : "s")
    }

    private var topBar: some View {
        SectionToolbar {
            HStack(spacing: 10) {
                if current != nil || router.selectedSmartCollection != nil {
                    Button { router.escapeBack() } label: { Image(systemName: "chevron.left") }
                        .help("Back to Collections").pointingHandCursor()
                }
                SectionHeading(title: topBarTitle, detail: topBarSubtitle)
            }
        } search: {
            NavigationSearchField(prompt: current != nil || router.selectedSmartCollection != nil ? "Search this collection" : "Search collections", text: Binding(get: { searchText }, set: { searchText = $0 }))
        } actions: {
            CoverSizeMenu(width: $coverWidth)
            NavigationHistoryButtons()
            Button { NotificationCenter.default.post(name: .refreshCurrentSection, object: nil) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh (⌘R)")
            if organizing { Button("Done") { organizing = false } }
            if let current {
                Menu {
                    PinCollectionButton(collection: current)
                    Button("Choose cover…") { choosingCover = current }
                    Button("Rename…") { renaming = current }
                } label: { Image(systemName: "ellipsis.circle") }
                .help("Collection options")
            } else if let selectedSavedRule {
                Menu {
                    Button("Edit Rules…") { editingSmartRule = selectedSavedRule }
                    Button("Delete Smart Collection", role: .destructive) {
                        savedRules.delete(selectedSavedRule.id)
                        router.selectedSmartCollection = nil
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .help("Smart collection options")
            }
            if current == nil && router.selectedSmartCollection == nil {
                Menu {
                    Button("Collection…") { showNew = true }
                    Button("Reading list…") { showNewReadingList = true }
                    Button("Smart Collection…") { showNewSmartRule = true }
                } label: { Label("New", systemImage: "plus") }
                .pointingHandCursor()
            }
        }
    }

    private func matches(_ title: String) -> Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.localizedStandardContains(searchText)
    }

    private var subtitle: String {
        if let c = current { return "\(c.items.count) item\(c.items.count == 1 ? "" : "s")" }
        let n = store.collections.count
        return "\(n) collection\(n == 1 ? "" : "s")"
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let selectedSavedRule {
            SavedSmartCollectionItemsView(collection: selectedSavedRule, query: searchText)
        } else if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) {
            SmartCollectionItemsView(kind: kind, query: searchText)
        } else if let c = current {
            if c.readingOrder != nil { ReadingListDetail(collection: c) }
            else { itemsGrid(c) }
        } else {
            collectionsGrid
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 48))
                .foregroundStyle(.white.opacity(0.5))
            Text("No collections yet").font(.title2.bold())
            Text("Build reading lists from your library or the online catalog.\n"
                 + "Right-click any comic → Add to Collection.")
                .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.6))
            HStack {
                Button { showNew = true } label: { Label("New Collection", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).tint(.red).pointingHandCursor()
                Button { showNewSmartRule = true } label: { Label("Smart Collection…", systemImage: "line.3.horizontal.decrease.circle") }
                    .buttonStyle(.bordered).pointingHandCursor()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }

    private var collectionsGrid: some View {
        Group {
            if store.collections.isEmpty && savedRules.collections.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if !savedRules.collections.isEmpty {
                                savedSmartCollectionsSection(width: geo.size.width)
                            }
                            if !store.collections.isEmpty {
                                if displayMode == .grid {
                                    manualCollectionsSection(width: geo.size.width)
                                } else {
                                    manualCollectionShelves
                                }
                            }
                        }
                        .padding(.horizontal, GridStyle.hPadding)
                        .padding(.top, 24)
                        .padding(.bottom, 24)
                    }
                    .preservingVerticalScrollPosition("collections:list")
                }
            }
        }
    }

    private func savedSmartCollectionsSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Smart Collections").font(.title3.weight(.semibold)).foregroundStyle(.white)
            LazyVGrid(columns: GridStyle.columns(width), alignment: .leading, spacing: GridStyle.rowSpacing) {
                ForEach(savedRules.collections) { rule in
                    let matches = rule.comics(in: LibraryModel.shared)
                    SavedSmartCollectionCard(collection: rule, comics: matches) {
                        router.selectedSmartCollection = "rule:" + rule.id
                    }
                    .contextMenu {
                        Section { Button("Open") { router.selectedSmartCollection = "rule:" + rule.id } }
                        Section("Rules") {
                            Button("Edit Rules…") { editingSmartRule = rule }
                            Button("Delete Smart Collection", role: .destructive) { savedRules.delete(rule.id) }
                        }
                    }
                }
            }
        }
    }

    private func manualCollectionsSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("My Collections")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)

                Spacer()

                Button { showNew = true } label: {
                    Label("New", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
            }

            LazyVGrid(
                columns: GridStyle.columns(width),
                alignment: .leading,
                spacing: GridStyle.rowSpacing
            ) {
            ForEach(orderedCollections.filter { matches($0.name) }) { col in
                    CollectionFolderCard(collection: col) { router.selectedCollection = col.id }
                        .dropDestination(for: String.self) { values, _ in
                            guard col.readingOrder == nil else { return false }
                            let items = values.compactMap(CollectionItem.fromDrag)
                            return !items.isEmpty && store.add(items, to: col.id)
                        }
                        .contextMenu {
                            Section { PinCollectionButton(collection: col) }
                            Section("Manage Collection") {
                                Button("Choose cover…") { choosingCover = col }
                                Button("Rename…") { renaming = col }
                                Button("Delete…", role: .destructive) { pendingDelete = col }
                            }
                        }
                }
            }
        }
    }

    private var manualCollectionShelves: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(orderedCollections.filter { collection in
                matches(collection.name) || collection.items.contains { matches($0.title) }
            }) { col in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button { router.selectedCollection = col.id } label: {
                            Text(col.name)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("Open collection \(col.name)")

                        Text("\(col.entryCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Menu {
                            Section {
                                Button("Open collection") { router.selectedCollection = col.id }
                                PinCollectionButton(collection: col)
                            }
                            Section("Manage Collection") {
                                Button("Choose cover…") { choosingCover = col }
                                Button("Rename…") { renaming = col }
                                Button("Delete…", role: .destructive) { pendingDelete = col }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .help("Collection options")

                    }

                    let items = orderedItems(col.items.filter { matches($0.title) })
                    if let order = col.readingOrder {
                        Button { router.selectedCollection = col.id } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "list.number").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Open reading list").font(.callout.weight(.medium))
                                    Text("\(order.count) stories · \(order.filter { $0.comicPath != nil }.count) linked")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(16).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).pointingHandCursor()
                    } else if items.isEmpty {
                        Text("This collection is empty.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.45))
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: GridStyle.spacing) {
                                ForEach(items) { item in
                                    CollectionShelfCard(item: item) { open(item) }
                                        .draggable(item.dragValue)
                                        .contextMenu {
                                            Section {
                                                Button(item.kind == .online ? "Open Page" : "Read") { open(item) }
                                                if let key = item.comicReadingKey { ComicFormatMenu(comicKey: key) }
                                                if item.kind == .online { Button("Choose cover…") { choosingItemCover = item } }
                                            }
                                            Section("Organize") {
                                                Button("Remove from Collection", role: .destructive) {
                                                    store.removeWithUndo(item.id, from: col.id, undoManager: undoManager)
                                                }
                                            }
                                        }
                                }
                            }
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
    }

    private func itemsGrid(_ col: Collection) -> some View {
        GeometryReader { geo in
            ScrollView {
                if col.items.isEmpty {
                    Text("This collection is empty.\nRight-click comics elsewhere to add them here.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.5)).padding(.top, 60)
                }
                LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading,
                          spacing: GridStyle.rowSpacing) {
                    ForEach(orderedItems(col.items.filter { matches($0.title) })) { item in
                        CollectionItemCard(item: item) { if !organizing { open(item) } }
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in organizing = true; itemOrderRawValue = CollectionItemOrder.added.rawValue })
                            .overlay(alignment: .topLeading) {
                                if organizing { Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").padding(8).background(.regularMaterial, in: Circle()).allowsHitTesting(false) }
                            }
                            .draggable(item.dragValue)
                            .dropDestination(for: String.self) { values, _ in
                                guard let source = values.first.flatMap(CollectionItem.fromDrag), source.id != item.id else { return false }
                                if organizing {
                                    guard store.add(source, to: col.id) else { return false }
                                    store.reorder(source.id, before: item.id, in: col.id)
                                } else if let name = OrganizationPrompt.name(title: "New Collection for These Comics") {
                                    let id = store.create(name: name, items: [item, source])
                                    guard !id.isEmpty else { return false }
                                    router.selectedCollection = id
                                }
                                return true
                            }
                            .contextMenu {
                                Section {
                                    Button(item.kind == .online ? "Open Page" : "Read") { open(item) }
                                    if let key = item.comicReadingKey { ComicFormatMenu(comicKey: key) }
                                    if item.kind == .online { Button("Choose cover…") { choosingItemCover = item } }
                                }
                                Section("Organize") {
                                    if DownloadManager.shared.hasCompletedDownload(for: item) {
                                        Button("Forget downloaded location", role: .destructive) {
                                            DownloadManager.shared.forgetCompletedDownload(for: item)
                                        }
                                    }
                                    Button("Remove from Collection", role: .destructive) {
                                        store.removeWithUndo(item.id, from: col.id, undoManager: undoManager)
                                    }
                                }
                            }
                    }
                }
                .padding(.horizontal, GridStyle.hPadding).padding(.top, 24).padding(.bottom, 24)
            }
            .preservingVerticalScrollPosition("collections:items:\(col.id)")
            .dropDestination(for: String.self) { values, _ in
                let items = values.compactMap(CollectionItem.fromDrag)
                return !items.isEmpty && store.add(items, to: col.id)
            }
        }
    }

    private func open(_ item: CollectionItem) {
        openError = nil
        failedItem = nil
        openTask?.cancel()
        opening = false
        switch item.kind {
        case .online:
            if let url = DownloadManager.shared.downloadedURL(for: item, libraryComics: LibraryModel.shared.comics) {
                router.openDownloadedURL(url, title: item.title, origin: .collections)
                return
            }
            openTask?.cancel(); opening = true; openError = nil
            openTask = Task { @MainActor in
                do {
                    if item.remoteComic == nil && item.openingPluginID(in: SourcePluginStore.shared.plugins) == nil && !CatalogAggregator.shared.loadedOnce {
                        await CatalogAggregator.shared.loadRoots()
                    }
                    try Task.checkCancellation()
                    let candidates = CatalogAggregator.shared.comics + BrowseState.shared.stack.flatMap(\.comics)
                    let action = try await CollectionOpening.resolve(item, candidates: candidates,
                        plugins: SourcePluginStore.shared.plugins) { plugin, url in
                            try await SourcePluginRuntime.shared.catalog(plugin: plugin, at: url)
                        }
                    try Task.checkCancellation()
                    switch action {
                    case .comic(let comic): try await PluginComicOpener.open(comic, router: router, origin: .collections)
                    case .catalog(let catalog): PluginComicOpener.showCatalog(catalog, router: router, origin: .collections)
                    case .website(let url): NSWorkspace.shared.open(url)
                    }
                } catch {
                    if !Task.isCancelled {
                        failedItem = item
                        openError = error.localizedDescription
                    }
                }
                if !Task.isCancelled { opening = false }
            }
        case .library:
            guard let p = item.path, FileManager.default.fileExists(atPath: p) else {
                openError = "The local comic could not be found. It may have been moved or deleted. Restore the file or add its new location to this collection."
                return
            }
            router.openComic(ReadingListSupport.comic(at: p), origin: .collections)
        }
    }

    private func recover(_ plugin: SourcePlugin, retrying item: CollectionItem) {
        sessionRecovery.prepare { open(item) }
        recoveryPlugin = plugin
        openError = nil
    }
}

/// A collection tile with an optional chosen cover, name, and item count.
struct CollectionFolderCard: View {
    let collection: Collection
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile { cover }
                    .overlay(alignment: .topTrailing) {
                        if collection.pinned == true { CardCornerBadge(symbol: "pin.fill").padding(7) }
                    }
                    .background {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .fill(Color(red: 1, green: 0.65, blue: 0.15).opacity(0.7))
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.85), radius: 9)
                                .shadow(color: Color(red: 1, green: 0.65, blue: 0.15).opacity(0.5), radius: 20)
                                .padding(2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if collection.isWhatsNew {
                            RoundedRectangle(cornerRadius: GridStyle.corner)
                                .strokeBorder(Color(red: 1, green: 0.9, blue: 0.65).opacity(0.8), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.name).font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .lineLimit(1).cardCaptionAlignment()
                    Text(collection.readingOrder == nil
                         ? "\(collection.items.count) item\(collection.items.count == 1 ? "" : "s")"
                         : "\(collection.entryCount) stories · Reading list")
                        .font(.caption2).foregroundStyle(.white.opacity(0.5))
                        .cardCaptionAlignment()
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true; NSCursor.pointingHand.set()
            case .ended: hovering = false; NSCursor.arrow.set()
            }
        }
    }

    /// The cover is the collection's first item (its "poster").
    @ViewBuilder private var cover: some View {
        if let custom = collection.customCover {
            CustomCoverImage(filename: custom) {
                if let first = collection.items.first { CollectionCover(item: first) }
                else { Image(systemName: "rectangle.stack").font(.largeTitle) }
            }
        } else if let first = collection.items.first {
            CollectionCover(item: first)
        } else {
            Image(systemName: "rectangle.stack").font(.system(size: 40)).foregroundStyle(.secondary)
        }
    }
}

/// A cover tile for an item inside a collection.
private struct CollectionItemCard: View {
    let item: CollectionItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile(borderColor: item.mustRead ? .orange.opacity(0.9) : GridStyle.hairline,
                          borderWidth: item.mustRead ? 2 : 1) {
                    CollectionCover(item: item)
                }
                .overlay(alignment: .topLeading) { if item.mustRead { star } }
                .overlay { DownloadOverlay(item: item, hovering: hovering) }
                Text(TitleCleaner.clean(item.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onContinuousHover { phase in
            switch phase {
            case .active: hovering = true; NSCursor.pointingHand.set()
            case .ended: hovering = false; NSCursor.arrow.set()
            }
        }
    }

    private var star: some View {
        CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
    }
}


struct PinCollectionButton: View {
    let collection: Collection
    var body: some View {
        Button(collection.pinned == true ? "Unpin from Home" : "Pin to Home",
               systemImage: collection.pinned == true ? "pin.slash" : "pin") {
            OrganizationPrompt.perform {
                try CollectionStore.shared.setPinned(collection.pinned != true, in: collection.id)
            }
        }
    }
}
