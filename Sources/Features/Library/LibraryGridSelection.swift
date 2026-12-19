import Foundation

/// Selection outlives a filter change. Keyboard focus is resolved against visible results.
struct LibraryGridSelection {
    private(set) var isSelecting = false
    private(set) var ids: Set<String> = []
    private(set) var focusedID: String?
    private(set) var revision = 0

    func focusedIndex(in results: LocalLibraryResultSet?) -> Int? {
        focusedID.flatMap { results?.indexByID[$0] }
    }

    mutating func setSelecting(_ enabled: Bool) {
        isSelecting = enabled
        ids.removeAll()
        revision &+= 1
    }

    /// Both clicks and Return open a comic unless the user is choosing a batch.
    mutating func activate(_ comic: Comic) -> Comic? {
        guard isSelecting else { return comic }
        if !ids.insert(comic.id).inserted { ids.remove(comic.id) }
        revision &+= 1
        return nil
    }

    mutating func move(keyCode: UInt16, columns: Int, in results: LocalLibraryResultSet) -> Bool {
        guard !results.ids.isEmpty else { return false }
        let current = focusedIndex(in: results)
        let next: Int
        switch keyCode {
        case 123: next = (current ?? 0) - 1
        case 124: next = current.map { $0 + 1 } ?? 0
        case 125: next = current.map { $0 + max(1, columns) } ?? 0
        case 126: next = current.map { $0 - max(1, columns) } ?? 0
        default: return false
        }
        if results.ids.indices.contains(next) { focusedID = results.ids[next] }
        return true
    }
}
