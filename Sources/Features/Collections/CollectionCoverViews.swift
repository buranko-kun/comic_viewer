import SwiftUI
import AppKit
import CoreGraphics
import CoreServices
import ImageIO
import UniformTypeIdentifiers

struct CollectionCover: View {
    @Environment(LibraryModel.self) private var library
    let item: CollectionItem

    private var placeholderIcon: String {
        switch item.kind {
        case .library: return "book.closed"
        case .online: return "globe"
        }
    }

    @ViewBuilder var body: some View {
        if let filename = RemoteCoverArtworkStore.shared.cover(for: item) {
            CustomCoverImage(filename: filename, comicKey: item.comicReadingKey) { originalCover }
        } else { originalCover }
    }

    @ViewBuilder private var originalCover: some View {
        if let remote = item.remoteComic {
            PluginComicCover(comic: remote)
        } else { legacyCover }
    }

    @ViewBuilder private var legacyCover: some View {
        let source = item.kind == .library ? item.path.map { URL(fileURLWithPath: $0) } : nil
        let card = ThumbnailCache.Card(kind: .collection, source: source,
                                       cover: item.cover.flatMap(URL.init(string:)),
                                       revision: library.coverRevision, pixels: 320)
        CachedCover(cache: .shared, card: card) { cg in
            if let cg {
                CroppedCoverImage(image: cg, comicKey: item.comicReadingKey)
            } else {
                Image(systemName: placeholderIcon).font(.largeTitle).foregroundStyle(.white.opacity(0.4))
            }
        }
    }
}

/// Online series use the same chosen artwork in Collections and the source catalogue.
@MainActor @Observable
final class RemoteCoverArtworkStore {
    static let shared = RemoteCoverArtworkStore()
    private var covers: [String: String]
    private let fileURL: URL
    init(fileURL: URL = CentralStore.baseDir.appendingPathComponent("custom-remote-covers.json")) {
        self.fileURL = fileURL
        covers = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    static func key(for item: CollectionItem) -> String {
        (item.savedPluginID ?? item.source ?? "online") + "|" + (item.page ?? item.id)
    }
    func cover(for item: CollectionItem) -> String? { covers[Self.key(for: item)] }
    func set(_ filename: String?, for item: CollectionItem) throws {
        var updated = covers
        updated[Self.key(for: item)] = filename
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        covers = updated
    }
}

/// User-selected artwork is copied once; grids only decode this small, stable image.
enum CoverArtwork {
    static var directory: URL { CentralStore.baseDir.appendingPathComponent("custom-covers", isDirectory: true) }
    static func url(for filename: String) -> URL { directory.appendingPathComponent(URL(fileURLWithPath: filename).lastPathComponent) }

    static func save(_ image: CGImage, directory: URL = directory) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = UUID().uuidString + ".jpg"
        let file = directory.appendingPathComponent(filename)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: file)
            throw CocoaError(.fileWriteUnknown)
        }
        return filename
    }
}

struct CustomCoverImage<Fallback: View>: View {
    let filename: String
    var comicKey: String? = nil
    @ViewBuilder var fallback: () -> Fallback
    @State private var result: (String, CGImage?)?
    var body: some View {
        let url = CoverArtwork.url(for: filename)
        Group {
            if let image = result?.0 == filename ? result?.1 : ThumbnailCache.shared.preview(url, pixels: 500) {
                CroppedCoverImage(image: image, comicKey: comicKey)
            } else if result?.0 == filename { fallback() }
            else { Color.clear }
        }
        .task(id: filename) {
            let image = await ThumbnailCache.shared.thumbnail(for: url, maxPixel: 500)
            guard !Task.isCancelled else { return }
            result = (filename, image)
        }
        .onDisappear { result = nil }
    }
}

struct CoverPickerCandidate: Identifiable, Hashable {
    var item: CollectionItem
    var pageKey: String? = nil
    var entryID: String? = nil
    var id: String { entryID ?? (item.id + "|" + (pageKey ?? "")) }

    @MainActor static func issueChoices(in item: CollectionItem,
        plugins: [SourcePlugin]? = nil,
        catalog: (SourcePlugin, URL) async throws -> RemoteCatalog = { try await SourcePluginRuntime.shared.catalog(plugin: $0, at: $1) }
    ) async throws -> [Self] {
        let plugins = plugins ?? SourcePluginStore.shared.plugins
        guard let id = item.openingPluginID(in: plugins), let plugin = plugins.first(where: { $0.id == id }), plugin.enabled, plugin.capabilities?.contains("read") == true,
              let page = item.page.flatMap({ SourcePluginContract.httpURL($0) }) else {
            throw SourcePluginRuntime.PluginError.invalidPlugin("Enable this comic's source to browse its issue covers, or choose an image from your Mac.")
        }
        var result: [Self] = []
        var next: URL? = page
        var visited = Set<URL>()
        while let url = next, visited.insert(url).inserted {
            try Task.checkCancellation()
            let batch = try await catalog(plugin, url)
            result += batch.comics.map { Self(item: CollectionItem(remote: $0)) }
            next = batch.continuationURL
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    @MainActor static func folderContents(at folder: URL, library: LibraryModel) -> (folders: [LibraryGroup], books: [Self]) {
        let listing = library.entries(at: folder, hideEmptyFolders: true)
        return (listing.groups, ComicTitleSort.ordered(listing.comics).map { Self(item: CollectionItem(library: $0)) })
    }

    @MainActor static func items(in collection: Collection) -> [Self] {
        guard let order = collection.readingOrder else { return collection.items.map { Self(item: $0) } }
        var seen = Set<String>()
        return order.compactMap { entry in
            guard let path = entry.comicPath else { return nil }
            let item = CollectionItem(library: ReadingListSupport.comic(at: path))
            guard seen.insert(item.id).inserted else { return nil }
            return Self(item: item)
        }
    }

    /// Only inspect a book when the user asks for its chapters. Never extract the entire archive.
    static func chapters(in item: CollectionItem) async -> [Self] {
        guard let path = item.path else { return [] }
        guard !Task.isCancelled else { return [] }
        let url = URL(fileURLWithPath: path)
        let archive = ArchiveExtractor.isArchive(url)
        let keys: [String]
        if archive {
            guard let listing = ArchiveExtractor.list(url) else { return [Self]() }
            keys = listing.entries.filter { SupportedTypes.isSupported(URL(fileURLWithPath: $0)) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } else {
            keys = FileScanner.scan(url).map { LibraryModel.chapterKey($0, folder: url) }
        }
        guard !Task.isCancelled else { return [] }
        let state = CentralStore.loadState(forKey: CentralStore.key(for: url))
        let info = archive ? ComicInfo.load(fromArchive: url) : ComicInfo.load(fromFolder: url)
        let bookmarks = Dictionary((info?.bookmarks ?? []).map { ($0.imageIndex, $0.name) }, uniquingKeysWith: { first, _ in first })
        let manual = Set(state?.chapters ?? [])
        var ordinal = 0
        return keys.enumerated().compactMap { index, key in
            let leaf = URL(fileURLWithPath: key).lastPathComponent
            guard manual.contains(key) || manual.contains(leaf) || bookmarks[index] != nil else { return nil }
            ordinal += 1
            var chapter = item
            chapter.title = state?.chapterNames[key] ?? state?.chapterNames[leaf] ?? bookmarks[index] ?? "Chapter \(ordinal)"
            return Self(item: chapter, pageKey: key)
        }
    }

    private var localCard: ThumbnailCache.Card? {
        guard let path = item.path else { return nil }
        return ThumbnailCache.Card(kind: .picker, source: URL(fileURLWithPath: path),
                                   cover: nil, revision: 0, pixels: 500, pageKey: pageKey)
    }

    @MainActor var preview: CGImage? {
        if let localCard { return ThumbnailCache.shared.preview(localCard) }
        if let remote = item.remoteComic {
            if let entry = OfflineComicStore.shared.entry(for: remote),
               let url = OfflineComicStore.shared.coverURL(for: entry) {
                return ThumbnailCache.shared.preview(url, pixels: 500)
            }
            if remote.canRead, let id = remote.sourceID,
               let plugin = SourcePluginStore.shared.plugin(id: id), plugin.enabled,
               plugin.capabilities?.contains("first-page-covers") == true {
                guard let url = remote.pageURL,
                      let request = PluginIssueCoverCache.shared.remembered(key: PluginIssueCoverCache.key(plugin: plugin, url: url))
                else { return nil }
                return RemoteImageCache.shared.preview(key: request.cacheKey(maxPixel: 500))
            }
            if let request = remote.coverRequest {
                return RemoteImageCache.shared.preview(key: request.cacheKey(maxPixel: 500))
            }
        }
        guard let url = item.cover.flatMap(URL.init(string:)) else { return nil }
        return url.isFileURL ? ThumbnailCache.shared.preview(url, pixels: 500)
                             : RemoteImageCache.shared.preview(url, pixels: 500)
    }

    @MainActor func image() async -> CGImage? {
        if let localCard, let image = await ThumbnailCache.shared.cover(localCard) { return image }
        guard !Task.isCancelled else { return nil }
        if let remote = item.remoteComic, let entry = OfflineComicStore.shared.entry(for: remote),
           let cover = OfflineComicStore.shared.coverURL(for: entry) {
            return await ThumbnailCache.shared.thumbnail(for: cover, maxPixel: 500)
        }
        if let comic = item.remoteComic, comic.canRead,
               let id = comic.sourceID, let plugin = SourcePluginStore.shared.plugin(id: id), plugin.enabled,
               plugin.capabilities?.contains("first-page-covers") == true,
               let cover = try? await SourcePluginRuntime.shared.issueCover(for: plugin, comic: comic),
               let image = await RemoteImageCache.shared.image(for: cover, maxPixel: 500) { return image }
        if let request = item.remoteComic?.coverRequest {
            return await RemoteImageCache.shared.image(for: request, maxPixel: 500)
        }
        if let cover = item.cover.flatMap(URL.init(string:)) {
            return cover.isFileURL ? await ThumbnailCache.shared.thumbnail(for: cover, maxPixel: 500)
                : await RemoteImageCache.shared.image(for: cover, maxPixel: 500)
        }
        return nil
    }
}

private struct CoverPickerThumbnail: View {
    let candidate: CoverPickerCandidate
    @State private var loaded: (String, CGImage)?
    var body: some View {
        CoverTile {
            if let image = loaded?.0 == candidate.id ? loaded?.1 : candidate.preview { CroppedCoverImage(image: image, comicKey: candidate.item.comicReadingKey) }
            else { Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary) }
        }
        .task(id: candidate.id) {
            if candidate.preview == nil {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
            let result = await candidate.image()
            guard !Task.isCancelled else { return }
            if let result { loaded = (candidate.id, result) }
        }
        .onDisappear { loaded = nil }
    }
}

struct CoverPickerSheet: View {
    let title: String
    let candidates: [CoverPickerCandidate]
    let apply: (String?) throws -> Void
    var initialBook: CollectionItem? = nil
    var localFolder: URL? = nil
    @Environment(LibraryModel.self) private var library
    @State private var folderPath: [URL] = []
    @Environment(\.dismiss) private var dismiss
    @State private var book: CollectionItem?
    @State private var issues: [CoverPickerCandidate] = []
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?
    private var currentFolder: URL? { folderPath.last ?? localFolder }
    private var folders: [LibraryGroup] {
        guard let currentFolder else { return [] }
        return CoverPickerCandidate.folderContents(at: currentFolder, library: library).folders
    }
    private var displayed: [CoverPickerCandidate] {
        if book != nil { return issues }
        if let currentFolder {
            return CoverPickerCandidate.folderContents(at: currentFolder, library: library).books
        }
        return candidates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose cover").font(.title2.weight(.semibold))
            Text(book?.title ?? folderPath.last?.lastPathComponent ?? title).foregroundStyle(.secondary).lineLimit(1)
            if !folderPath.isEmpty {
                Button("Back") { folderPath.removeLast() }
            } else if book != nil { Button("Back to books") { book = nil; issues = [] } }
            if loading || saving { ProgressView(saving ? "Saving cover…" : "Loading issues…") }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 170))], alignment: .leading, spacing: 20) {
                    ForEach(folders) { folder in
                        Button { folderPath.append(folder.url) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverTile {
                                    Image(systemName: "folder.fill").font(.system(size: 48))
                                        .foregroundStyle(.secondary)
                                }
                                Text(folder.name).font(.caption).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open folder \(folder.name)")
                    }
                    ForEach(displayed) { candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            Button { Task { await choose(candidate) } } label: { CoverPickerThumbnail(candidate: candidate) }
                                .buttonStyle(.plain).help("Use \(candidate.item.title) as cover")
                                .accessibilityLabel("Use \(candidate.item.title) as cover")
                            Text(candidate.item.title).font(.caption).lineLimit(2)
                            if book == nil, candidate.item.kind == .online, candidate.item.remoteComic?.canRead != true {
                                Button("Issues…") { book = candidate.item }.font(.caption)
                            }
                        }
                    }
                }
                if displayed.isEmpty && folders.isEmpty && !loading {
                    Text(book == nil ? "There are no books to choose from here." : "No issue covers were returned by this source.")
                        .foregroundStyle(.secondary).padding(.vertical, 32)
                }
            }
            .id(currentFolder?.path ?? book?.id ?? "books")
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            Divider()
            HStack {
                Button("Use automatic cover") { do { try apply(nil); dismiss() } catch { self.error = error.localizedDescription } }
                Button("Choose image…") { Task { await chooseImage() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 720, height: 620).disabled(saving)
        .onAppear { if let initialBook, book == nil { book = initialBook } }
        .task(id: book?.id) {
            guard let book else { loading = false; return }
            loading = true; error = nil
            do {
                let result = try await CoverPickerCandidate.issueChoices(in: book)
                guard !Task.isCancelled else { return }
                issues = result; loading = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription; loading = false
            }
        }
    }

    private func choose(_ candidate: CoverPickerCandidate) async {
        saving = true; error = nil
        defer { saving = false }
        guard let image = await candidate.image() else { error = "This cover could not be loaded. Try another book or choose an image."; return }
        await save(image)
    }

    private func chooseImage() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]; panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saving = true; error = nil
        defer { saving = false }
        guard let image = await ThumbnailCache.shared.thumbnail(for: url, maxPixel: 500) else {
            error = "This image could not be loaded."; return
        }
        await save(image)
    }

    private func save(_ image: CGImage) async {
        do {
            let filename = try await Task.detached(priority: .utility) { try CoverArtwork.save(image) }.value
            do { try apply(filename) }
            catch { try? FileManager.default.removeItem(at: CoverArtwork.url(for: filename)); throw error }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct RemoteCoverPickerSheet: View {
    let item: CollectionItem
    var body: some View {
        CoverPickerSheet(title: item.title, candidates: [CoverPickerCandidate(item: item)], apply: {
            try RemoteCoverArtworkStore.shared.set($0, for: item)
        }, initialBook: item.remoteComic?.opensCatalog == true ? item : nil)
    }
}

/// Download state stays visible after queue cleanup and app restarts. Ready labels do not
/// intercept clicks, so the cover keeps its normal read/choose-book action.
