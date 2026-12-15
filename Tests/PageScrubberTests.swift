import XCTest
import CoreGraphics

@testable import ComicViewer

final class PageScrubberTests: XCTestCase {
    func testChapterProgressMovesAcrossBoundariesAndStopsAtChapterLength() {
        let chapter = ChapterReadingProgress(start: 5, end: 15, currentIndex: 8)
        XCTAssertEqual(chapter.read, 4)
        XCTAssertEqual(chapter.total, 10)
        XCTAssertEqual(chapter.fraction, 0.4)
        XCTAssertTrue(chapter.isCurrent)
        XCTAssertFalse(chapter.isComplete)
        let completed = ChapterReadingProgress(start: 5, end: 15, currentIndex: 15)
        XCTAssertTrue(completed.isComplete)
        XCTAssertFalse(completed.isCurrent)
        let next = ChapterReadingProgress(start: 15, end: 22, currentIndex: 15)
        XCTAssertEqual(next.read, 1)
        XCTAssertTrue(next.isCurrent)
        XCTAssertEqual(ChapterReadingProgress(start: 15, end: 22, currentIndex: 21).fraction, 1)
        XCTAssertEqual(ChapterReadingProgress(start: 5, end: 15, currentIndex: 50).read, 10)
    }

    func testUnreadResetAndEmptyChaptersHaveNoProgress() {
        for index in [nil, 0] as [Int?] {
            let progress = ChapterReadingProgress(start: 5, end: 15, currentIndex: index)
            XCTAssertEqual(progress.read, 0)
            XCTAssertFalse(progress.isComplete)
            XCTAssertFalse(progress.isCurrent)
        }
        let empty = ChapterReadingProgress(start: 5, end: 5, currentIndex: 8)
        XCTAssertEqual(empty.fraction, 0)
        XCTAssertFalse(empty.isComplete)
    }

    func testTargetIndexMapsAcrossLeftToRightTimeline() {
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 0,
                width: 100,
                count: 11,
                direction: .leftToRight
            ),
            0
        )
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 50,
                width: 100,
                count: 11,
                direction: .leftToRight
            ),
            5
        )
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 100,
                width: 100,
                count: 11,
                direction: .leftToRight
            ),
            10
        )
    }

    func testTargetIndexReversesForRightToLeft() {
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 0,
                width: 100,
                count: 11,
                direction: .rightToLeft
            ),
            10
        )
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 100,
                width: 100,
                count: 11,
                direction: .rightToLeft
            ),
            0
        )
    }

    func testTargetClampsAtBounds() {
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: -20,
                width: 100,
                count: 10,
                direction: .leftToRight
            ),
            0
        )
        XCTAssertEqual(
            PageScrubber.targetIndex(
                x: 140,
                width: 100,
                count: 10,
                direction: .leftToRight
            ),
            9
        )
    }
}
