import SwiftUI

struct ManualCollectionGrid: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppRouter.self) private var router
    @Environment(CollectionStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    let col: Collection
    let items: [CollectionItem]
    @Binding var organizing: Bool
    @Binding var itemOrderRawValue: String
    @Binding var choosingItemCover: CollectionItem?
    let open: (CollectionItem) -> Void

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if col.items.isEmpty {
                    Text("This collection is empty.\nRight-click comics elsewhere to add them here.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.5)).padding(.top, 60)
                }
                LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading,
                          spacing: GridStyle.rowSpacing) {
                    ForEach(items) { item in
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
                                    if downloads.hasCompletedDownload(for: item) {
                                        Button("Forget downloaded location", role: .destructive) {
                                            downloads.forgetCompletedDownload(for: item)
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

}
