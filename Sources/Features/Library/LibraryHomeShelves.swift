import SwiftUI

struct LibraryHomeShelves<MenuContent: View>: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router
    @AppStorage("home.hiddenShelves") private var hiddenShelves = ""
    @AppStorage("home.shelfOrder") private var shelfOrder = ""
    @Environment(CollectionStore.self) private var collectionsStore
    @Environment(\.thumbnails) private var coverCache
    let comicMenu: (Comic) -> MenuContent

    private var homeSections: [HomeSection] {
        let hidden = Set(hiddenShelves.split(separator: ","))
        return HomeSection.ordered(shelfOrder).filter { !hidden.contains(Substring($0.rawValue)) }
    }

    var body: some View {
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
            }.padding(GridStyle.hPadding)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, GridStyle.hPadding)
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
            }.padding(.horizontal, GridStyle.hPadding)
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
            }.frame(height: GridStyle.shelfWidth * 1.5 + 48)
        }.frame(height: GridStyle.shelfWidth * 1.5 + 80, alignment: .topLeading)
    }

    private var pinnedCollectionsShelf: some View {
        let pinned = collectionsStore.collections.filter { $0.pinned == true }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pinned Collections").font(.title3.bold())
                Spacer()
                Button("Collections", systemImage: "chevron.right") { router.showCollections() }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(.horizontal, GridStyle.hPadding)
            if pinned.isEmpty {
                Text("Pin a collection from its options menu to keep it here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, GridStyle.hPadding).padding(.vertical, 12)
            } else {
                RecyclingCoverGrid(ids: pinned.map(\.id), revision: "\(collectionsStore.revision)",
                                   horizontal: true, topInset: 0) { index in
                    let collection = pinned[index]
                    return AnyView(CollectionFolderCard(collection: collection) {
                        router.openCollection(collection.id)
                    }.contextMenu { PinCollectionButton(collection: collection) }
                        .preferredColorScheme(.dark))
                }.frame(height: GridStyle.shelfWidth * 1.5 + 48)
            }
        }
    }
}
