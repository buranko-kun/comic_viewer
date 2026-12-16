import Foundation

/// A single interpretation of saved, one-based comic progress for filters and collection rules.
/// Continue Reading and recent-activity shelves may apply stricter presentation thresholds.
enum ReadingStatus: Equatable, Sendable {
    case unread
    case inProgress
    case completed

    init(progress: ComicProgress?) {
        guard let progress else {
            self = .unread
            return
        }
        if progress.count > 0 && progress.page >= progress.count {
            self = .completed
        } else if progress.page > 1 {
            self = .inProgress
        } else {
            self = .unread
        }
    }

    static func of(_ progress: ComicProgress?) -> Self { Self(progress: progress) }
}
