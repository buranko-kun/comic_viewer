import Foundation

/// Prepared once per discovered library: every directory lookup is a dictionary access. The
/// builder walks path components once and sorts titles once, instead of regrouping the full
/// library every time a previously unopened folder is visited.
struct LibraryDirectoryIndex: Sendable {
    struct Listing: Sendable {
        var groups: [LibraryGroup]
        var comics: [Comic]
    }
    var directories: [String: Listing]
    var root: Listing
    let positions: [String: Int]
    let buildMilliseconds: Double

    func entries(at directory: URL?) -> Listing {
        guard let directory else { return root }
        return directories[directory.standardizedFileURL.path] ?? Listing(groups: [], comics: [])
    }
    func updating(_ comic: Comic) -> Self {
        var updated = self
        let parent = comic.url.deletingLastPathComponent().standardizedFileURL.path
        if let position = updated.directories[parent]?.comics.firstIndex(where: { $0.id == comic.id }) {
            updated.directories[parent]?.comics[position] = comic
        }
        if let position = updated.root.comics.firstIndex(where: { $0.id == comic.id }) { updated.root.comics[position] = comic }
        return updated
    }
    static func prepare(comics: [Comic], roots: [URL], children: [String: [URL]]) async -> Self? {
        guard !Task.isCancelled else { return nil }
        return build(comics: comics, roots: roots, children: children)
    }

    static func build(comics: [Comic], roots: [URL], children: [String: [URL]]) -> Self {
        let started = ReaderPerformance.now()
        final class Group {
            let url: URL
            var first: Comic?
            var cover: URL?
            var archive: URL?
            var count = 0
            var remoteOnly = true
            init(_ url: URL) { self.url = URL(fileURLWithPath: url.path) }
            func add(_ comic: Comic) {
                if first == nil { first = comic }
                if cover == nil { cover = comic.coverURL }
                if archive == nil && comic.isArchive { archive = comic.url }
                count += 1
                remoteOnly = remoteOnly && comic.isRemote
            }
            var value: LibraryGroup { LibraryGroup(url: url, coverURL: cover, coverArchive: cover == nil ? archive : nil,
                count: count, title: remoteOnly ? first?.series : nil) }
        }
        final class Bucket {
            var comics: [Comic] = []
            var groups: [String: Group] = [:]
            enum Destination {
                case direct, grouped(Group), outside
            }
            func group(for child: URL) -> Group {
                let key = child.standardizedFileURL.path
                if let existing = groups[key] { return existing }
                let group = Group(child)
                groups[key] = group
                return group
            }
            func addEmpty(_ url: URL) {
                let key = url.standardizedFileURL.path
                guard groups[key] == nil, !comics.contains(where: { $0.url.standardizedFileURL.path == key }) else { return }
                groups[key] = Group(url)
            }
            var listing: Listing {
                Listing(groups: groups.values.map(\.value).sorted {
                    let comparison = $0.name.localizedStandardCompare($1.name)
                    return comparison == .orderedSame ? $0.url.path < $1.url.path : comparison == .orderedAscending
                }, comics: comics)
            }
        }
        var buckets: [String: Bucket] = [:]
        let root = Bucket()
        let bases = roots.map(\.standardizedFileURL)
        // Resolve each folder's ancestors once, retaining title order for cover selection.
        var ancestors: [String: [Group]] = [:]
        var destinations: [String: Bucket.Destination] = [:]
        for comic in ComicTitleSort.ordered(comics) {
            let url = comic.url.standardizedFileURL
            let folder = url.deletingLastPathComponent()
            let path = folder.path
            if path != url.path {
                if buckets[path] == nil { buckets[path] = Bucket() }
                buckets[path]?.comics.append(comic)
                if ancestors[path] == nil {
                    var groups: [Group] = []
                    var child = folder
                    while child.path != "/" {
                        let parent = child.deletingLastPathComponent()
                        guard parent.path != child.path else { break }
                        if buckets[parent.path] == nil { buckets[parent.path] = Bucket() }
                        if let bucket = buckets[parent.path] { groups.append(bucket.group(for: child)) }
                        child = parent
                    }
                    ancestors[path] = groups
                }
                for group in ancestors[path] ?? [] { group.add(comic) }
            }
            // Siblings have the same first matching library root, including overlapping roots.
            if destinations[path] == nil {
                destinations[path] = .outside
                for base in bases {
                    let prefix = base.path == "/" ? "/" : base.path + "/"
                    guard url.path.hasPrefix(prefix) else { continue }
                    let parts = url.path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1)
                    if parts.count == 2 {
                        destinations[path] = .grouped(root.group(for: base.appendingPathComponent(String(parts[0]))))
                    } else {
                        destinations[path] = .direct
                    }
                    break
                }
            }
            switch destinations[path] {
            case .direct: root.comics.append(comic)
            case .grouped(let group): group.add(comic)
            case .outside, nil: break
            }
        }
        for (path, subdirectories) in children {
            if buckets[path] == nil { buckets[path] = Bucket() }
            for directory in subdirectories { buckets[path]?.addEmpty(directory) }
        }
        for base in bases { for directory in children[base.path] ?? [] { root.addEmpty(directory) } }
        // Preserve first-match semantics for duplicate identities in scan order.
        let positions = Dictionary(comics.enumerated().lazy.map { ($0.element.readingKey, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
        return Self(directories: buckets.mapValues(\.listing), root: root.listing, positions: positions,
                    buildMilliseconds: ReaderPerformance.milliseconds(since: started))
    }
}
