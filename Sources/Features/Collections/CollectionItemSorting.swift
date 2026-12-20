import Foundation

extension CollectionSortSupport {
    /// Read each item's state once, outside the comparison loop.
    static func ranked<Key: Comparable>(_ items: [CollectionItem], key: (CollectionItem) -> Key) -> [CollectionItem] {
        items.map { (item: $0, rank: key($0)) }
            .sorted { $0.rank > $1.rank }
            .map(\.item)
    }

    static func orderedItems(_ items: [CollectionItem], by itemOrder: CollectionItemOrder,
                             files: ComicStateFiles = ComicStateFiles()) -> [CollectionItem] {
        switch itemOrder {
        case .added: return items
        case .titleAscending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleDescending:
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .downloadedFirst:
            return items.sorted { ($0.kind == .library) == ($1.kind == .library)
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.kind == .library }
        case .recentlyRead:
            return ranked(items) { readDate(for: $0, files: files) }
        case .mostProgress:
            return ranked(items) { progress(for: $0, files: files) }
        }
    }

    private static func readDate(for item: CollectionItem, files: ComicStateFiles) -> Date {
        guard let path = item.path else { return .distantPast }
        return files.lastReadDate(forKey: CentralStore.key(for: URL(fileURLWithPath: path))) ?? .distantPast
    }

    private static func progress(for item: CollectionItem, files: ComicStateFiles) -> Double {
        guard let path = item.path,
              let state = files.load(forKey: CentralStore.key(for: URL(fileURLWithPath: path))),
              let index = state.lastIndex, let count = state.pageCount, count > 0 else { return 0 }
        return Double(index + 1) / Double(count)
    }

}
