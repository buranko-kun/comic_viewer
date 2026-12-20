import Foundation

struct HomeSnapshotVersion: Hashable, Sendable {
    let library: Int
    let history: Int
    let offline: Int
    let dismissals: Int
    let reading: Int
    var discoverySeed: Int = 0
}

struct HomeLibrarySnapshot: Sendable {
    let shelves: [(kind: SmartCollectionKind, comics: [Comic])]
    let buildMilliseconds: Double
    var recentlyAddedEntries: [RecentlyAddedEntry] = []
}

struct HomeSnapshotInput: Sendable {
    let comics: [Comic]
    let history: [RemoteReadingHistory.ReadIssue]
    let offline: [OfflineComicStore.Entry]
    let offlineDirectory: URL
    let dismissals: [String: Double]
    var roots: [URL] = []
    var discoverySeed: Int = 0
}

/// All filesystem reads, protected-resource preparation, and sorting happen off the UI executor.
enum HomeSnapshotBuilder {
    static func build(_ input: HomeSnapshotInput) throws -> HomeLibrarySnapshot {
        let started = ReaderPerformance.now()
        struct Record {
            let comic: Comic
            let key: String
            let title: String
            let readAt: Date?
        }
        // Scope the directory listing to this build so later saves are visible on refresh.
        let directory = CentralStore.stateDir
        let names: Set<String>?
        if input.comics.count + input.history.count >= 128,
           let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            names = Set(files.filter { $0.hasSuffix(".json") })
        } else {
            names = nil // Direct reads for small libraries or an unavailable listing.
        }
        var stateURLs: [String: URL] = [:]
        var states: [String: ComicState?] = [:]
        var dates: [String: Date?] = [:]
        func state(for key: String) -> ComicState? {
            if let hit = states[key] { return hit }
            if names?.isEmpty == true { return nil }
            let filename = CentralStore.sha256(key) + ".json"
            if let names, !names.contains(filename) { return nil }
            let url = directory.appendingPathComponent(filename)
            stateURLs[key] = url
            let state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ComicState.self, from: $0) }
            states[key] = .some(state)
            return state
        }
        func record(_ comic: Comic) -> Record {
            let key = comic.readingKey
            let state = state(for: key)
            let date: Date?
            if let hit = dates[key] { date = hit }
            else {
                if state?.readingQualified == false { date = nil }
                else if let saved = state?.lastReadAt { date = saved }
                else {
                    date = stateURLs[key].flatMap { url in
                        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                    }
                }
                dates[key] = .some(date)
            }
            let updated = comic.withReadingState(state)
            return Record(comic: updated, key: key, title: updated.title, readAt: date)
        }
        let offline = input.offline.filter {
            OfflineComicStore.valid($0, in: input.offlineDirectory.appendingPathComponent($0.id))
        }
        var offlineRecords: [Record] = []
        var offlineCovers: [String: URL] = [:]
        for entry in offline {
            try Task.checkCancellation()
            guard let url = entry.comic.pageURL else { continue }
            let cover = input.offlineDirectory.appendingPathComponent(entry.id).appendingPathComponent(entry.filenames[0])
            offlineCovers[entry.comic.readingKey] = cover
            let pages = entry.resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }
            offlineRecords.append(record(Comic(url: url, series: entry.comic.series ?? entry.comic.title,
                isArchive: false, coverURL: cover, pageCount: pages.count, progress: nil, chapterCount: 0,
                metaTitle: entry.comic.title, tooltip: "Available offline", remotePages: pages, onlineIdentity: entry.comic.onlineIdentity)))
        }
        var scanned: [Record] = []
        for comic in input.comics { try Task.checkCancellation(); scanned.append(record(comic)) }
        var all = scanned
        var seen = Set(all.map(\.key))
        for issue in input.history {
            try Task.checkCancellation()
            guard let url = URL(string: issue.key), seen.insert(issue.readingKey).inserted,
                  let saved = state(for: issue.readingKey), let count = saved.pageCount, count > 0,
                  let index = saved.lastIndex, index >= 0 else { continue }
            let pages = issue.pageResources?.map { PluginResourceRegistry.shared.boundURL(for: $0) }
                ?? issue.pages.compactMap(URL.init(string:))
            let cover = offlineCovers[issue.readingKey] ?? issue.coverResource.map { PluginResourceRegistry.shared.boundURL(for: $0) }
                ?? issue.cover.flatMap(URL.init(string:)) ?? pages.first
            all.append(record(Comic(url: url, series: issue.series, isArchive: false, coverURL: cover,
                pageCount: count, progress: nil, chapterCount: 0, metaTitle: issue.title, tooltip: nil, remotePages: pages, onlineIdentity: issue.onlineIdentity)))
        }
        func byTitle(_ a: Record, _ b: Record) -> Bool {
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.comic.url.path < b.comic.url.path : order == .orderedAscending
        }
        func visible(_ records: [Record], in kind: SmartCollectionKind) -> [Comic] {
            if input.dismissals.isEmpty { return records.map(\.comic) }
            return records.filter {
                guard let hidden = input.dismissals["\(kind.rawValue)|\($0.key)"] else { return true }
                return ($0.readAt?.timeIntervalSince1970 ?? 0) > hidden
            }.map(\.comic)
        }
        let local = scanned.filter { !$0.comic.isRemote }.sorted(by: byTitle)
        let reading = all.filter { $0.comic.progress != nil }.sorted {
            let left = $0.readAt ?? .distantPast, right = $1.readAt ?? .distantPast
            return left == right ? byTitle($0, $1) : left > right
        }
        let added = local
        let addedEntries = RecentlyAddedEntry.grouped(visible(added, in: .recentlyAdded), roots: input.roots,
                                                     alreadyTitleSorted: true)
        let localComics = local.map(\.comic)
        let readDates = Dictionary(local.compactMap { record in record.readAt.map { (record.key, $0) } },
                                   uniquingKeysWith: { first, _ in first })
        let next = HomeRecommendations.upNext(localComics, roots: input.roots, readDates: readDates)
        let recordsByID = Dictionary(local.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let shelves = SmartCollectionKind.allCases.compactMap { kind -> (kind: SmartCollectionKind, comics: [Comic])? in
            let records: [Record]
            switch kind {
            case .upNext: records = next.compactMap { recordsByID[$0.id] }
            case .rediscover:
                let candidates = visible(local, in: .rediscover)
                records = HomeRecommendations.rediscover(candidates, seed: input.discoverySeed)
                    .compactMap { recordsByID[$0.id] }
            case .continueReading:
                records = Array(reading.filter { guard let p = $0.comic.progress else { return false }; return p.count > 0 && p.page >= 3 && p.page < p.count }.prefix(15))
            case .recentlyRead: records = Array(reading.filter { $0.readAt != nil }.prefix(20))
            case .unread: records = local.filter { ReadingStatus.of($0.comic.progress) == .unread }
            case .completed: records = local.filter { ReadingStatus.of($0.comic.progress) == .completed }
            case .withChapters: records = local.filter { $0.comic.chapterCount > 0 }
            case .recentlyAdded: records = added
            case .offline: records = offlineRecords.sorted(by: byTitle)
            }
            let comics = kind == .recentlyAdded ? addedEntries.map(\.comic) : visible(records, in: kind)
            return comics.isEmpty ? nil : (kind, comics)
        }
        try Task.checkCancellation()
        return HomeLibrarySnapshot(shelves: shelves, buildMilliseconds: ReaderPerformance.milliseconds(since: started), recentlyAddedEntries: addedEntries)
    }
}

/// A folder's chapter/issue files occupy one Recently Added slot, including a series folder
/// configured as a library root. Opening a group uses the real folder browser, never the reader.
struct RecentlyAddedEntry: Identifiable, Sendable {
    let comic: Comic
    let folder: URL?
    let count: Int
    let members: [Comic]
    let addedAt: Date
    var id: String { folder?.path ?? comic.id }
    var title: String { folder.map { TitleCleaner.clean($0.lastPathComponent) } ?? comic.title }
    var group: LibraryGroup? {
        folder.map { LibraryGroup(url: $0, coverURL: comic.coverURL,
                                  coverArchive: comic.isArchive ? comic.url : nil, count: count) }
    }

    static func ordered(_ entries: [Self], by order: CollectionItemOrder) -> [Self] {
        if order == .added { return entries }
        let dated = entries.map { entry -> (Self, Double) in
            let value: Double
            switch order {
            case .recentlyRead:
                value = entry.members.compactMap { CentralStore.lastReadDate(forKey: $0.readingKey)?.timeIntervalSince1970 }.max() ?? 0
            case .mostProgress: value = entry.members.map { $0.progress?.fraction ?? 0 }.max() ?? 0
            default: value = 0
            }
            return (entry, value)
        }
        return dated.sorted { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            let comparison = left.0.title.localizedStandardCompare(right.0.title)
            if comparison == .orderedSame { return left.0.id < right.0.id }
            return order == .titleDescending ? comparison == .orderedDescending : comparison == .orderedAscending
        }.map(\.0)
    }

    static func grouped(_ comics: [Comic], roots: [URL], alreadyTitleSorted: Bool = false,
                        date: (Comic) -> Date = { (try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }) -> [Self] {
        var buckets: [String: [(Comic, Date)]] = [:]
        for comic in comics {
            let parent = comic.url.deletingLastPathComponent().standardizedFileURL.path
            let key = comic.url.isFileURL ? "folder|" + parent : "comic|" + comic.id
            buckets[key, default: []].append((comic, date(comic)))
        }
        return buckets.values.map { members in
            // Filtering a title-sorted shelf preserves each folder's member order.
            let issues = members.map(\.0)
            let ordered = alreadyTitleSorted ? issues : ComicTitleSort.ordered(issues)
            let first = ordered[0]
            return Self(comic: first, folder: members.count > 1 ? first.url.deletingLastPathComponent() : nil,
                        count: members.count, members: ordered, addedAt: members.map(\.1).max() ?? .distantPast)
        }.sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

// Home recommendations use prepared reading state and never perform file I/O.
enum HomeRecommendations {
    static func completed(_ comic: Comic) -> Bool {
        ReadingStatus.of(comic.progress) == .completed
    }

    static func unread(_ comic: Comic) -> Bool {
        ReadingStatus.of(comic.progress) == .unread
    }

    static func upNext(_ comics: [Comic], roots: [URL], readDates: [String: Date]) -> [Comic] {
        guard comics.contains(where: completed) else { return [] }
        let eligible = comics.filter {
            !$0.isRemote && $0.url.isFileURL
                && LibraryIssueNavigation.isSeriesFolder($0.url.deletingLastPathComponent(), roots: roots)
        }
        let groups = Dictionary(grouping: eligible, by: { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let candidates: [(comic: Comic, date: Date)] = groups.values.compactMap { series in
            // Continue Reading already represents a series with an unfinished issue.
            guard series.contains(where: completed),
                  !series.contains(where: { !unread($0) && !completed($0) }) else { return nil }
            let ordered = series.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            guard let last = ordered.lastIndex(where: completed),
                  ordered.indices.contains(last + 1), unread(ordered[last + 1]) else { return nil }
            return (ordered[last + 1], readDates[ordered[last].id] ?? .distantPast)
        }
        return candidates.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.comic.id < $1.comic.id
        }.map(\.comic)
    }

    static func rediscover(_ comics: [Comic], seed: Int, limit: Int = 18) -> [Comic] {
        guard limit > 0 else { return [] }
        // Stable seeded ordering avoids jumping covers on hover, navigation or relaunch.
        func rank(_ key: String) -> UInt64 {
            var value: UInt64 = 14695981039346656037
            for byte in ("\(seed)|" + key).utf8 {
                value = (value ^ UInt64(byte)) &* 1099511628211
            }
            return value
        }
        let eligible = comics.filter { !$0.isRemote && unread($0) }
        let ranked: [(comic: Comic, rank: UInt64)] = eligible.map { ($0, rank($0.id)) }
        let ordered = ranked.sorted { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            return left.comic.id < right.comic.id
        }
        return ordered.prefix(limit).map { $0.comic }
    }
}
