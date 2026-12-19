import Foundation

/// Coordinates reader state around ArchiveChapterEditor's verified archive replacement.
@MainActor
struct ReaderArchiveEditor {
    struct Request {
        let archive: URL
        let index: Int
        let pages: [URL]

        init?(key: String?, index: Int, pages: [URL]) {
            guard let key, index > 0, pages.indices.contains(index) else { return nil }
            let url = URL(fileURLWithPath: key).standardizedFileURL
            guard ["cbz", "cbr"].contains(url.pathExtension.lowercased()) else { return nil }
            self.archive = url
            self.index = index
            self.pages = pages
        }
    }

    enum PreparationError: LocalizedError {
        case mapping, cover
        var errorDescription: String? {
            switch self {
            case .mapping: return "Could not map the pages in the open archive. Reopen it and try again."
            case .cover: return "Could not save the comic cover thumbnail, so no pages were deleted."
            }
        }
    }

    struct Completion {
        let result: ArchiveChapterEditor.Result
        let stateWarning: String?
    }

    let paths: ([URL], URL) async -> [String]?
    let preserveCover: (URL) async -> Bool
    let closeSession: (URL) async -> ComicState
    let trim: (URL, Set<String>) async throws -> ArchiveChapterEditor.Result
    let copyCover: (URL, URL) -> Void
    let save: (ComicState, String) throws -> Void
    let rescan: () -> Void
    let open: (URL, Int) -> Void

    func deletePrevious(_ request: Request) async throws -> Completion {
        let archive = request.archive
        let pages = Array(request.pages[...request.index])
        guard let mapped = await paths(pages, archive), mapped.count == pages.count,
              let current = mapped.last else { throw PreparationError.mapping }
        let removed = Set(mapped.dropLast())
        guard !removed.contains(current) else { throw PreparationError.mapping }
        guard await preserveCover(archive) else { throw PreparationError.cover }

        var state = await closeSession(archive)
        let result: ArchiveChapterEditor.Result
        do {
            result = try await trim(archive, removed)
        } catch {
            open(archive, request.index)
            throw error
        }

        // The original CBR may be gone. Recover from state errors on the verified output.
        copyCover(archive, result.archiveURL)
        state.chapters.removeAll { removed.contains($0) }
        state.chapterNames = state.chapterNames.filter { !removed.contains($0.key) }
        state.lastPage = current
        state.lastIndex = 0
        state.pageCount = result.remainingPageCount
        let key = CentralStore.key(for: result.archiveURL)
        state.path = key
        state.lastReadAt = Date()
        var warning: String?
        do { try save(state, key) }
        catch { warning = error.localizedDescription }
        rescan()
        open(result.archiveURL, 0)
        return Completion(result: result, stateWarning: warning)
    }
}
