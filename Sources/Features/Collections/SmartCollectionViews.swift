import SwiftUI

/// Minimal local cover renderer used by Smart Collection mosaics.
struct LocalComicCover: View {
    let url: URL?
    let archive: URL?
    var comicKey: String? = nil
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }

    var body: some View {
        Group {
            if let image {
                CroppedCoverImage(image: image, comicKey: comicKey)
            } else {
                Image(systemName: "book.closed")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.25))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: (url?.absoluteString ?? "") + (archive?.path ?? "") + ":\(coverPixels)") {
            image = nil
            let result: CGImage?
            if let url {
                result = url.isFileURL
                    ? await ThumbnailCache.shared.thumbnail(for: url, maxPixel: coverPixels)
                    : await RemoteImageCache.shared.image(for: url, maxPixel: coverPixels)
            } else if let archive {
                let source = await ArchiveCover.make(for: archive)
                guard !Task.isCancelled, let source else { return }
                result = await ThumbnailCache.shared.thumbnail(for: source, maxPixel: coverPixels)
            } else { return }
            guard !Task.isCancelled else { return }
            image = result
        }
        .onDisappear { image = nil }
    }
}

/// The items inside a Smart Collection. The parent Collections screen owns the toolbar and
/// back navigation; this view only renders the dynamic grid.
struct SmartCollectionItemsView: View {
    @Environment(DownloadManager.self) private var downloads
    let kind: SmartCollectionKind
    var query = ""
    var order: CollectionItemOrder = .added
    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router

    private var comics: [Comic] {
        let filtered = kind.comics(in: library).filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.title.localizedStandardContains(query)
        }
        return CollectionSortSupport.ordered(filtered, by: order)
    }

    var body: some View {
        Group {
            if kind == .recentlyAdded {
                recentlyAddedGrid
            } else if comics.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    ScrollView {
                        LazyVGrid(
                            columns: GridStyle.columns(geo.size.width),
                            alignment: .leading,
                            spacing: GridStyle.rowSpacing
                        ) {
                            ForEach(comics) { comic in
                            Button {
                                router.openComic(comic, origin: .collections)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverTile {
                                        if let cover = comic.coverURL {
                                            LocalComicCover(url: cover, archive: nil, comicKey: comic.readingKey)
                                        } else if comic.isArchive {
                                            LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                                        } else {
                                            Image(systemName: "book.closed")
                                                .font(.largeTitle)
                                                .foregroundStyle(.white.opacity(0.25))
                                        }
                                    }

                                    Text(TitleCleaner.clean(comic.title))
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(2, reservesSpace: true)
                                        .cardCaptionAlignment()
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Read") {
                                    router.openComic(comic, origin: .collections)
                                }
                                ComicFormatMenu(comicKey: comic.readingKey)
                                Button("Hide from \(kind.title)") {
                                    SmartCollectionDismissalStore.shared.hide(comic, from: kind)
                                }
                                if let entry = downloads.offlineStore.displayEntry(for: comic.url) {
                                    Button("Remove offline copy", role: .destructive) { downloads.removeOffline(entry) }
                                }
                                if comic.url.isFileURL {
                                    Button("Open in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([comic.url])
                                    }
                                } else {
                                    Button("Open source website") { NSWorkspace.shared.open(comic.url) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, GridStyle.hPadding)
                    .padding(.top, 24)
                    .padding(.bottom, 24)
                }
            }
        }
        }
        .onAppear {
            library.refreshForNavigation()
        }
        .task(id: library.homeSnapshotID) {
            if kind == .recentlyAdded || kind == .upNext || kind == .rediscover { await library.refreshHomeSnapshot() }
        }
    }

    private var recentlyAddedGrid: some View {
        let entries = (library.homeSnapshot?.recentlyAddedEntries ?? []).filter { entry in
            query.isEmpty || entry.title.localizedStandardContains(query) || entry.members.contains { $0.title.localizedStandardContains(query) }
        }
        let sorted = RecentlyAddedEntry.ordered(entries, by: order)
        return GeometryReader { geometry in
            ScrollView {
                LazyVGrid(columns: GridStyle.columns(geometry.size.width), spacing: GridStyle.rowSpacing) {
                    ForEach(sorted) { entry in
                        RecentlyAddedCard(entry: entry) { router.openRecentlyAdded(entry) }
                    }
                }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 24)
            }
        }.overlay {
            if library.homeSnapshot == nil { ProgressView("Loading library…") }
            else if entries.isEmpty { emptyState }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: kind.icon)
                .font(.system(size: 42))
                .foregroundStyle(.white.opacity(0.35))

            Text(kind.title)
                .font(.title2.bold())

            Text(kind.subtitle)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecentlyAddedCard: View {
    let entry: RecentlyAddedEntry
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile {
                    LocalComicCover(url: entry.comic.coverURL, archive: entry.comic.isArchive ? entry.comic.url : nil, comicKey: entry.comic.readingKey)
                }
                .overlay(alignment: .bottomTrailing) {
                    if entry.folder != nil {
                        Image(systemName: "folder.fill")
                            .font(.caption.weight(.semibold)).padding(6)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    }
                }
                Text(entry.title).font(.callout.weight(.semibold))
                    .foregroundStyle(.white).lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.folder == nil ? entry.title : "\(entry.title), \(entry.count) items")
        .accessibilityHint(entry.folder == nil ? "Read comic" : "Browse folder")
        .contextMenu {
            if entry.folder == nil { ComicFormatMenu(comicKey: entry.comic.readingKey) }
        }
    }
}
