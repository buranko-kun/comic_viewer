import Foundation

/// Resolves bookmarks and manual markers using the library's own state directory.
struct LibraryChapterResolver: Sendable {
    let readingState: LibraryReadingState

    private func pages(of comic: Comic) async -> (folder: URL, images: [URL])? {
        let folder: URL
        if comic.isArchive {
            guard let dir = await extractedDir(for: comic.url) else { return nil }
            folder = dir
        } else { folder = comic.url }
        guard !Task.isCancelled else { return nil }
        return (folder, comic.isArchive ? FileScanner.scanRecursive(folder) : FileScanner.scan(folder))
    }

    func readingListPages(of comic: Comic) async -> [URL] {
        await pages(of: comic)?.images ?? []
    }

    func resolveChapters(of comic: Comic) async -> [ChapterRef] {
        guard let result = await pages(of: comic), !Task.isCancelled else { return [] }
        return buildChapters(images: result.images, folder: result.folder, comicKey: comic.readingKey)
    }

    /// The chapter refs for a folder comic (synchronous; archives return [] — use `resolveChapters`).
    func chapters(of comic: Comic) -> [ChapterRef] {
        guard !comic.isArchive else { return [] }
        return buildChapters(images: FileScanner.scan(comic.url), folder: comic.url,
                                  comicKey: comic.readingKey)
    }

    /// Build ChapterRefs from a page list: pages that are manual chapters or ComicInfo bookmarks.
    /// Manual chapters carry their stored `key` (for rename/delete) and a user name (from
    /// `chapterNames`), falling back to the bookmark name / "Chapter N".
    private func buildChapters(images: [URL], folder: URL, comicKey: String) -> [ChapterRef] {
        guard !images.isEmpty else { return [] }
        let state = readingState.load(forKey: comicKey)
        let manual = Set(state?.chapters ?? [])
        let names = state?.chapterNames ?? [:]
        let bookmarks = LibraryChapterKeys.bookmarkFilenames(ComicInfo.load(fromFolder: folder), images: images)
        guard !manual.isEmpty || !bookmarks.isEmpty else { return [] }

        var ordinal = 0
        return images.enumerated().compactMap { idx, url in
            let file = url.lastPathComponent
            // Match manual chapters by the relative key (new scheme) or the bare filename (legacy
            // states) — pages nested in a subfolder key as `<sub>/<file>`, not `<file>`.
            let key = LibraryChapterKeys.chapterKey(url, folder: folder)
            let isManual = manual.contains(key) || manual.contains(file)
            guard isManual || bookmarks[file] != nil else { return nil }
            ordinal += 1
            // Prefer a user name (keyed by relative key or legacy filename), then the bookmark name.
            let name = names[key] ?? names[file] ?? bookmarks[file]
            // The key we persist under: the relative key if that's what's stored, else the filename.
            let storedKey = manual.contains(key) ? key : (manual.contains(file) ? file : key)
            return ChapterRef(ordinal: ordinal, page: idx + 1, index: idx, url: url,
                              name: name, key: storedKey, isManual: isManual)
        }
    }

    // MARK: - Archive sessions

    /// Resolve an archive through the shared session manager. If the reader already opened the
    /// archive in streamed mode, the manager waits for its background fill and reuses that directory
    /// instead of extracting a second copy.
    private func extractedDir(for archive: URL) async -> URL? {
        await ArchiveSessionManager.shared.extractFully(for: archive)?.dir
    }
}

extension LibraryModel {
    private var chapterResolver: LibraryChapterResolver { LibraryChapterResolver(readingState: readingState) }

    func readingListPages(of comic: Comic) async -> [URL] {
        await chapterResolver.readingListPages(of: comic)
    }

    func resolveChapters(of comic: Comic) async -> [ChapterRef] {
        await chapterResolver.resolveChapters(of: comic)
    }

    func chapters(of comic: Comic) -> [ChapterRef] { chapterResolver.chapters(of: comic) }

    nonisolated static func chapterKey(_ url: URL, folder: URL) -> String {
        LibraryChapterKeys.chapterKey(url, folder: folder)
    }

    /// Rename a manual chapter in a comic's saved state (empty clears the custom name). No effect on
    /// ComicInfo bookmarks (they have no state entry). Returns true if the state changed.
    @discardableResult
    nonisolated static func renameChapter(comicKey: String, key: String, to name: String) -> Bool {
        ComicStateFiles.transaction(at: CentralStore.stateURL(for: comicKey)) {
            guard var st = CentralStore.loadState(forKey: comicKey), st.chapters.contains(key) else { return false }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { st.chapterNames[key] = nil } else { st.chapterNames[key] = trimmed }
            writeState(st, comicKey: comicKey)
            return true
        }
    }

    /// Remove a manual chapter marker (and its name) from a comic's saved state.
    @discardableResult
    nonisolated static func deleteChapter(comicKey: String, key: String) -> Bool {
        ComicStateFiles.transaction(at: CentralStore.stateURL(for: comicKey)) {
            guard var st = CentralStore.loadState(forKey: comicKey) else { return false }
            st.chapters.removeAll { $0 == key }
            st.chapterNames[key] = nil
            writeState(st, comicKey: comicKey)
            return true
        }
    }

    private nonisolated static func writeState(_ state: ComicState, comicKey: String) {
        try? LibraryReadingState().save(state, forKey: comicKey)
    }
}
