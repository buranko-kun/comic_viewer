import Foundation

enum LocalLibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all, unread, inProgress, completed, hasChapters, available, missing

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .inProgress: "In Progress"
        case .completed: "Completed"
        case .hasChapters: "Has Chapters"
        case .available: "Downloaded"
        case .missing: "Not Downloaded"
        }
    }
    var systemImage: String {
        switch self {
        case .all: "books.vertical"
        case .unread: "circle"
        case .inProgress: "play.circle"
        case .completed: "checkmark.circle"
        case .hasChapters: "bookmark"
        case .available: "checkmark.circle"
        case .missing: "icloud.slash"
        }
    }
}

enum LocalLibrarySort: String, CaseIterable, Identifiable, Sendable {
    case title, manual, series, lastRead, recentlyAdded, progress

    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: "Title"
        case .manual: "Custom Order"
        case .series: "Series"
        case .lastRead: "Last Read"
        case .recentlyAdded: "Recently Added"
        case .progress: "Progress"
        }
    }
    var systemImage: String {
        switch self {
        case .title: "textformat"
        case .manual: "hand.draw"
        case .series: "rectangle.stack"
        case .lastRead: "clock"
        case .recentlyAdded: "calendar"
        case .progress: "chart.bar"
        }
    }
}

struct LocalLibraryResultRequest: Hashable, Sendable {
    let libraryRevision: Int
    let query: String
    let filter: LocalLibraryFilter
    let sort: LocalLibrarySort
    var groupBySeries = false
    var token: String { "\(libraryRevision)|\(query)|\(filter.rawValue)|\(sort.rawValue)|\(groupBySeries)" }
}

struct LocalLibraryResultSet: Sendable {
    let request: LocalLibraryResultRequest
    let comics: [Comic]
    let ids: [String]
    let byID: [String: Comic]
    let indexByID: [String: Int]
    var count: Int { ids.count }

    let series: [LocalLibrarySeries]

    init(request: LocalLibraryResultRequest, comics: [Comic], series: [LocalLibrarySeries] = []) {
        self.series = series
        self.request = request
        self.comics = comics
        ids = comics.map(\.id)
        byID = Dictionary(comics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        indexByID = Dictionary(ids.enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
    }
}

struct LocalLibrarySeries: Sendable {
    let id: String
    var name: String
    var issues: [Comic]

    /// The result builder already filtered remote items and established issue order.
    static func grouped(_ comics: [Comic]) throws -> [Self] {
        var positions: [String: Int] = [:]
        var groups: [Self] = []
        for (index, comic) in comics.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let trimmed = comic.series.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? comic.title : trimmed
            let id = SeriesIdentity.key(name)
            if let position = positions[id] {
                if name != groups[position].name,
                   name.localizedStandardCompare(groups[position].name) == .orderedAscending {
                    groups[position].name = name
                }
                groups[position].issues.append(comic)
            } else {
                positions[id] = groups.count
                groups.append(Self(id: id, name: name, issues: [comic]))
            }
        }
        try Task.checkCancellation()
        return groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum LocalLibraryResultBuilder {
    static func build(_ comics: [Comic], request: LocalLibraryResultRequest) throws -> LocalLibraryResultSet {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = SeriesIdentity.key(query)
        var filtered: [Comic] = []
        filtered.reserveCapacity(comics.count)
        for (index, comic) in comics.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard !comic.isRemote else { continue }
            let fields = [comic.title, comic.series, comic.tooltip ?? ""]
            guard query.isEmpty || fields.contains(where: { field in
                field.localizedCaseInsensitiveContains(query)
                    || (!normalized.isEmpty && SeriesIdentity.key(field).contains(normalized))
            }) else { continue }

            let matchesFilter: Bool
            switch request.filter {
            case .all: matchesFilter = true
            case .unread: matchesFilter = ReadingStatus.of(comic.progress) == .unread
            case .inProgress: matchesFilter = ReadingStatus.of(comic.progress) == .inProgress
            case .completed: matchesFilter = ReadingStatus.of(comic.progress) == .completed
            case .hasChapters: matchesFilter = comic.chapterCount > 0
            case .available: matchesFilter = comic.url.isFileURL && FileManager.default.fileExists(atPath: comic.url.path)
            case .missing: matchesFilter = !comic.url.isFileURL || !FileManager.default.fileExists(atPath: comic.url.path)
            }
            if matchesFilter { filtered.append(comic) }
        }
        try Task.checkCancellation()
        let comics = ordered(filtered, by: request.sort)
        let series = request.groupBySeries ? try LocalLibrarySeries.grouped(comics) : []
        return LocalLibraryResultSet(request: request, comics: comics, series: series)
    }

    static func ordered(_ comics: [Comic], by sort: LocalLibrarySort) -> [Comic] {
        func titleOrder(_ a: Comic, _ b: Comic) -> Bool {
            let title = a.title.localizedStandardCompare(b.title)
            if title != .orderedSame { return title == .orderedAscending }
            return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
        }
        switch sort {
        case .manual: return comics
        case .title: return ComicTitleSort.ordered(comics)
        case .series:
            return comics.sorted {
                let series = $0.series.localizedStandardCompare($1.series)
                return series == .orderedSame ? titleOrder($0, $1) : series == .orderedAscending
            }
        case .lastRead:
            return LibraryComicSort.ordered(comics, mode: .lastRead) { CentralStore.lastReadDate(forKey: $0.readingKey) }
        case .recentlyAdded:
            return LibraryComicSort.ordered(comics, mode: .recentlyAdded) {
                try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate
            }
        case .progress:
            return comics.sorted {
                let a = $0.progress?.fraction ?? 0, b = $1.progress?.fraction ?? 0
                return a == b ? titleOrder($0, $1) : a > b
            }
        }
    }
}

/// Decorate-sort-undecorate for metadata-backed orders. Resolve each disk key once; the comparator
/// only compares prepared values and performs no file access.
enum LibraryComicSort {
    enum Mode: String { case recentlyAdded, lastRead }
    private struct Prepared { let comic: Comic; let date: Date; let originalIndex: Int }

    static func ordered(_ comics: [Comic], mode: Mode, dateForComic: (Comic) -> Date?) -> [Comic] {
        let totalStart = ReaderPerformance.now()
        let totalID = ReaderPerformance.begin("library_sort_derivation")
        defer {
            ReaderPerformance.end("library_sort_derivation", totalID)
            ReaderPerformance.metric("library_sort_total mode=\(mode.rawValue) items=\(comics.count)",
                                     milliseconds: ReaderPerformance.milliseconds(since: totalStart))
        }
        let keyStart = ReaderPerformance.now()
        let keyID = ReaderPerformance.begin("library_sort_key_extraction")
        let prepared = comics.enumerated().map { index, comic in
            Prepared(comic: comic, date: dateForComic(comic) ?? .distantPast, originalIndex: index)
        }
        ReaderPerformance.end("library_sort_key_extraction", keyID)
        ReaderPerformance.metric("library_sort_key_extraction mode=\(mode.rawValue) items=\(comics.count)",
                                 milliseconds: ReaderPerformance.milliseconds(since: keyStart))
        let sortStart = ReaderPerformance.now()
        let sortID = ReaderPerformance.begin("library_sort_prepared_values")
        let sorted = prepared.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            let title = lhs.comic.title.localizedStandardCompare(rhs.comic.title)
            if title != .orderedSame { return title == .orderedAscending }
            let path = lhs.comic.url.path.localizedStandardCompare(rhs.comic.url.path)
            return path == .orderedSame ? lhs.originalIndex < rhs.originalIndex : path == .orderedAscending
        }
        ReaderPerformance.end("library_sort_prepared_values", sortID)
        ReaderPerformance.metric("library_sort_prepared_values mode=\(mode.rawValue) items=\(comics.count)",
                                 milliseconds: ReaderPerformance.milliseconds(since: sortStart))
        return sorted.map(\.comic)
    }
}
