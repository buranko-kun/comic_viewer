import SwiftUI
import AppKit

/// Browse and manage collections. Top level lists the collections; tapping one shows its items.
struct CollectionsView: View {
    @Environment(CatalogAggregator.self) private var catalogs
    @Environment(AppRouter.self) private var router
    @Environment(LibraryModel.self) private var library
    @Environment(\.undoManager) private var undoManager
    @Environment(CollectionStore.self) private var store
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
    @State private var opener = CollectionItemOpener()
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
        if SourceErrorPresentation(opener.openError ?? "").statusCode == 403 { return "Error 403" }
        return "Couldn’t open comic"
    }

    private var orderedCollections: [Collection] {
        CollectionSortSupport.ordered(store.collections, by: collectionOrder)
    }

    private func orderedItems(_ items: [CollectionItem]) -> [CollectionItem] {
        CollectionSortSupport.orderedItems(items.filter { matches($0.title) }, by: itemOrder)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if opener.opening {
                    HStack { ProgressView(); Text("Opening source…"); Button("Cancel") { opener.cancel() } }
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
            opener.openError != nil
        }, set: {
            if !$0 { opener.openError = nil; opener.failedItem = nil }
        })) {
            if SourceErrorPresentation(opener.openError ?? "").statusCode == 403,
               let item = opener.failedItem,
               let pluginID = item.openingPluginID(in: catalogs.pluginStore.plugins),
               let plugin = catalogs.pluginStore.plugin(id: pluginID) {
                Button("Open source browser") { recover(plugin, retrying: item) }
            }
            Button("OK", role: .cancel) { opener.openError = nil; opener.failedItem = nil }
        } message: { Text(opener.openError ?? "") }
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
        .onChange(of: router.selectedCollection) { _, _ in opener.cancel() }
        .onChange(of: router.selectedSmartCollection) { _, _ in opener.cancel() }
        .onDisappear { keyMonitor.stop(); opener.cancel(); sessionRecovery.cancel() }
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
            return "\(selectedSavedRule.comics(in: library).count) comics · \(selectedSavedRule.readState.title.lowercased())"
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

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let selectedSavedRule {
            SavedSmartCollectionItemsView(collection: selectedSavedRule, query: searchText)
        } else if let kind = router.selectedSmartCollection.flatMap(SmartCollectionKind.init(rawValue:)) {
            SmartCollectionItemsView(kind: kind, query: searchText)
        } else if let c = current {
            if c.readingOrder != nil { ReadingListDetail(collection: c) }
            else {
                ManualCollectionGrid(col: c, items: orderedItems(c.items), organizing: $organizing,
                                     itemOrderRawValue: $itemOrderRawValue, choosingItemCover: $choosingItemCover,
                                     open: open)
            }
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
                    let matches = rule.comics(in: library)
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

                    let items = orderedItems(col.items)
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

    private func open(_ item: CollectionItem) {
        opener.open(item, router: router, library: library, catalogs: catalogs)
    }

    private func recover(_ plugin: SourcePlugin, retrying item: CollectionItem) {
        sessionRecovery.prepare { open(item) }
        recoveryPlugin = plugin
        opener.openError = nil
    }
}
