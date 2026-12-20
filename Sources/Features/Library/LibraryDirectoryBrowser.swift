import Foundation

/// A per-library cache of physical listings. Filtered results never enter the cache.
@MainActor
final class LibraryDirectoryBrowser {
    var index: LibraryDirectoryIndex?
    private var listingCache: [String: (groups: [LibraryGroup], comics: [Comic])] = [:]

    func adjacentIssue(to current: Comic, offset: Int, folders: [URL], comics: [Comic]) -> Comic? {
        let parent = current.url.deletingLastPathComponent().standardizedFileURL
        guard LibraryIssueNavigation.isSeriesFolder(parent, roots: folders) else { return nil }
        let siblings: [Comic]
        if current.url.isFileURL, let directoryIndex = self.index {
            siblings = directoryIndex.entries(at: parent).comics
        } else {
            siblings = ComicTitleSort.ordered(comics.filter {
                $0.url.deletingLastPathComponent().standardizedFileURL == parent
            })
        }
        let key = current.readingKey
        guard let index = siblings.firstIndex(where: { $0.readingKey == key }) else { return nil }
        let target = index + offset
        return siblings.indices.contains(target) ? siblings[target] : nil
    }

    func invalidate() {
        listingCache.removeAll()
        index = nil
    }

    /// What to show at a library location, mirroring the folder tree: `nil` is home (the
    /// configured roots' contents), otherwise the contents of `dir`. A comic sitting directly
    /// in the location is an issue card; a comic living deeper contributes to a sub-folder
    /// **group** card you drill into. This makes nesting (e.g. `Deadpool/<series>/<issues>`)
    /// navigate level-by-level instead of collapsing into one flat list.
    /// Skip a non-root container that has no books and only one populated child.
    /// Resolve against the complete library, so filtering never hides a meaningful branch.
    func entries(at dir: URL?, folders: [URL], comics: [Comic], children: [String: [URL]], matching candidates: [Comic]? = nil, hideEmptyFolders: Bool = false) -> (groups: [LibraryGroup], comics: [Comic]) {
        func rawEntries(at location: URL?, matching subset: [Comic]? = nil) -> (groups: [LibraryGroup], comics: [Comic]) {
            physicalEntries(at: location, matching: subset, folders: folders, comics: comics, children: children)
        }
        var directory = dir?.standardizedFileURL
        var result = rawEntries(at: directory)
        var visited = Set<URL>()
        while result.comics.isEmpty, result.groups.count == 1,
              let current = directory, !folders.contains(where: { $0.standardizedFileURL == current }),
              visited.insert(current).inserted,
              let child = result.groups.first, child.count > 0, child.title == nil,
              child.url.standardizedFileURL.path.hasPrefix(current.path + "/"),
              !folders.contains(where: { $0.standardizedFileURL == child.url.standardizedFileURL }) {
            directory = child.url.standardizedFileURL
            result = rawEntries(at: directory)
        }
        if let candidates { result = rawEntries(at: directory, matching: candidates) }
        if hideEmptyFolders { result.groups.removeAll { $0.count == 0 } }
        return result
    }

    /// Physical listings stay cached independently of presentation and search filters.
    private func physicalEntries(at dir: URL?, matching candidates: [Comic]?, folders: [URL], comics: [Comic], children: [String: [URL]]) -> (groups: [LibraryGroup], comics: [Comic]) {
        if candidates == nil, let directoryIndex = index {
            let listing = directoryIndex.entries(at: dir)
            return (listing.groups, listing.comics)
        }
        let bases = dir.map { [$0.standardizedFileURL] } ?? folders.map(\.standardizedFileURL)
        let key = dir?.standardizedFileURL.path ?? "__roots"
        if candidates == nil, let cached = listingCache[key] { return cached }
        let result = listing(bases: bases, comics: candidates ?? comics, directoryChildren: children)
        if candidates == nil { listingCache[key] = result }
        return result
    }

    /// List the immediate groups + comics directly under `bases` (no chain-skipping).
    private func listing(bases: [URL], comics: [Comic], directoryChildren: [String: [URL]]) -> (groups: [LibraryGroup], comics: [Comic]) {
        var groupComics: [URL: [Comic]] = [:]
        var direct: [Comic] = []
        for c in comics {
            for base in bases {
                guard let rel = Self.relativeComponents(c.url, under: base) else { continue }
                if rel.count == 1 {
                    direct.append(c)
                } else {
                    groupComics[base.appendingPathComponent(rel[0]), default: []].append(c)
                }
                break
            }
        }
        var groups: [LibraryGroup] = []
        for (url, cs) in groupComics {
            let sorted = ComicTitleSort.ordered(cs)
            let folderCover = sorted.first { $0.coverURL != nil }?.coverURL
            let archiveCover = folderCover == nil ? sorted.first(where: \.isArchive)?.url : nil
            // A web series groups under its descriptor file; show its real title, not the filename.
            let title = cs.allSatisfy(\.isRemote) ? cs.first?.series : nil
            groups.append(LibraryGroup(url: url, coverURL: folderCover, coverArchive: archiveCover,
                                       count: cs.count, title: title))
        }
        let represented = Set(groups.map { $0.url.standardizedFileURL } + direct.map { $0.url.standardizedFileURL })
        var seen = represented
        for base in bases {
            let children = directoryChildren[base.standardizedFileURL.path] ?? []
            for child in children {
                guard seen.insert(child.standardizedFileURL).inserted else { continue }
                groups.append(LibraryGroup(url: child, coverURL: nil, coverArchive: nil, count: 0, title: nil))
            }
        }
        groups.sort {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.url.path < $1.url.path : comparison == .orderedAscending
        }
        return (groups, ComicTitleSort.ordered(direct))
    }

    /// `url`'s path components relative to `base`, or nil if it isn't under `base`.
    static func relativeComponents(_ url: URL, under base: URL) -> [String]? {
        let u = url.standardizedFileURL.pathComponents
        let b = base.pathComponents
        guard u.count > b.count, Array(u.prefix(b.count)) == b else { return nil }
        return Array(u.dropFirst(b.count))
    }
}
