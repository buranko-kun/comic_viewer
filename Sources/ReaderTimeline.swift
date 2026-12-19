import SwiftUI

struct ReaderTimeline: View {
    let navigation: ReaderIssueNavigator
    let readerSettings: ReaderSettings
    let thumbCache: ThumbnailCache
    private var model: AppModel { navigation.model }

    @ViewBuilder
    var body: some View {
        if model.current != nil, readerSettings.showProgressBar {
            VStack(spacing: 0) {
                Spacer(minLength: 0)

                readerTimeline
                    .padding(.horizontal, readerSettings.timelineStyle == .minimal ? 0 : 8)
                    .padding(.vertical, 3)
            }
        }
    }

    @ViewBuilder
    private var readerTimeline: some View {
        switch readerSettings.timelineScope {
        case .chapter:
            chapterTimeline
        case .issue:
            issueTimeline
        case .series:
            seriesTimeline
        }
    }

    private var issueTimeline: some View {
        PageScrubber(
            urls: model.items,
            currentIndex: model.index,
            readingDirection: readerSettings.readingDirection,
            cache: thumbCache,
            style: readerSettings.timelineStyle,
            showChapterMarkers: readerSettings.showChapterMarkers,
            chapterIndices: model.chapterEntries.map(\.index),
            onSelect: { index in
                model.goTo(index: index)
            }
        )
    }

    @ViewBuilder
    private var chapterTimeline: some View {
        if let range = ReaderTimelinePosition.chapter(at: model.index, count: model.items.count,
                                                      markers: model.chapterEntries.map(\.index)) {
            PageScrubber(
                urls: Array(model.items[range]),
                currentIndex: model.index - range.lowerBound,
                readingDirection: readerSettings.readingDirection,
                cache: thumbCache,
                style: readerSettings.timelineStyle,
                showChapterMarkers: false,
                chapterIndices: [],
                onSelect: { index in
                    model.goTo(index: range.lowerBound + index)
                }
            )
        } else {
            issueTimeline
        }
    }

    @ViewBuilder
    private var seriesTimeline: some View {
        let comics = navigation.seriesTimelineComics
        if comics.count > 1, let current = navigation.currentLibraryComic {
            SeriesScrubber(
                comics: comics,
                currentComicKey: current.readingKey,
                currentIndex: model.index,
                currentPageCount: model.items.count,
                showChapterMarkers: readerSettings.showChapterMarkers,
                chapterIndices: model.chapterEntries.map(\.index),
                readingDirection: readerSettings.readingDirection,
                cache: thumbCache,
                style: readerSettings.timelineStyle,
                onSelect: navigation.handleSeriesTimelineSelection
            )
        } else {
            issueTimeline
        }
    }
}

/// Page positions are zero based. A marker belongs to the chapter it starts.
enum ReaderTimelinePosition {
    static func chapter(at index: Int, count: Int, markers: [Int]) -> Range<Int>? {
        guard (0..<max(0, count)).contains(index) else { return nil }
        let start = markers.last(where: { $0 <= index }) ?? 0
        let end = markers.first(where: { $0 > index }) ?? count
        guard start >= 0, end <= count, start < end else { return nil }
        return start..<end
    }

    static func nextChapter(at index: Int, markers: [Int]) -> Int? {
        guard let current = markers.lastIndex(where: { $0 <= index }),
              markers.indices.contains(current + 1), markers[current + 1] == index + 1 else { return nil }
        return current + 1
    }

    static func page(at fraction: Double, count: Int) -> Int? {
        guard count > 1, fraction.isFinite else { return nil }
        return Int((min(max(fraction, 0), 1) * Double(count - 1)).rounded())
    }
}
