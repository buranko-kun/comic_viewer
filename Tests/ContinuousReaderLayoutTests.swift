import XCTest
@testable import ComicViewer

final class ContinuousReaderLayoutTests: XCTestCase {
    func testIncrementalLayoutMatchesFullRebuildAfterResizeAndPageChanges() {
        var aspects: [CGFloat] = [1, 0.5, 2, 1]
        var layout = ContinuousReaderPageMetrics(aspects: aspects, width: 600)
        func check(_ width: CGFloat, _ firstChange: Int?) {
            layout.refresh(aspects: aspects, width: width, firstChange: firstChange)
            let full = ContinuousReaderPageMetrics(aspects: aspects, width: width)
            XCTAssertEqual(layout.starts, full.starts)
            XCTAssertEqual(layout.heights, full.heights)
            XCTAssertEqual(layout.totalHeight, full.totalHeight)
        }
        aspects[1] = 0.75
        aspects[3] = 0.3
        check(600, 1)
        check(600, nil)
        check(720, nil)
        aspects.append(0.1)
        check(720, nil)
        aspects.removeAll()
        check(720, nil)
    }

    func testAspectMetricsProduceStablePageOriginsAndTotalHeight() {
        let layout = ContinuousReaderPageMetrics(aspects: [1, 0.5, 2], width: 100)

        XCTAssertEqual(layout.heights, [100, 200, 50])
        XCTAssertEqual(layout.starts, [0, 100, 300])
        XCTAssertEqual(layout.totalHeight, 350)
        XCTAssertEqual(layout.page(at: 299), 1)
        XCTAssertEqual(layout.page(at: 300), 2)
    }

    func testVisibleRangeKeepsOnePageOfOverscanAndClampsAtEnds() {
        let layout = ContinuousReaderPageMetrics(aspects: Array(repeating: 1, count: 5), width: 100)

        XCTAssertEqual(layout.visiblePages(from: 0, through: 100), 0...2)
        XCTAssertEqual(layout.visiblePages(from: 300, through: 500), 2...4)
        XCTAssertNil(ContinuousReaderPageMetrics(aspects: [], width: 100).visiblePages(from: 0, through: 10))
    }

    func testScrollRestorationPreservesAnchorAndPendingPageJumpsTakePriority() {
        let layout = ContinuousReaderPageMetrics(aspects: [1, 0.5, 1], width: 100)

        XCTAssertEqual(layout.scrollOffset(anchorPage: 1, fraction: 0.25, pendingPage: nil, maximum: 400), 150)
        XCTAssertEqual(layout.scrollOffset(anchorPage: 0, fraction: 0.8, pendingPage: 2, maximum: 400), 300)
        XCTAssertEqual(layout.scrollOffset(anchorPage: 2, fraction: 1, pendingPage: nil, maximum: 250), 250)
    }
}
