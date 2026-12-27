import Foundation
import Darwin

struct CatalogSource: Identifiable, Hashable, Codable {
    var name: String
    var url: URL
    var id: String { url.absoluteString }
}

struct RemoteComicRecord: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let description: String?
    let coverString: String?
    let series: String?
    let mirrors: [URL]
    var hasMirrors: Bool = false
    let format: String?
    let metadata: [String: String]
    let sourceName: String
    var sourceID: String? = nil
    var pageString: String? = nil
    var mustRead: Bool = false
    var mustReadTitle: String? = nil
    var size: String? = nil
    /// Plugin sources can use a comic card as a navigable catalog entry rather than a readable issue.
    var opensCatalog: Bool = false
    /// Plugin sources can resolve the card into page image URLs and open it directly in the reader.
    var canRead: Bool = false
    var coverResource: PluginResourceRequest? = nil

}

/// The list and search index retain summaries. Only a visible card, detail action,
/// metadata search or export needs the original record.
struct RemoteComic: Identifiable, Hashable, Codable, Sendable {
    private final class Box: Sendable {
        let value: RemoteComicRecord
        init(_ value: RemoteComicRecord) { self.value = value }
    }
    private enum Storage: Sendable {
        case memory(Box)
        case indexed(CatalogDatabase, Int64)
    }
    private var storage: Storage
    let id: String
    let title: String
    let series: String?
    let sourceName: String
    var sourceID: String?
    var hasMirrors: Bool
    var mustRead: Bool
    var opensCatalog: Bool
    var canRead: Bool
    let hasSearchDetails: Bool
    private(set) var indexedDate: Int?
    var database: CatalogDatabase? {
        if case .indexed(let db, _) = storage { return db }
        return nil
    }

    init(id: String, title: String, description: String?, coverString: String?, series: String?,
         mirrors: [URL], hasMirrors: Bool = false, format: String?, metadata: [String: String],
         sourceName: String, sourceID: String? = nil, pageString: String? = nil, mustRead: Bool = false,
         mustReadTitle: String? = nil, size: String? = nil, opensCatalog: Bool = false,
         canRead: Bool = false, coverResource: PluginResourceRequest? = nil) {
        self.init(RemoteComicRecord(id: id, title: title, description: description, coverString: coverString,
            series: series, mirrors: mirrors, hasMirrors: hasMirrors, format: format, metadata: metadata,
            sourceName: sourceName, sourceID: sourceID, pageString: pageString, mustRead: mustRead,
            mustReadTitle: mustReadTitle, size: size, opensCatalog: opensCatalog, canRead: canRead,
            coverResource: coverResource))
    }

    private init(_ value: RemoteComicRecord) {
        storage = .memory(Box(value))
        id = value.id
        title = value.title
        series = value.series
        sourceName = value.sourceName
        sourceID = value.sourceID
        hasMirrors = value.hasMirrors
        mustRead = value.mustRead
        opensCatalog = value.opensCatalog
        canRead = value.canRead
        hasSearchDetails = value.description != nil || !value.metadata.isEmpty
    }

    func indexed(in database: CatalogDatabase) throws -> Self {
        guard let record = materialized else { throw CatalogDatabase.Failure.storage }
        var copy = self
        copy.indexedDate = CatalogIssueDate.key(for: self)
        copy.storage = .indexed(database, try database.append(record))
        return copy
    }

    private var record: RemoteComicRecord? {
        switch storage {
        case .memory(let box): return box.value
        case .indexed(let database, let row): return database.record(row)
        }
    }

    private var materialized: RemoteComicRecord? {
        guard var value = record else { return nil }
        value.sourceID = sourceID
        value.hasMirrors = hasMirrors
        value.mustRead = mustRead
        value.opensCatalog = opensCatalog
        value.canRead = canRead
        return value
    }

    /// A saved favorite should not keep the source database alive.
    var standalone: Self {
        guard database != nil, let value = materialized else { return self }
        return Self(value)
    }

    var description: String? { record?.description }
    var coverString: String? { record?.coverString }
    var mirrors: [URL] { record?.mirrors ?? [] }
    var format: String? { record?.format }
    var metadata: [String: String] { record?.metadata ?? [:] }
    var mustReadTitle: String? { record?.mustReadTitle }
    var size: String? { record?.size }
    var coverResource: PluginResourceRequest? { record?.coverResource }
    var pageString: String? {
        get { record?.pageString }
        set {
            guard var value = materialized else { return }
            value.pageString = newValue
            self = Self(value)
        }
    }

    init(from decoder: Decoder) throws { self.init(try RemoteComicRecord(from: decoder)) }
    func encode(to encoder: Encoder) throws {
        guard let value = materialized else { throw CatalogDatabase.Failure.storage }
        try value.encode(to: encoder)
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.materialized == rhs.materialized
    }

    var onlineIdentity: OnlineIssueIdentity? {
        sourceID.map { OnlineIssueIdentity(sourceID: $0, issueID: id) }
    }
    var readingKey: String {
        onlineIdentity?.key ?? pageURL.map { CentralStore.key(for: $0) } ?? id
    }

    var coverRequest: PluginResourceRequest? { coverResource ?? coverURL.map { PluginResourceRegistry.shared.request(for: $0) } }

    var coverURL: URL? { coverResource?.url ?? coverString.flatMap { URL(string: $0) } }
    var pageURL: URL? { pageString.flatMap { URL(string: $0) } }

    var resolvedFormat: String? {
        if let f = format?.lowercased(), !f.isEmpty { return f }
        let exts = mirrors.map { $0.pathExtension.lowercased() }.filter { !$0.isEmpty }
        if let supported = exts.first(where: { ArchiveExtractor.extensions.contains($0) }) { return supported }
        return exts.first
    }

    var isSupported: Bool {
        ArchiveExtractor.extensions.contains(resolvedFormat ?? "")
    }

    var metadataRows: [(key: String, value: String)] {
        metadata.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
    }
}

struct RemoteCatalog: Codable {
    let name: String
    let sourceURL: URL
    var sourceID: String? = nil
    var comics: [RemoteComic]
    let childCatalogs: [ChildCatalog]
    /// Additional batches loaded automatically, rather than displayed as folders.
    var continuationURL: URL? = nil
    /// Last successful catalog check, in Unix seconds. Partial/failed updates keep the old value.
    var lastSyncedAt: Double? = nil
    /// First successful observation time for each comic ID in this catalog.
    /// Optional so snapshots saved by older app versions continue to decode.
    var firstSeenAt: [String: Double]? = nil

    func indexedForBrowsing() async throws -> Self {
        guard comics.count >= CatalogDatabase.threshold,
              comics.contains(where: { $0.database == nil }) else { return self }
        do {
            let database = try CatalogDatabase()
            var result = self
            result.comics = try comics.map { comic in
                try Task.checkCancellation()
                return try comic.indexed(in: database)
            }
            try database.finish()
            return result
        } catch CatalogDatabase.Failure.storage {
            return self
        }
    }

    func merging(_ batch: RemoteCatalog) -> RemoteCatalog {
        var mergedComics = comics
        var comicIndexes = Dictionary(comics.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for comic in batch.comics {
            if let index = comicIndexes[comic.id] { mergedComics[index] = comic }
            else { comicIndexes[comic.id] = mergedComics.count; mergedComics.append(comic) }
        }
        var folderIDs = Set(childCatalogs.map(\.id))
        var firstSeen = firstSeenAt ?? [:]
        for comic in batch.comics where firstSeen[comic.id] == nil {
            firstSeen[comic.id] = batch.firstSeenAt?[comic.id] ?? Date().timeIntervalSince1970
        }
        return RemoteCatalog(name: name, sourceURL: sourceURL, sourceID: sourceID,
            comics: mergedComics,
            childCatalogs: childCatalogs + batch.childCatalogs.filter { folderIDs.insert($0.id).inserted },
            continuationURL: batch.continuationURL, lastSyncedAt: batch.lastSyncedAt ?? lastSyncedAt,
            firstSeenAt: firstSeen)
    }

    struct ChildCatalog: Identifiable, Hashable, Codable {
        let name: String
        let url: URL
        var sourceID: String? = nil
        var id: String { (sourceID ?? "catalog") + ":" + url.absoluteString }
    }
}

/// Prepared once per catalog revision. The tie-break order is independent of the query, so
/// searches can append matches into relevance buckets without re-sorting thousands of titles.
struct CatalogSearchIndex: Sendable {
    enum Mode: Sendable { case browse, unified }
    private struct Row: Sendable {
        let title: String
        let asciiTitle: Bool
        let series: String?
        let titleLength: Int
        let ordinal: Int
    }
    private let rows: [Row]
    private let comics: [RemoteComic]

    init(comics: [RemoteComic]) throws {
        self.comics = comics
        var prepared: [Row] = []
        prepared.reserveCapacity(comics.count)
        for (ordinal, comic) in comics.enumerated() {
            if ordinal.isMultiple(of: 64) { try Task.checkCancellation() }
            let title = SearchRank.normalize(comic.title)
            prepared.append(Row(title: title, asciiTitle: title.utf8.allSatisfy { $0 < 128 },
                series: comic.series.map(SearchRank.normalize), titleLength: comic.title.count, ordinal: ordinal))
        }
        var comparisons = 0
        rows = try prepared.sorted { a, b in
            comparisons += 1
            if comparisons.isMultiple(of: 256) { try Task.checkCancellation() }
            if a.titleLength != b.titleLength { return a.titleLength < b.titleLength }
            let order = comics[a.ordinal].title.localizedStandardCompare(comics[b.ordinal].title)
            return order == .orderedSame ? a.ordinal < b.ordinal : order == .orderedAscending
        }
    }

    /// Normalization leaves only letters, digits and spaces, so ASCII rows have
    /// no embedded NULs. A later whole word outranks an earlier partial prefix.
    static func asciiScore(title: String, query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        let length = query.utf8.count
        return title.withCString { start in
            query.withCString { needle in
                var cursor = start
                var best = 10
                while let found = strstr(cursor, needle) {
                    let match = UnsafePointer<CChar>(found)
                    let first = match == start
                    let end = match[length]
                    let whole = end == 0 || end == 32
                    if first && whole { return end == 0 ? 100 : 90 }
                    if first { best = 70 }
                    else if match[-1] == 32 {
                        if whole { return 80 }
                        best = max(best, 60)
                    } else { best = max(best, 30) }
                    cursor = match.advanced(by: 1)
                }
                return best
            }
        }
    }

    func results(query: String, mode: Mode, mustReadOnly: Bool = false) throws -> [RemoteComic] {
        try Task.checkCancellation()
        let normalized = SearchRank.normalize(query)
        guard !normalized.isEmpty else { return [] }
        let asciiQuery = normalized.utf8.allSatisfy { $0 < 128 }
        var buckets: [Int: [RemoteComic]] = [:]
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let comic = comics[row.ordinal]
            if mustReadOnly && !comic.mustRead { continue }
            let titleScore: Int
            if asciiQuery && row.asciiTitle {
                titleScore = Self.asciiScore(title: row.title, query: normalized)
            } else {
                titleScore = row.title.contains(normalized)
                    ? SearchRank.score(normalizedTitle: row.title, normalizedQuery: normalized) : 10
            }
            let titleMatches = titleScore > 10
            let seriesMatches = !titleMatches && row.series?.contains(normalized) == true
            var score: Int
            switch mode {
            case .unified:
                guard titleMatches || seriesMatches else { continue }
                score = titleMatches ? titleScore : 20
            case .browse:
                let extraMatches = !titleMatches && !seriesMatches && comic.hasSearchDetails && (
                    comic.description?.range(of: query, options: .caseInsensitive) != nil
                        || comic.metadata.values.contains { $0.range(of: query, options: .caseInsensitive) != nil })
                guard titleMatches || seriesMatches || extraMatches else { continue }
                score = titleScore
                if !titleMatches && seriesMatches {
                    score = row.series.map { SearchRank.score(normalizedTitle: $0, normalizedQuery: normalized) >= 60 ? 20 : 10 } ?? 10
                }
            }
            buckets[score, default: []].append(comic)
        }
        try Task.checkCancellation()
        return buckets.keys.sorted(by: >).flatMap { buckets[$0] ?? [] }
    }
}

/// Actor isolation keeps indexing/filtering away from UI evaluation. Bounded catalog snapshots
/// are replaced on revision changes; cancellation stops obsolete typing/search work promptly.
actor CatalogSearchCache {
    static let shared = CatalogSearchCache()
    private struct RecentResult {
        let query: String
        let mode: CatalogSearchIndex.Mode
        let mustReadOnly: Bool
        let comics: [RemoteComic]
    }
    private struct CachedIndex {
        let revision: String
        let index: CatalogSearchIndex
        var recent: [RecentResult] = []
    }
    private var indexes: [String: CachedIndex] = [:]
    private var order: [String] = []
    private let capacity: Int
    private(set) var buildCount = 0
    var cachedCatalogCount: Int { indexes.count }
    func releaseIndexes() { indexes.removeAll(); order.removeAll() }

    init(capacity: Int = 3) { self.capacity = max(1, capacity) }

    func search(comics: [RemoteComic], scope: String, revision: String, query: String,
                mode: CatalogSearchIndex.Mode, mustReadOnly: Bool = false) throws -> [RemoteComic] {
        try Task.checkCancellation()
        let index: CatalogSearchIndex
        if let cached = indexes[scope], cached.revision == revision {
            index = cached.index
        } else {
            index = try CatalogSearchIndex(comics: comics)
            try Task.checkCancellation()
            indexes[scope] = CachedIndex(revision: revision, index: index)
            buildCount += 1
        }
        order.removeAll { $0 == scope }; order.append(scope)
        while order.count > capacity { indexes[order.removeFirst()] = nil }
        if let hit = indexes[scope]?.recent.last(where: {
            $0.query == query && $0.mode == mode && $0.mustReadOnly == mustReadOnly
        }) { return hit.comics }
        let matches = try index.results(query: query, mode: mode, mustReadOnly: mustReadOnly)
        // Backspacing commonly revisits narrow queries. Avoid retaining whole catalogues
        // in the result cache when the query is a single letter.
        if matches.count <= 512 {
            if indexes[scope]?.recent.count == 8 { indexes[scope]?.recent.removeFirst() }
            indexes[scope]?.recent.append(RecentResult(query: query, mode: mode, mustReadOnly: mustReadOnly, comics: matches))
        }
        return matches
    }
}

/// Field-local cache. Rows keep catalogue order so autocomplete can stop at eight distinct
/// titles. A cancelled scan leaves its normalized prefix ready for the next keystroke.
actor CatalogSuggestions {
    private var revision: String?
    private var titles: [String] = []
    private var answers: [String: [String]] = [:]
    private var order: [String] = []

    func matches(_ query: String, comics: [RemoteComic], revision: String) throws -> [String] {
        try Task.checkCancellation()
        if self.revision != revision {
            self.revision = revision
            titles = []
            answers = [:]
            order = []
        }
        let key = SearchRank.normalize(query)
        guard !key.isEmpty else { return [] }
        if let hit = answers[key] { return hit }
        var result: [String] = []
        var seen = Set<String>()
        for index in comics.indices {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if index == titles.count { titles.append(SearchRank.normalize(comics[index].title)) }
            let title = titles[index]
            if title.contains(key), seen.insert(title).inserted {
                result.append(comics[index].title)
                if result.count == 8 { break }
            }
        }
        try Task.checkCancellation()
        if order.count == 16 { answers[order.removeFirst()] = nil }
        order.append(key)
        answers[key] = result
        return result
    }
}
