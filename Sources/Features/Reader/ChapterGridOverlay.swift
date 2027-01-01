import SwiftUI

/// A dimmed overlay showing chapter thumbnails (each chapter's page image) in a paginated
/// grid. Click a thumbnail to jump there. Two rows of six in landscape or three in portrait.
struct ChapterGridOverlay: View {
    let entries: [(ordinal: Int, page: Int, index: Int, url: URL, name: String)]
    let comicKey: String?
    let currentIndex: Int
    let totalPageCount: Int
    let cache: ThumbnailCache
    let isPortrait: Bool
    @Binding var pageIndex: Int
    let onSelect: (Int) -> Void
    let onClose: () -> Void
    /// Rename/delete the chapter at a page index (nil = editing not available).
    var onRename: ((Int, String) -> Void)? = nil
    var onDelete: ((Int) -> Void)? = nil
    var previousPageCount = 0
    var onDeletePrevious: (() -> Void)? = nil

    static func pageSize(isPortrait: Bool) -> Int { isPortrait ? 6 : 12 }
    private var perPage: Int { Self.pageSize(isPortrait: isPortrait) }
    @Environment(\.displayScale) private var displayScale
    private let gap: CGFloat = 14

    // Bucket resolution so dragging a window does not create a new cache key per pixel.
    static func thumbnailPixels(width: CGFloat, aspect: CGFloat, scale: CGFloat) -> Int {
        let pixels = max(width, width / aspect) * max(1, scale)
        return min(896, max(256, Int(ceil(pixels / 128)) * 128))
    }

    // Rename dialog state (chapter page index + working text).
    @State private var renamingIndex: Int?
    @State private var renameText = ""

    private var pageCount: Int { max(1, Int(ceil(Double(entries.count) / Double(perPage)))) }
    private var slice: ArraySlice<(ordinal: Int, page: Int, index: Int, url: URL, name: String)> {
        let start = min(pageIndex, pageCount - 1) * perPage
        return entries[start..<min(start + perPage, entries.count)]
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.9)
                .onTapGesture { onClose() }

            GeometryReader { bounds in
                let wide = ComicFormatStore.shared.isHorizontal(comicKey)
                let aspect: CGFloat = wide ? 1.5 : 2.0 / 3.0
                let width = min(1440, max(0, bounds.size.width - 40))
                let available = bounds.size.height - (pageCount > 1 ? 128 : 92)
                let columns = perPage / 2
                let rows = min(entries.count, perPage) > columns ? 2 : 1
                let height = max(150, available / CGFloat(rows) - 70)
                let cardWidth = min(wide ? 360 : 284, height * aspect)
                let panelWidth = cardWidth * CGFloat(columns) + gap * CGFloat(columns - 1)
                let actualWidth = min(width, panelWidth)
                let tile = max(1, (actualWidth - gap * CGFloat(columns - 1)) / CGFloat(columns))
                let pixels = Self.thumbnailPixels(width: tile, aspect: aspect, scale: displayScale)
                panel(aspect: aspect, columns: columns, pixels: pixels)
                    .frame(maxWidth: actualWidth)
                    .padding(20)
                    .frame(width: bounds.size.width, height: bounds.size.height)
            }
        }
        .onChange(of: perPage) { old, new in
            pageIndex = min(pageCount - 1, pageIndex * old / new)
        }
        .task(id: comicKey) {
            if let key = comicKey { await ComicFormatStore.shared.load(key) }
        }
        .alert("Rename chapter", isPresented: Binding(
            get: { renamingIndex != nil },
            set: { if !$0 { renamingIndex = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingIndex = nil }
            Button("Save") {
                if let i = renamingIndex { onRename?(i, renameText) }
                renamingIndex = nil
            }
        } message: {
            Text("Leave blank to reset to the default name.")
        }
    }

    private func grid(aspect: CGFloat, columns: Int, pixels: Int) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns),
            spacing: gap) {
            ForEach(Array(slice), id: \.index) { e in
                let end = entries.indices.contains(e.ordinal) ? entries[e.ordinal].index : totalPageCount
                ThumbCell(entry: e, aspect: aspect, pixels: pixels, progress: ChapterReadingProgress(start: e.index, end: end, currentIndex: currentIndex), cache: cache) {
                    onSelect(e.index)
                }
                .contextMenu {
                    if onRename != nil {
                        Button("Rename…") { renamingIndex = e.index; renameText = e.name }
                    }
                    if let onDelete {
                        Button("Delete", role: .destructive) { onDelete(e.index) }
                    }
                }
            }
        }
    }

    private func panel(aspect: CGFloat, columns: Int, pixels: Int) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("Chapters (\(entries.count))").font(.title2.bold())
                Spacer()
                if previousPageCount > 0, let onDeletePrevious {
                    Button(action: onDeletePrevious) {
                        Label("Delete read (\(previousPageCount))", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .help("Remove every page before the current page, including the cover")
                }
                Button { onClose() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .pointingHandCursor()
            }

            if entries.isEmpty {
                Spacer()
                Text("No chapters yet — press C to add one").foregroundStyle(.secondary)
                Spacer()
            } else {
                ViewThatFits(in: .vertical) {
                    grid(aspect: aspect, columns: columns, pixels: pixels)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        grid(aspect: aspect, columns: columns, pixels: pixels)
                    }
                    .id(pageIndex)
                }

                if pageCount > 1 {
                    HStack(spacing: 18) {
                        Button { pageIndex = max(0, pageIndex - 1) } label: {
                            Image(systemName: "chevron.left")
                        }.disabled(pageIndex == 0).pointingHandCursor()
                        Text("Page \(min(pageIndex, pageCount - 1) + 1) / \(pageCount)")
                            .monospacedDigit()
                        Button { pageIndex = min(pageCount - 1, pageIndex + 1) } label: {
                            Image(systemName: "chevron.right")
                        }.disabled(pageIndex >= pageCount - 1).pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .font(.title3)
                }
            }
        }
    }
}

private struct ThumbCell: View {
    let entry: (ordinal: Int, page: Int, index: Int, url: URL, name: String)
    let aspect: CGFloat
    let pixels: Int
    let progress: ChapterReadingProgress
    let cache: ThumbnailCache
    let action: () -> Void
    @AppStorage("cards.showChapterPageCount") private var showPageCount = true
    @State private var hovering = false
    @State private var cg: CGImage?
    private struct Request: Hashable {
        let url: URL
        let pixels: Int
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                let shape = RoundedRectangle(cornerRadius: GridStyle.corner)
                shape.fill(GridStyle.panel)
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        if let cg {
                            Image(decorative: cg, scale: 1)
                                .resizable().interpolation(.medium).scaledToFit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .overlay {
                        shape.strokeBorder(hovering ? Color.white : GridStyle.hairline, lineWidth: 1)
                    }
                    .overlay(alignment: .bottom) { ChapterReadingProgressBar(progress: progress) }
                    .clipShape(shape)
                    .overlay {
                        if progress.isCurrent {
                            shape.inset(by: -3).stroke(Color.red, lineWidth: 2)
                        }
                    }

                Text(entry.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2, reservesSpace: true)
                    .cardCaptionAlignment()
                Text(showPageCount ? "Page \(entry.page) · \(progress.total) \(progress.total == 1 ? "page" : "pages")" : "Page \(entry.page)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .cardCaptionAlignment()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointingHandCursor()
        .help(entry.name)
        .task(id: Request(url: entry.url, pixels: pixels)) {
            cg = cache.preview(entry.url, pixels: pixels)
            guard !Task.isCancelled else { return }
            let result = await cache.thumbnail(for: entry.url, maxPixel: pixels)
            guard !Task.isCancelled else { return }
            cg = result
        }
    }
}
