import Foundation

/// Filesystem discovery and staged relocation. Only LibraryModel publishes the results.
struct LibraryScanner: Sendable {
    let readingState: LibraryReadingState

    struct TrackedScan: Sendable {
        let snapshot: (comics: [Comic], children: [String: [URL]])
        let index: LibraryLocationIndex
        let moves: [LibraryLocationMove]
        let state: LibraryStateRelocation
        let errors: [String]
    }

    func scanTrackedLibrary(_ roots: [URL], indexURL: URL?) -> TrackedScan {
        guard indexURL != nil else { return TrackedScan(snapshot: scanLibrary(roots), index: .init(), moves: [], state: .init(), errors: []) }
        var index = LibraryLocationIndex.load(indexURL)
        let previous = Dictionary(grouping: index.locations.keys, by: { index.locations[$0]!.identity })
        let resolvedRoots = roots.map { index.resolvedRoot($0) }
        let rootPaths = Set(resolvedRoots.map { $0.standardizedFileURL.path })
        var moves: [LibraryLocationMove] = []
        var state = LibraryStateRelocation()
        var errors: [String] = []
        var observed: [URL] = []
        let firstSnapshot = scanLibrary(resolvedRoots) { url in
            guard let identity = LibraryLocationIndex.identity(url) else { return }
            if let candidates = previous[identity], candidates.count == 1 {
                let original = candidates[0]
                let oldPath = moves.reduce(original) { path, move in
                    LibraryPaths.relocatedPath(path, from: move.source.path, to: move.destination.path) ?? path
                }
                if oldPath != url.standardizedFileURL.path && LibraryLocationIndex.identity(URL(fileURLWithPath: oldPath)) != identity {
                    let old = URL(fileURLWithPath: oldPath)
                    do {
                        let staged = try LibraryStateRelocation.stage(from: old, to: url, knownPaths: Array(index.locations.keys))
                        do { _ = try LibraryStateRelocation.moveSidecar(from: old, to: url) }
                        catch { staged.rollback(); throw error }
                        state.files += staged.files
                        moves.append(LibraryLocationMove(source: old, destination: url))
                        index.remap(from: old, to: url)
                    } catch { errors.append(error.localizedDescription); return }
                }
            }
            observed.append(url)
        }
        for url in observed { index.register(url, root: rootPaths.contains(url.standardizedFileURL.path)) }
        return TrackedScan(snapshot: firstSnapshot, index: index, moves: moves, state: state, errors: errors)
    }

    func scanLibrary(_ roots: [URL], onLocation: (URL) -> Void = { _ in }) -> (comics: [Comic], children: [String: [URL]]) {
        var children: [String: [URL]] = [:]
        var out: [Comic] = []
        var seen = Set<String>()
        for root in roots {
            let scanned = scanRoot(root, onLocation: onLocation) { directory, subdirs in children[directory.standardizedFileURL.path] = subdirs }
            for comic in scanned where seen.insert(comic.url.path).inserted {
                out.append(comic)
            }
        }
        return (out, children)
    }

    private func scanRoot(_ root: URL, onLocation: (URL) -> Void, onDirectory: (URL, [URL]) -> Void) -> [Comic] {
        let fm = FileManager.default
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var comics: [Comic] = []

        func series(for url: URL) -> String {
            let comps = url.standardizedFileURL.pathComponents
            return comps.count > rootDepth ? comps[rootDepth] : root.lastPathComponent
        }

        func walk(_ dir: URL) {
            onLocation(dir)
            let children = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            var subdirs: [URL] = []
            var images: [URL] = []
            for child in children {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    subdirs.append(child)
                } else if SupportedTypes.isSupported(child) {
                    images.append(child.standardizedFileURL)
                } else if ArchiveExtractor.isArchive(child) {
                    onLocation(child)
                    comics.append(makeArchiveComic(child, series: series(for: child)))
                } else if Self.isWebComic(child) {
                    onLocation(child)
                    comics.append(makeRemoteComic(child, series: series(for: child)))
                } else if Self.isWebSeries(child) {
                    onLocation(child)
                    comics.append(contentsOf: makeSeriesComics(child))
                }
            }
            onDirectory(dir, subdirs)
            if !images.isEmpty {
                comics.append(makeFolderComic(dir, images: images, series: series(for: dir)))
            }
            for sub in subdirs { walk(sub) }
        }

        walk(root.standardizedFileURL)
        return comics
    }

    /// A `.webcomic.json` descriptor: `{ "title": "...", "pages": ["https://…", …] }`. Its pages
    /// are remote image URLs streamed on demand — nothing but this tiny file lives on disk.
    static func isWebComic(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".webcomic.json")
    }

    /// A `.webseries.json` descriptor → one comic per issue, pages auto-probed at read time.
    static func isWebSeries(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".webseries.json")
    }

    /// Display name for a library folder/level: a web series' title from its descriptor, else the
    /// cleaned folder name. Used by the toolbars so a series never shows its raw `.webseries.json`.
    static func displayName(for url: URL) -> String {
        if isWebSeries(url), let t = WebComic.seriesTitle(url) { return t }
        return TitleCleaner.clean(url.lastPathComponent)
    }

    private func makeSeriesComics(_ file: URL) -> [Comic] {
        guard let loaded = WebComic.loadSeries(file) else { return [] }
        return loaded.issues.map { issue in
            // Synthetic per-issue URL (unique id + state key); never opened as a real file.
            let url = file.appendingPathComponent(String(issue.number))
            var progress: ComicProgress?
            if let st = readingState.load(forKey: CentralStore.key(for: url)),
               let li = st.lastIndex, let ct = st.pageCount, ct > 0 {
                progress = ComicProgress(page: li + 1, count: ct)
            }
            // Fixed page count (`pagesPerIssue`) → generate the full list up front, no probing.
            if let count = issue.fixedCount, count > 0 {
                let pages = (1...count).compactMap { n in
                    URL(string: issue.pageTemplate.replacingOccurrences(
                        of: "{page}", with: String(format: "%0\(max(0, issue.pagePad))d", n)))
                }
                return Comic(url: url, series: loaded.series, isArchive: false, coverURL: issue.cover,
                             pageCount: pages.count, progress: progress, chapterCount: 0,
                             metaTitle: issue.title, tooltip: "Streamed from the web",
                             remotePages: pages)
            }
            return Comic(url: url, series: loaded.series, isArchive: false, coverURL: issue.cover,
                         pageCount: 0, progress: progress, chapterCount: 0,
                         metaTitle: issue.title, tooltip: "Streamed from the web",
                         remotePageTemplate: issue.pageTemplate, remotePagePad: issue.pagePad,
                         remotePageHint: issue.pageHint)
        }
    }

    private func makeRemoteComic(_ file: URL, series: String) -> Comic {
        let loaded = WebComic.load(file)
        let pages = loaded?.pages ?? []
        let title = loaded?.title ?? file.lastPathComponent
            .replacingOccurrences(of: ".webcomic.json", with: "", options: .caseInsensitive)
        var progress: ComicProgress?
        if let st = readingState.load(forKey: CentralStore.key(for: file)),
           let li = st.lastIndex, let ct = st.pageCount, ct > 0 {
            progress = ComicProgress(page: li + 1, count: ct)
        }
        return Comic(url: file, series: series, isArchive: false, coverURL: pages.first,
                     pageCount: pages.count, progress: progress, chapterCount: 0,
                     metaTitle: title, tooltip: "Streamed from the web", remotePages: pages)
    }

    private func makeFolderComic(_ dir: URL, images: [URL], series: String) -> Comic {
        let sorted = FileScanner.sorted(images)
        // Match chapter/resume keys by the relative path (mirrors `AppModel.pageKey`) so pages nested
        // in a subfolder resolve; keep the bare filename too for legacy states saved by filename.
        let present = Set(sorted.flatMap { [LibraryChapterKeys.chapterKey($0, folder: dir), $0.lastPathComponent] })
        let info = ComicInfo.load(fromFolder: dir)

        var progress: ComicProgress?
        var manual: Set<String> = []
        if let st = readingState.load(forKey: CentralStore.key(for: dir)) {
            if let lp = st.lastPage,
               let idx = sorted.firstIndex(where: { LibraryChapterKeys.chapterKey($0, folder: dir) == lp || $0.lastPathComponent == lp }) {
                progress = ComicProgress(page: idx + 1, count: sorted.count)
            }
            manual = Set(st.chapters).intersection(present)
        }
        // Chapter count = manual chapters ∪ ComicInfo bookmarks that resolve to a page.
        let bookmarkFiles = LibraryChapterKeys.bookmarkFilenames(info, images: sorted)
        let chapterCount = manual.union(bookmarkFiles.keys).count

        return Comic(url: dir, series: series, isArchive: false, coverURL: sorted.first,
                     pageCount: sorted.count, progress: progress, chapterCount: chapterCount,
                     metaTitle: info?.displayTitle, tooltip: info?.tooltip)
    }

    private func makeArchiveComic(_ file: URL, series: String) -> Comic {
        // Archives aren't extracted at scan time; the saved index/count (written while reading)
        // gives real progress. Older states without it fall back to "opened" (page 0).
        var progress: ComicProgress?
        var chapterCount = 0
        if let st = readingState.load(forKey: CentralStore.key(for: file)) {
            if st.lastPage != nil {
                if let idx = st.lastIndex, let count = st.pageCount, count > 0 {
                    progress = ComicProgress(page: idx + 1, count: count)
                } else {
                    progress = ComicProgress(page: 0, count: 0)
                }
            }
            // Manual chapters are saved centrally (by filename), so we can surface a count without
            // extracting. Bookmarks embedded in the archive's ComicInfo.xml still need opening.
            chapterCount = st.chapters.count
        }
        return Comic(url: file, series: series, isArchive: true, coverURL: nil,
                     pageCount: 0, progress: progress, chapterCount: chapterCount,
                     metaTitle: nil, tooltip: nil)
    }
}

/// Shared by discovery and chapter resolution, including legacy filename matching.
enum LibraryChapterKeys {
    /// A page's chapter key: its path **relative to `folder`** (mirrors `AppModel.pageKey`), so a
    /// page nested in a subfolder inside the archive/folder keys as `<sub>/<file>.jpg`, not just the
    /// filename. Manual chapters are saved with this key, so matching must use it too.
    static func chapterKey(_ url: URL, folder: URL) -> String {
        let base = folder.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }

    /// Map ComicInfo bookmarks to `filename → name` for pages that exist in `images`.
    static func bookmarkFilenames(_ info: ComicInfo?, images: [URL]) -> [String: String] {
        guard let info else { return [:] }
        var out: [String: String] = [:]
        for b in info.bookmarks where images.indices.contains(b.imageIndex) {
            out[images[b.imageIndex].lastPathComponent] = b.name
        }
        return out
    }
}
