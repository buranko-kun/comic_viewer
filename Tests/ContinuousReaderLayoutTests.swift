import XCTest
@testable import ComicViewer

final class ContinuousReaderLayoutTests: XCTestCase {
    func testCoverLookaheadReversesAndStopsAtGridEdges() {
        XCTAssertEqual(CoverLookahead.targets(visible: 2...5, previous: 1, count: 10, limit: 2), [6, 7])
        XCTAssertEqual(CoverLookahead.targets(visible: 2...5, previous: 3, count: 10, limit: 4), [1, 0])
        XCTAssertEqual(CoverLookahead.targets(visible: 0...2, previous: 1, count: 10, limit: 2), [])
        XCTAssertEqual(CoverLookahead.targets(visible: 7...9, previous: nil, count: 10, limit: 2), [])
        XCTAssertEqual(CoverLookahead.targets(visible: 0...2, previous: nil, count: 0, limit: 2), [])
    }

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

    func testScrollingLayoutBenchmark() {
        let aspects = (0..<2000).map { CGFloat(60 + $0 % 20) / 100 }
        func run(rebuild: Bool) -> (ranges: [ClosedRange<Int>], ms: Double) {
            var metrics = ContinuousReaderPageMetrics(aspects: aspects, width: 900)
            var ranges: [ClosedRange<Int>] = []
            let start = ReaderPerformance.now()
            for step in 0..<500 {
                if rebuild {
                    metrics = ContinuousReaderPageMetrics(aspects: aspects, width: 900)
                } else {
                    metrics.refresh(aspects: aspects, width: 900, firstChange: nil)
                }
                let y = CGFloat(step * 140)
                if let range = metrics.visiblePages(from: y, through: y + 1000) { ranges.append(range) }
            }
            return (ranges, ReaderPerformance.milliseconds(since: start))
        }
        let baseline = run(rebuild: true)
        let cached = run(rebuild: false)
        XCTAssertEqual(baseline.ranges, cached.ranges)
        XCTAssertEqual(cached.ranges.count, 500)
        print("SCROLL_LAYOUT pages=2000 updates=500 rebuild_ms=\(baseline.ms) cached_ms=\(cached.ms)")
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
