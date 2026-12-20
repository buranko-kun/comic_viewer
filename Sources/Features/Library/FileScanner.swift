import Foundation

/// Filesystem helpers shared by the reader, source opener and local server.
enum FileScanner {
    /// Find individual archives and image books without opening or extracting the archives.
    static func downloadedBooks(in folder: URL) -> [URL] {
        guard let entries = FileManager.default.enumerator(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var archives: [URL] = []
        var imageFolders = Set<URL>()
        var directImageCounts: [URL: Int] = [:]
        for case let url as URL in entries {
            if Task.isCancelled { return [] }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if ArchiveExtractor.isArchive(url) || LibraryModel.isWebComic(url) { archives.append(url.standardizedFileURL) }
            else if SupportedTypes.isSupported(url) {
                let parent = url.deletingLastPathComponent().standardizedFileURL
                imageFolders.insert(parent)
                directImageCounts[parent, default: 0] += 1
            }
        }
        // Artwork beside archives is a wrapper cover, rather than another book.
        let imageBooks = imageFolders.filter { directory in
            !archives.contains { $0.path.hasPrefix(directory.path + "/") }
        }
        let books = imageBooks.filter { directory in
            // A single image beside child image-books is usually wrapper artwork. Keep the
            // child books discoverable instead of auto-opening the wrapper as a one-page comic.
            let hasImageBookDescendant = imageBooks.contains {
                $0 != directory && $0.path.hasPrefix(directory.path + "/")
            }
            if hasImageBookDescendant && directImageCounts[directory, default: 0] <= 1 { return false }

            // When a parent has multiple real pages, treat nested image directories as chapter
            // subdivisions of that book. A cover-only parent above was already discarded.
            return !imageBooks.contains { ancestor in
                ancestor != directory && directory.path.hasPrefix(ancestor.path + "/")
                    && directImageCounts[ancestor, default: 0] > 1
            }
        }
        return sorted(archives + books)
    }

    /// Downloads may unpack to a wrapper containing one comic archive rather than page images.
    /// Only collapse a wrapper when its contents identify a single book unambiguously.
    static func soleArchive(in folder: URL) -> URL? {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let entries = FileManager.default.enumerator(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return nil }
        var archive: URL?
        for case let url as URL in entries {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if SupportedTypes.isSupported(url) { return nil }
            if ArchiveExtractor.isArchive(url) {
                guard archive == nil else { return nil }
                archive = url
            }
        }
        return archive
    }

    // Stay in the view's task so cancellation reaches the directory walk.
    static func coverPages(in folder: URL) async -> [URL] {
        scan(folder, cancelled: { Task.isCancelled })
    }

    static func scan(_ folder: URL) -> [URL] {
        scan(folder, cancelled: { false })
    }

    private static func scan(_ folder: URL, cancelled: () -> Bool) -> [URL] {
        guard !cancelled() else { return [] }
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )) ?? []
        var pages: [URL] = []
        for url in urls {
            guard !cancelled() else { return [] }
            if SupportedTypes.isSupported(url),
               ArchiveExtractor.containedURL(url.lastPathComponent, under: folder, requireFile: true) != nil {
                pages.append(url.standardizedFileURL)
            }
        }
        return sorted(pages)
    }

    static func sorted(_ urls: [URL]) -> [URL] {
        urls.enumerated().map { (url: $0.element, name: $0.element.lastPathComponent, index: $0.offset) }
            .sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.index < $1.index : comparison == .orderedAscending
            }.map(\.url)
    }

    /// All supported images anywhere under a directory, ordered by full path.
    static func scanRecursive(_ dir: URL) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        if let e = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for case let u as URL in e where SupportedTypes.isSupported(u) {
                let root = dir.standardizedFileURL.path
                let relative = String(u.standardizedFileURL.path.dropFirst(root.count + 1))
                if ArchiveExtractor.containedURL(relative, under: dir, requireFile: true) != nil {
                    out.append(u.standardizedFileURL)
                }
            }
        }
        return out.map { (url: $0, path: $0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }.map(\.url)
    }
}
