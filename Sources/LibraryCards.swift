import SwiftUI
import AppKit

/// A uniform 2:3 cover tile. The aspect ratio is fixed by a zero-intrinsic-size `Color`, so the
/// box is *exactly* the same size for every card regardless of the source image's proportions;
/// the image fills it (`scaledToFill`) and is cropped by the rounded clip. `bottomOverlay` (e.g.
/// a progress line) is attached to the visible tile bounds, independent of image cropping.
private struct CoverBox<Placeholder: View, BottomOverlay: View>: View {
    let cg: CGImage?
    var comicKey: String? = nil
    @ViewBuilder var placeholder: () -> Placeholder
    @ViewBuilder var bottomOverlay: () -> BottomOverlay

    var body: some View {
        // Built on the shared `CoverTile`, so local cards match every other grid. This variant takes
        // an already-decoded `cg` (its cards handle archive-cover extraction) plus a bottom overlay.
        CoverTile {
            Group {
                if let cg {
                    CroppedCoverImage(image: cg, comicKey: comicKey)
                } else {
                    placeholder()
                }
            }
        }
        .overlay(alignment: .bottom) { bottomOverlay() }
        .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
        .task(id: "\(comicKey ?? "")|\(ComicFormatStore.shared.generation)") {
            if let comicKey { await ComicFormatStore.shared.load(comicKey) }
        }
    }
}

/// One sub-folder group (series / sub-series): representative cover + folder name + a badge
/// with how many comics it contains. Tapping drills into it.
struct GroupCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let group: LibraryGroup
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: CentralStore.key(for: group.url), placeholder: {
                    Image(systemName: "books.vertical").font(.system(size: 40))
                        .foregroundStyle(.secondary)
                }, bottomOverlay: { EmptyView() })

                Text(group.name).font(.callout.weight(.semibold))
                    .lineLimit(1).cardCaptionAlignment()
                Label("\(group.count) \(group.count == 1 ? "issue" : "issues")", systemImage: "square.stack")
                    .font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
                if let progress = LibrarySeriesStatus.progress(in: library.comics, folder: group.url) {
                    HStack(spacing: 6) {
                        ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total))).tint(.red)
                        Text("\(progress.completed)/\(progress.total) complete").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .task(id: group.id + (group.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            cg = nil
            if let custom = CentralStore.loadState(forKey: CentralStore.key(for: group.url))?.customCover,
               let image = await cache.thumbnail(for: CoverArtwork.url(for: custom), maxPixel: coverPixels) {
                cg = image
                return
            }
            var url = group.coverURL
            if url == nil, let a = group.coverArchive { url = await ArchiveCover.make(for: a) }
            if let url { cg = await loadLibraryCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }
}

/// One chapter of a comic: its page thumbnail + "Chapter N" / page label.
/// A chapter cell, styled exactly like a comic `CoverCell`: 2:3 cover, left-aligned title,
/// and a bottom badge (here marking the chapter you're currently reading).
struct ChapterCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    let chapter: ChapterRef
    var comicKey: String? = nil
    let progress: ChapterReadingProgress
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comicKey, placeholder: { ProgressView() }, bottomOverlay: {
                    ChapterReadingProgressBar(progress: progress)
                })

                ChapterCardTitle(title: chapter.label, pageCount: progress.total)
                    .font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .task(id: chapter.url.absoluteString + "|\(coverPixels)") { cg = await cache.thumbnail(for: chapter.url, maxPixel: coverPixels) }
        .onDisappear { cg = nil }
    }
}

struct ChapterReadingProgressBar: View {
    let progress: ChapterReadingProgress
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Color.red)
                    .frame(width: geometry.size.width * progress.fraction)
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// Load a cover thumbnail from the right cache: local files via `ThumbnailCache`, remote (http)
/// covers — e.g. a web comic's first page — via `RemoteImageCache`.
func loadLibraryCover(_ url: URL, local: ThumbnailCache, maxPixel: Int = 500) async -> CGImage? {
    url.isFileURL
        ? await local.thumbnail(for: url, maxPixel: maxPixel)
        : await RemoteImageCache.shared.image(for: url, maxPixel: maxPixel)
}

/// One comic cover in the grid: portrait 2:3 image + title + progress badge.
struct CoverCell: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let comic: Comic
    let cache: ThumbnailCache
    let action: () -> Void
    var selecting = false
    var selected = false
    var focused = false
    @State private var cg: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comic.readingKey, placeholder: {
                    if comic.isArchive {
                        Image(systemName: "doc.zipper").font(.system(size: 40))
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }, bottomOverlay: { progressBadge })
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: GridStyle.corner)
                            .stroke(Color.accentColor, lineWidth: 3)
                            .shadow(color: Color.accentColor.opacity(0.65), radius: 5)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if ReadingStatus.of(comic.progress) == .completed {
                        CardCornerBadge(symbol: "checkmark", foreground: .white, background: .green)
                            .padding(GridStyle.badgeInset)
                            .accessibilityLabel("Completed")
                            .help("Completed")
                    }
                }
                .overlay(alignment: .topLeading) {
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: GridStyle.badgeSize))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                            .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                            .background(Circle().fill(selected ? .white : .black.opacity(0.25)))
                            .padding(GridStyle.badgeInset).shadow(radius: 2)
                            .accessibilityLabel(selected ? "Selected" : "Not selected")
                    }
                }

                Text(comic.title).font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .modifier(LibraryComicHoverDetails(comic: comic, focused: focused))
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cg = await loadLibraryCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }

    /// A thin red progress line hugging the cover's bottom edge (over a faint track). No text
    /// block — just the line. Archives (unknown total) show only the faint track to mark "opened".
    @ViewBuilder private var progressBadge: some View {
        if let p = comic.progress {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.25))
                    Rectangle().fill(Color.red)
                        .frame(width: g.size.width * CGFloat(p.fraction))
                }
            }
            .frame(height: 3)
        }
    }
}

/// A compact fixed-width cover for the home "Continue Reading" shelf: cover + progress line +
/// a small percentage, and the comic's title beneath. Tapping resumes at the last page.
struct ContinueCard: View {
    @Environment(\.displayScale) private var displayScale
    private var coverPixels: Int { GridStyle.coverPixelSize(scale: displayScale) }
    @Environment(LibraryModel.self) private var library
    let comic: Comic
    let cache: ThumbnailCache
    let action: () -> Void
    @State private var cg: CGImage?
    private static var width: CGFloat { GridStyle.shelfWidth }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverBox(cg: cg, comicKey: comic.readingKey, placeholder: {
                    Image(systemName: comic.isArchive ? "doc.zipper" : "book.closed")
                        .font(.system(size: 30)).foregroundStyle(.secondary)
                }, bottomOverlay: {
                    if let p = comic.progress {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.25))
                                Rectangle().fill(Color.red).frame(width: g.size.width * CGFloat(p.fraction))
                            }
                        }
                        .frame(height: 3)
                    }
                })
                .frame(width: Self.width)

                Text(comic.title).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                    .frame(width: Self.width)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .modifier(LibraryComicHoverDetails(comic: comic))
        .task(id: comic.id + (comic.coverURL?.absoluteString ?? "") + "|\(library.coverRevision)|\(coverPixels)") {
            var url = comic.coverURL
            if url == nil, comic.isArchive { url = await ArchiveCover.make(for: comic.url) }
            if let url { cg = await loadLibraryCover(url, local: cache, maxPixel: coverPixels) }
        }
        .onDisappear { cg = nil }
    }
}

/// A delayed, local-only metadata preview shared by library grids and home shelves.
/// Only a settled hover reads metadata; moving through a grid does not extract every archive.
private struct LibraryComicHoverDetails: ViewModifier {
    let comic: Comic
    var focused = false
    @State private var hovering = false
    @State private var presented = false
    @State private var loading = false
    @State private var info: ComicInfo?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                if !inside { presented = false }
            }
            .simultaneousGesture(TapGesture().onEnded {
                hovering = false
                presented = false
            })
            .popover(isPresented: $presented, arrowEdge: .trailing) {
                LibraryComicHoverCard(comic: comic, info: info, loading: loading)
                    .preferredColorScheme(.dark)
            }
            .task(id: comic.url.absoluteString + "|\(hovering)|\(focused)") {
                guard hovering || focused else { return }
                do {
                    try await Task.sleep(for: .milliseconds(700))
                    try Task.checkCancellation()
                    info = nil
                    loading = true
                    let url = comic.url, isArchive = comic.isArchive
                    let loaded = await Task.detached(priority: .utility) {
                        ComicInfo.load(forComic: url, isArchive: isArchive)
                    }.value
                    try Task.checkCancellation()
                    info = loaded
                    loading = false
                    // Present the settled metadata size. Replacing the loading
                    // content inside an opening native popover can trigger an
                    // AppKit animated resize while its anchor is disappearing.
                    presented = true
                } catch { /* Leaving or recycling the card cancels the preview. */ }
            }
            .onDisappear {
                hovering = false
                presented = false
            }
    }
}

private struct LibraryComicHoverCard: View {
    let comic: Comic
    let info: ComicInfo?
    let loading: Bool

    private var pageCount: Int {
        [info?.pageCount ?? 0, comic.pageCount, comic.progress?.count ?? 0].first(where: { $0 > 0 }) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(info?.displayTitle ?? comic.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if pageCount > 0 {
                Label("\(pageCount) pages", systemImage: "doc.text")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let rows = [
                ("Author", info?.writer), ("Penciller", info?.penciller),
                ("Year", info?.year), ("Publisher", info?.publisher)
            ].compactMap { label, value -> (String, String)? in
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (label, value)
            }
            if !rows.isEmpty {
                Divider()
                ForEach(rows, id: \.0) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.0).font(.caption.weight(.semibold))
                            .frame(width: 90, alignment: .leading)
                        Text(row.1).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading details…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16).frame(width: 320, alignment: .leading)
    }
}

/// A fixed-width card for a collection item on a home shelf — matches the library cover size.
struct CollectionShelfCard: View {
    let item: CollectionItem
    let action: () -> Void
    private static var width: CGFloat { GridStyle.shelfWidth }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile(width: Self.width,
                          borderColor: item.mustRead ? .orange.opacity(0.9) : GridStyle.hairline,
                          borderWidth: item.mustRead ? 2 : 1) {
                    CollectionCover(item: item)
                }
                .overlay(alignment: .topLeading) {
                    if item.mustRead {
                        CardCornerBadge(symbol: "star.fill", foreground: .black, background: .yellow)
                    }
                }
                .overlay { DownloadOverlay(item: item) }
                Text(TitleCleaner.clean(item.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                    .frame(width: Self.width)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

/// Hand-cursor support for library cards; CoverTile supplies the hover highlight.
private struct HoverLift: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if !hovering { hovering = true }
                    NSCursor.pointingHand.set()
                case .ended:
                    hovering = false
                    NSCursor.arrow.set()
                }
            }
    }
}

private extension View {
    func hoverLift() -> some View { modifier(HoverLift()) }
}

private enum LibrarySeriesStatus {
    static func progress(in comics: [Comic], folder: URL) -> (completed: Int, total: Int)? {
        let path = folder.standardizedFileURL.path
        let members = comics.filter { $0.url.standardizedFileURL.deletingLastPathComponent().path == path }
        guard members.count > 1 else { return nil }
        let completed = members.filter { ReadingStatus.of($0.progress) == .completed }.count
        return (completed, members.count)
    }
}

struct LibrarySeriesCard: View {
    let name: String
    let issues: [Comic]
    let cache: ThumbnailCache
    let action: () -> Void
    private var completed: Int { issues.filter { ReadingStatus.of($0.progress) == .completed }.count }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverTile {
                    if let url = issues.first?.coverURL {
                        LocalComicCover(url: url, archive: nil, comicKey: issues.first?.readingKey)
                    } else if let comic = issues.first, comic.isArchive {
                        LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                    } else { Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.secondary) }
                }
                Text(name).font(.callout.weight(.semibold)).lineLimit(1).cardCaptionAlignment()
                Text("\(issues.count) issues · \(completed) read").font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
                ProgressView(value: Double(completed), total: Double(max(1, issues.count))).tint(.red)
            }
        }.buttonStyle(.plain).help("Show issues in \(name)")
    }
}
