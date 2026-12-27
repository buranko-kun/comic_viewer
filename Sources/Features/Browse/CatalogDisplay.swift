import Foundation

struct DisplayResult {
    let comics: [RemoteComic]
    let letters: [AZLetter]
}

/// Memoizes `DisplayResult` for a given (filtered comics, sort) input so scrolling/hovering
/// doesn't re-sort the whole catalog on every SwiftUI render. Reference type: safe to update
/// from within a computed property (it isn't SwiftUI state).
@MainActor final class DisplayCache {
    private var key = ""
    private var cached = DisplayResult(comics: [], letters: [])

    private var mirrorSummary: (token: String, count: Int)?

    func missingMirrors(in comics: [RemoteComic], token: String) -> Int {
        if let mirrorSummary, mirrorSummary.token == token { return mirrorSummary.count }
        let count = comics.lazy.filter { !$0.hasMirrors && !$0.opensCatalog && !$0.canRead }.count
        mirrorSummary = (token, count)
        return count
    }

    func compute(base: [RemoteComic], sort: SortMode, token: String, mustReadOnly: Bool = false) -> DisplayResult {
        let k = "\(token)|\(sort.rawValue)|\(base.count)"
        if k == key { return cached }

        cached = Self.build(base: mustReadOnly ? base.filter(\.mustRead) : base, sort: sort)
        key = k
        return cached
    }

    /// The shuffled grid only needs the rail. Sort offsets instead of retaining
    /// a second full array of RemoteComic values for an invisible sorted grid.
    static func shuffleLetters(base: [RemoteComic], sort: SortMode) async -> [AZLetter] {
        guard sort == .title, !Task.isCancelled else { return [] }
        let work = Task.detached(priority: .utility) {
            let indices = base.indices.sorted {
                base[$0].title.localizedStandardCompare(base[$1].title) == .orderedAscending
            }
            guard !Task.isCancelled else { return [AZLetter]() }
            return AZLetter.index(indices, id: { base[$0].id }, title: { base[$0].title })
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// Populate the same cache used by letter jumps without delaying the random landing grid.
    func prepare(base: [RemoteComic], sort: SortMode, token: String) async -> DisplayResult {
        let k = "\(token)|\(sort.rawValue)|\(base.count)"
        if k == key { return cached }
        let result = await Task.detached(priority: .userInitiated) { Self.build(base: base, sort: sort) }.value
        guard !Task.isCancelled else { return result }
        cached = result
        key = k
        return result
    }

    nonisolated private static func build(base: [RemoteComic], sort: SortMode) -> DisplayResult {
        let sorted: [RemoteComic]
        switch sort {
        case .title:
            sorted = base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .yearDesc, .yearAsc:
            // Parse once per issue, never from the O(n log n) comparison callback.
            sorted = base.map { (comic: $0, date: CatalogIssueDate.key(for: $0)) }.sorted { a, b in
                switch (a.date, b.date) {
                case let (left?, right?) where left != right:
                    // Keep issues with only a known year after precisely dated issues in that year.
                    if left / 10000 == right / 10000, (left % 10000 == 0 || right % 10000 == 0) {
                        return left % 10000 != 0
                    }
                    return sort == .yearDesc ? left > right : left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    let order = a.comic.title.localizedStandardCompare(b.comic.title)
                    return order == .orderedSame ? a.comic.id < b.comic.id : order == .orderedAscending
                }
            }.map(\.comic)
        }

        // A–Z index from the shared builder (only meaningful for title sort).
        let letters = sort == .title
            ? AZLetter.index(sorted, id: \.id, title: \.title) : []

        return DisplayResult(comics: sorted, letters: letters)
    }

}

/// Publication date fallback for catalogs whose issue dates are carried in filenames.
/// Upload/archive identifiers are deliberately excluded: they may describe an entire collection.
enum CatalogIssueDate {
    private static let numeric = try! NSRegularExpression(pattern: #"(?<![0-9])((?:19|20)[0-9]{2})(?:[-_./](0?[1-9]|1[0-2])(?=$|[^0-9])(?:[-_./](0?[1-9]|[12][0-9]|3[01])(?=$|[^0-9]))?)?(?![0-9])"#)
    private static let parenthesizedYear = try! NSRegularExpression(pattern: #"[\[(]((?:19|20)[0-9]{2})[\])]"#)
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let named = try! NSRegularExpression(pattern: #"(?i)\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)[ ._-]+((?:19|20)[0-9]{2})\b"#)
    private static let reverseNamed = try! NSRegularExpression(pattern: #"(?i)(?<![0-9])((?:19|20)[0-9]{2})[ ._-]+(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b"#)

    static func key(for comic: RemoteComic) -> Int? {
        if comic.database != nil { return comic.indexedDate }
        let metadata = Dictionary(comic.metadata.map { ($0.key.lowercased().filter { $0.isLetter }, $0.value) }, uniquingKeysWith: { first, _ in first })
        for field in ["publicationdate", "releasedate", "datepublished", "issued", "date"] {
            if let value = metadata[field], let date = parse(value) { return date }
        }
        if let year = metadata["year"].flatMap(Int.init), (1900...2099).contains(year) {
            let month = metadata["month"].flatMap { Int($0) ?? monthNumber($0) } ?? 0
            return year * 10000 + ((1...12).contains(month) ? month * 100 : 0)
        }
        let titleDate = parse(comic.title)
        let fileDate = metadata["filename"].flatMap { filename in
            parse((filename as NSString).lastPathComponent) ?? parse(filename)
        }
        if let titleDate, titleDate % 10000 != 0 { return titleDate }
        return fileDate ?? titleDate
    }

    private static func monthNumber(_ text: String) -> Int? {
        months.firstIndex(of: String(text.lowercased().prefix(3))).map { $0 + 1 }
    }

    private static func parse(_ text: String) -> Int? {
        let string = text as NSString
        let range = NSRange(location: 0, length: string.length)
        for (regex, yearGroup, monthGroup) in [(named, 2, 1), (reverseNamed, 1, 2)] {
            if let match = regex.firstMatch(in: text, range: range),
               let year = Int(string.substring(with: match.range(at: yearGroup))),
               let month = monthNumber(string.substring(with: match.range(at: monthGroup))) {
                return year * 10000 + month * 100
            }
        }
        let numericMatches = numeric.matches(in: text, range: range)
        // Prefer an explicit year-month over unrelated standalone numbers in a book title.
        let dated = numericMatches.first { $0.range(at: 2).location != NSNotFound }
        if dated == nil, let match = parenthesizedYear.firstMatch(in: text, range: range),
           let year = Int(string.substring(with: match.range(at: 1))) { return year * 10000 }
        guard let match = dated ?? numericMatches.first,
              let year = Int(string.substring(with: match.range(at: 1))) else { return nil }
        func component(_ group: Int) -> Int {
            let range = match.range(at: group)
            return range.location == NSNotFound ? 0 : Int(string.substring(with: range)) ?? 0
        }
        return year * 10000 + component(2) * 100 + component(3)
    }
}
