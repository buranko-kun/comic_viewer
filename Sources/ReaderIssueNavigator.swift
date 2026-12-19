import Foundation

/// Resolves issue transitions for arrows, the timeline and continuation cards.
@MainActor
struct ReaderIssueNavigator {
    let model: AppModel
    let router: AppRouter
    let library: LibraryModel
    let flashToast: (String) -> Void

    var currentLibraryComic: Comic? {
        guard let key = model.currentComicKey else { return nil }
        return library.comic(forReadingKey: key)
    }

    var seriesTimelineComics: [Comic] {
        guard let current = currentLibraryComic else { return [] }
        guard LibraryIssueNavigation.isSeriesFolder(current.url.deletingLastPathComponent(), roots: library.folders) else { return [current] }
        return library.comics
            .filter { $0.series == current.series }
            .sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    var upNextIssue: Comic? {
        guard model.current != nil,
              model.items.indices.contains(model.index),
              model.index == model.items.count - 1,
              let current = currentLibraryComic else { return nil }
        return library.adjacentIssue(to: current, offset: 1)
    }

    var upNextRemoteIssue: RemoteComic? {
        guard model.current != nil,
              model.items.indices.contains(model.index),
              model.index == model.items.count - 1,
              currentLibraryComic == nil else { return nil }
        return adjacentRemoteIssue(offset: 1)
    }

    private func adjacentIssue(offset: Int) -> Comic? {
        guard let current = currentLibraryComic else { return nil }
        return library.adjacentIssue(to: current, offset: offset)
    }

    private func adjacentRemoteIssue(offset: Int) -> RemoteComic? {
        guard let currentPage = model.currentComicKey else { return nil }
        return BrowseState.shared.adjacentIssue(currentPage: currentPage, offset: offset)
    }

    func openAdjacentRemoteIssue(_ comic: RemoteComic, startIndex: Int) {
        let origin = router.readerOrigin
        Task { @MainActor in
            do {
                try await PluginComicOpener.open(comic, router: router, origin: origin, startIndex: startIndex)
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    func navigateIssueBoundary(backward: Bool) {
        guard model.items.indices.contains(model.index) else { return }
        if let session = router.readingListSession {
            if backward, model.index <= session.bounds.lowerBound {
                openAdjacentReadingListStory(offset: -1)
            } else if !backward, model.index >= session.bounds.upperBound - 1 {
                openAdjacentReadingListStory(offset: 1)
            } else if backward { model.prev() }
            else { model.next() }
            return
        }
        if backward, model.index == 0 {
            if let previous = adjacentIssue(offset: -1) {
                router.openAdjacentIssue(previous, startIndex: -1)
            } else if let previous = adjacentRemoteIssue(offset: -1) {
                openAdjacentRemoteIssue(previous, startIndex: -1)
            } else {
                model.prev()
            }
        } else if !backward, model.index == model.items.count - 1 {
            if let next = adjacentIssue(offset: 1) {
                router.openAdjacentIssue(next, startIndex: 0)
            } else if let next = adjacentRemoteIssue(offset: 1) {
                openAdjacentRemoteIssue(next, startIndex: 0)
            } else {
                model.next()
            }
        } else if backward {
            model.prev()
        } else {
            model.next()
        }
    }

    func openAdjacentReadingListStory(offset: Int) {
        Task { @MainActor in
            do { try await router.openAdjacentReadingListEntry(offset: offset) }
            catch { flashToast(error.localizedDescription) }
        }
    }

    func handleSeriesTimelineSelection(_ comic: Comic, _ fraction: Double) {
        let knownCount = comic == currentLibraryComic
            ? model.items.count
            : max(comic.progress?.count ?? 0, comic.pageCount)

        let startIndex = ReaderTimelinePosition.page(at: fraction, count: knownCount)

        if comic == currentLibraryComic {
            if let startIndex {
                model.goTo(index: startIndex)
            } else {
                model.first()
            }
        } else if comic.isRemote {
            model.openRemote(comic, startIndex: startIndex)
        } else {
            model.open(urls: [comic.url], startIndex: startIndex)
        }
    }
}
