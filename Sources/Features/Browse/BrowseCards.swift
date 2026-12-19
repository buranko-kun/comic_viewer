import SwiftUI
import AppKit

// MARK: - Cards

/// A sub-catalog folder to drill into.
struct FolderCard: View {
    let name: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverTile {
                Image(systemName: "folder.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.6))
            }
            Text(TitleCleaner.clean(name)).font(.callout.weight(.semibold)).foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .pointingHandCursor()
        .onTapGesture(perform: action)
    }
}

/// A catalog comic: clicking the cover opens its details and source actions.
struct ComicCard: View {
    let comic: RemoteComic
    var selecting = false
    var selected = false
    var lastOpened = false
    var isNew = false
    var onTap: () -> Void = {}
    @Environment(DownloadManager.self) private var downloads
    @Environment(LibraryModel.self) private var library
    @State private var hovering = false
    @State private var showDetail = false

    private var borderColor: Color {
        if selected { return .accentColor }
        if lastOpened { return .white.opacity(0.65) }
        if downloads.hasCompletedDownload(for: CollectionItem(remote: comic)) { return .white.opacity(0.12) }
        return comic.hasMirrors || comic.opensCatalog || comic.canRead ? .white.opacity(0.12) : .red.opacity(0.9)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The shared `CoverTile` drives the 2:3 layout/clip; this card adds its own badges.
            CoverTile(borderColor: borderColor, borderWidth: (selected || lastOpened || !comic.hasMirrors) ? 2 : 1) {
                cover
            }
            .overlay { if selected { Color.accentColor.opacity(0.22).clipShape(RoundedRectangle(cornerRadius: GridStyle.corner)) } }
            .overlay(alignment: .topLeading) {
                if selecting { selectionMark } else if comic.mustRead { mustReadBadge }
            }
            .overlay(alignment: .topTrailing) {
                if isNew {
                    CardCornerBadge(symbol: "sparkles", foreground: .black, background: .mint)
                        .accessibilityLabel("Recently added")
                        .help("Recently added")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !comic.hasMirrors && !comic.opensCatalog && !comic.canRead,
                   !downloads.hasCompletedDownload(for: CollectionItem(remote: comic)) { noMirrorBadge }
            }
            .overlay { if !selecting { DownloadOverlay(item: CollectionItem(remote: comic), hovering: hovering) } }
            .contentShape(Rectangle())
            .pointingHandCursor()
            .onTapGesture {
                if selecting { onTap() }
                else if comic.sourceID == nil,
                        downloads.downloadedURL(for: CollectionItem(remote: comic), libraryComics: library.comics) == nil { showDetail = true }
                else { onTap() }
            }
            .popover(isPresented: $showDetail, arrowEdge: .trailing) { detail }

            Text(TitleCleaner.clean(comic.title)).font(.callout.weight(.medium)).foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            if let d = comic.description {
                Text(d).font(.caption).foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2).cardCaptionAlignment()
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
    }

    private var selectionMark: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: GridStyle.badgeSize)).symbolRenderingMode(.palette)
            .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
            .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
            .background(Circle().fill(selected ? .white : .black.opacity(0.25)))
            .padding(GridStyle.badgeInset).shadow(radius: 2)
    }

    private var cover: some View { PluginComicCover(comic: comic) }

    /// Corner badge marking a curated must-read essential.
    private var mustReadBadge: some View {
        CardCornerBadge(symbol: "bookmark.fill", foreground: .black, background: .orange)
            .accessibilityLabel("Must read").help("Must read")
    }

    /// Corner badge marking a comic that has no download links.
    private var noMirrorBadge: some View {
        CardCornerBadge(symbol: "link", background: .red, slashed: true)
            .accessibilityLabel("No download links")
            .help("No download links")
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pageURL = comic.pageURL {
                Button {
                    showDetail = false
                    NSWorkspace.shared.open(pageURL)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(TitleCleaner.clean(comic.title))
                            .font(.headline)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Open source page in browser")
            } else {
                Text(TitleCleaner.clean(comic.title)).font(.headline)
            }
            if comic.mustRead {
                Label("Must read" + (comic.mustReadTitle.map { " · \($0)" } ?? ""),
                      systemImage: "bookmark.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
            if let d = comic.description { Text(d).font(.callout).foregroundStyle(.secondary) }
            if !comic.metadataRows.isEmpty {
                Divider()
                ForEach(comic.metadataRows, id: \.key) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.key).font(.caption.weight(.semibold)).frame(width: 90, alignment: .leading)
                        Text(row.value).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                if let size = comic.size, !size.isEmpty {
                    Label(size, systemImage: "internaldrive")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("from \(comic.sourceName)").font(.caption2).foregroundStyle(.secondary)
            }
            downloadRow
        }
        .padding(16).frame(width: 320)
    }

    /// The single download control (mirrors are tried automatically by the downloader).
    @ViewBuilder private var downloadRow: some View {
        if !comic.hasMirrors {
            Text("No download links.").font(.caption2).foregroundStyle(.secondary)
        } else {
            let item = CollectionItem(remote: comic)
            switch downloads.status(forItem: comic.id) {
            case .downloading(let f):
                HStack(spacing: 8) {
                    if let f {
                        DownloadFractionBar(fraction: f)
                            .frame(maxWidth: .infinity)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Downloading…").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            case .needsBrowser:
                Button { downloads.openInBrowser(item) } label: {
                    Label("Open in Browser", systemImage: "arrow.up.forward.square")
                }.pointingHandCursor()
            case .done:
                Label("Downloaded to library", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            default:
                Button { downloads.download(item) } label: {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }.pointingHandCursor()
            }
        }
    }
}
