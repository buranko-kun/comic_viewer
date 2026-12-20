import Foundation
import Observation

/// Per-library cover selection, thumbnail invalidation and redraw revision.
@MainActor
@Observable
final class LibraryCovers {
    private let readingState: LibraryReadingState
    private let thumbnails: ThumbnailCache
    private(set) var revision = 0

    init(readingState: LibraryReadingState, thumbnails: ThumbnailCache = .shared) {
        self.readingState = readingState
        self.thumbnails = thumbnails
    }

    func setCustomCover(_ filename: String?, for folder: URL) throws {
        let key = CentralStore.key(for: folder)
        let destination = readingState.url(for: key)
        try ComicStateFiles.transaction(at: destination) {
            let previousDate = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.modificationDate] as? Date
            var state = try ComicStateFiles.existing(at: destination) ?? ComicState()
            if state.readingQualified == nil, state.lastPage == nil { state.readingQualified = false }
            state.path = key
            state.customCover = filename
            try readingState.save(state, forKey: key)
            if let previousDate { try? FileManager.default.setAttributes([.modificationDate: previousDate], ofItemAtPath: destination.path) }
        }
        revision &+= 1
    }

    func refresh(_ selected: [Comic]) {
        Task { [thumbnails] in
            // Bound archive extraction so resetting a large folder remains responsive.
            await withTaskGroup(of: Void.self) { group in
                var iterator = selected.makeIterator()
                func enqueue(_ comic: Comic) {
                    group.addTask {
                        var urls = comic.isArchive ? ArchiveCover.cachedURLs(for: comic.url) : []
                        if let cover = comic.coverURL { urls.append(cover) }
                        for url in urls { await thumbnails.invalidate(url) }
                        let fresh = comic.isArchive ? await ArchiveCover.refresh(for: comic.url) : comic.coverURL
                        if let fresh { urls.append(fresh) }
                        for url in Set(urls) { await thumbnails.invalidate(url) }
                    }
                }
                for _ in 0..<4 { if let comic = iterator.next() { enqueue(comic) } }
                while await group.next() != nil {
                    if let comic = iterator.next() { enqueue(comic) }
                }
            }
            self.revision &+= 1
        }
    }
}
