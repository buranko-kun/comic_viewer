import Foundation

/// Ordered reading history for local and remote books.
@MainActor
struct LibraryReadingShelves {
    let comics: [Comic]
    let remoteHistory: RemoteReadingHistory
    let offlineStore: OfflineComicStore
    let readingState: LibraryReadingState

    /// Comics actually being read (past the first couple of pages, not finished), most-recently
    /// first — the home "Continue Reading" shelf. Just-opened comics (page 0/1) are excluded, as
    /// are archives with no saved position. Recency comes from the state file's modification time.
    var continueReading: [Comic] {
        let started = comics.filter { c in
            guard let p = c.progress, p.count > 0 else { return false }   // need a real position
            return p.page >= 3 && p.page < p.count                        // read some, not finished
        }
        // Streamed remote issues aren't scanned into `comics`; fold in the generic remote reading history.
        let remote = remoteHistory.continueComics(offlineStore: offlineStore)
        return uniqueComics(started + remote)
            .map { ($0, readingState.lastReadDate(forKey: $0.readingKey) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(15)
            .map(\.0)
    }

    /// Comics with saved reading activity, newest first. Unlike Continue Reading, finished
    /// comics remain here so the shelf acts as a lightweight reading history.
    var recentlyRead: [Comic] {
        uniqueComics(comics + remoteHistory.recentlyReadComics(offlineStore: offlineStore))
            .compactMap { comic -> (Comic, Date)? in
                guard comic.progress != nil,
                      let date = readingState.lastReadDate(forKey: comic.readingKey)
                else { return nil }
                return (comic, date)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(20)
            .map(\.0)
    }

    private func uniqueComics(_ items: [Comic]) -> [Comic] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}
