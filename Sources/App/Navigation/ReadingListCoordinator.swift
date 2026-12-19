import Foundation
import Observation

@MainActor
@Observable
final class ReadingListCoordinator {
    private let readingCollections: CollectionStore
    private let readerModel: AppModel
    private let navigationLibrary: LibraryModel

    init(collections: CollectionStore, model: AppModel, library: LibraryModel) {
        readingCollections = collections
        readerModel = model
        navigationLibrary = library
    }

    struct ReadingListSession {
        let collectionID: String
        let entryID: String
        let comicPath: String
        let bounds: Range<Int>
    }
    private(set) var readingListSession: ReadingListSession?
    private var readingListOpenToken = 0

    struct PreparedEntry {
        let session: ReadingListSession
        let comic: Comic
        let start: Int
        fileprivate let token: Int
    }

    func adjacent(offset: Int) -> ReadingListEntry? {
        guard let session = readingListSession,
              let entries = readingCollections.collection(session.collectionID)?.readingOrder,
              let index = entries.firstIndex(where: { $0.id == session.entryID }),
              !index.addingReportingOverflow(offset).overflow,
              entries.indices.contains(index + offset) else { return nil }
        return entries[index + offset]
    }

    func saveReadingListProgress() {
        guard let session = readingListSession,
              readerModel.currentComicKey == CentralStore.key(for: URL(fileURLWithPath: session.comicPath)),
              !readerModel.isOpening,
              var entries = readingCollections.collection(session.collectionID)?.readingOrder,
              let index = entries.firstIndex(where: { $0.id == session.entryID }) else { return }
        let model = readerModel
        guard session.bounds.contains(model.index), model.items.indices.contains(model.index) else { return }
        entries[index].lastIndex = model.index
        entries[index].resumePageKey = model.items[model.index].lastPathComponent
        entries[index].completed = entries[index].completed || model.index == session.bounds.upperBound - 1
        readingCollections.setReadingOrder(entries, in: session.collectionID)
    }

    func prepare(collectionID: String, entryID: String, fromEnd: Bool) async throws -> PreparedEntry? {
        readingListOpenToken += 1
        let token = readingListOpenToken
        guard let entry = readingCollections.collection(collectionID)?.readingOrder?.first(where: { $0.id == entryID }),
              let path = entry.comicPath else { throw ReadingListSupport.Failure.unlinked }
        guard FileManager.default.fileExists(atPath: path) else { throw ReadingListSupport.Failure.missingFile }
        let comic = ReadingListSupport.comic(at: path, library: navigationLibrary)
        let pages = await navigationLibrary.readingListPages(of: comic)
        let chapters = await navigationLibrary.resolveChapters(of: comic)
        try Task.checkCancellation()
        guard token == readingListOpenToken else { return nil }
        let bounds = try ReadingListSupport.bounds(for: entry, pages: pages, chapterIndices: chapters.map(\.index))
        let start = fromEnd ? bounds.upperBound - 1 : ReadingListSupport.resumeIndex(for: entry, pages: pages, bounds: bounds)
        let session = ReadingListSession(collectionID: collectionID, entryID: entryID,
                                         comicPath: path, bounds: bounds)
        return PreparedEntry(session: session, comic: comic, start: start, token: token)
    }

    // A navigation change can invalidate a prepared entry before the caller resumes.
    func activate(_ prepared: PreparedEntry) -> Bool {
        guard !Task.isCancelled, prepared.token == readingListOpenToken else { return false }
        saveReadingListProgress()
        readingListSession = prepared.session
        return true
    }

    func relocate(from source: URL, to destination: URL) {
        readingListOpenToken += 1
        if let session = readingListSession {
            readingListSession = ReadingListSession(collectionID: session.collectionID, entryID: session.entryID,
                comicPath: LibraryModel.relocatedPath(session.comicPath, from: source.path, to: destination.path) ?? session.comicPath, bounds: session.bounds)
        }
    }

    func leave() {
        saveReadingListProgress()
        readingListSession = nil
        readingListOpenToken += 1
    }
}
