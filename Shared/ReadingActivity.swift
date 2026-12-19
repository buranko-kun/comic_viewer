import Foundation

/// A sample counts at most one second, so a suspended reader cannot earn
/// reading time on wake. Each platform decides when a page is actually visible.
struct ReadingActivity: Sendable {
    private(set) var seconds: TimeInterval = 0
    private var visited = Set<Int>()
    var distinctPages: Int { visited.count }

    mutating func record(seconds interval: TimeInterval, page: Int) {
        guard interval.isFinite, interval > 0, page >= 0 else { return }
        seconds += min(interval, 1)
        visited.insert(page)
    }

    var qualifies: Bool { Self.qualifies(seconds: seconds, visited: distinctPages) }

    static func qualifies(seconds: TimeInterval, visited: Int) -> Bool {
        seconds.isFinite && (seconds >= 30 || (seconds >= 10 && visited >= 3))
    }
}

/// Page indexes in reader sessions and sharing messages are zero-based.
enum ReadingPosition {
    static func clamped(_ index: Int, count: Int) -> Int {
        count > 0 ? min(max(index, 0), count - 1) : 0
    }

    static func canSave(index: Int, count: Int, seconds: TimeInterval) -> Bool {
        count > 0 && (0..<count).contains(index) && seconds.isFinite
    }
}
