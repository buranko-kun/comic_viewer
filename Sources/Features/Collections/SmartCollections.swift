import Foundation
import Observation

/// Per-smart-list dismissals. Hiding a comic from one derived list leaves its reading state and
/// other smart-list memberships intact. A new read clears the effective dismissal automatically.
@MainActor
@Observable
final class SmartCollectionDismissalStore {
    static let shared = SmartCollectionDismissalStore()
    private(set) var revision = 0
    private var dismissedAt: [String: Double]
    private let defaultsKey = "smartCollections.dismissedItems"

    private init() {
        dismissedAt = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
    }

    func hide(_ comic: Comic, from kind: SmartCollectionKind) {
        dismissedAt[key(for: comic, kind: kind)] = Date().timeIntervalSince1970
        persist()
        revision &+= 1
    }

    func isHidden(_ comic: Comic, from kind: SmartCollectionKind) -> Bool {
        // Reading the observable revision makes smart-list views refresh after context-menu use.
        _ = revision
        guard let hiddenTime = dismissedAt[key(for: comic, kind: kind)] else { return false }
        let lastRead = CentralStore.lastReadDate(forKey: comic.readingKey)?.timeIntervalSince1970 ?? 0
        return lastRead <= hiddenTime
    }

    func relocate(from source: URL, to destination: URL) {
        var moved: [String: Double] = [:]
        for (key, time) in dismissedAt {
            guard let divider = key.firstIndex(of: "|") else { moved[key] = time; continue }
            let path = String(key[key.index(after: divider)...])
            let updated = LibraryModel.relocatedPath(path, from: source.path, to: destination.path) ?? path
            moved[String(key[...divider]) + updated] = time
        }
        dismissedAt = moved
        persist()
        revision &+= 1
    }

    var snapshot: [String: Double] { dismissedAt }

    private func key(for comic: Comic, kind: SmartCollectionKind) -> String {
        "\(kind.rawValue)|\(comic.readingKey)"
    }

    private func persist() {
        UserDefaults.standard.set(dismissedAt, forKey: defaultsKey)
    }
}

/// Built-in, dynamic collections derived from the library and streamed reading history.
/// Smart collections are intentionally not persisted: their contents always reflect current library state.
enum SmartCollectionKind: String, CaseIterable, Identifiable, Sendable {
    case continueReading
    case recentlyRead
    case unread
    case completed
    case withChapters
    case recentlyAdded
    case offline
    case upNext
    case rediscover

    var id: String { rawValue }

    var title: String {
        switch self {
        case .continueReading: return "Continue Reading"
        case .recentlyRead: return "Recently Read"
        case .unread: return "Unread"
        case .completed: return "Completed"
        case .withChapters: return "With Chapters"
        case .recentlyAdded: return "Recently Added"
        case .offline: return "Offline"
        case .upNext: return "Up Next"
        case .rediscover: return "Rediscover"
        }
    }

    var icon: String {
        switch self {
        case .continueReading: return "play.circle.fill"
        case .recentlyRead: return "clock.arrow.circlepath"
        case .unread: return "circle"
        case .completed: return "checkmark.circle.fill"
        case .withChapters: return "bookmark.fill"
        case .recentlyAdded: return "sparkles"
        case .offline: return "checkmark.icloud"
        case .upNext: return "forward.end"
        case .rediscover: return "shuffle"
        }
    }

    var subtitle: String {
        switch self {
        case .continueReading: return "Pick up where you left off"
        case .recentlyRead: return "Your latest reading activity"
        case .unread: return "Never started"
        case .completed: return "Finished comics"
        case .withChapters: return "Comics with chapter markers"
        case .recentlyAdded: return "New series and comics in your library"
        case .offline: return "Downloaded issues ready to read without internet"
        case .upNext: return "The next unread issues in your local series"
        case .rediscover: return "Unread comics from your library"
        }
    }

    @MainActor
    static func homeShelves(in library: LibraryModel) -> [(kind: SmartCollectionKind, comics: [Comic])] {
        allCases.compactMap { kind in
            let comics = kind.comics(in: library)
            return comics.isEmpty ? nil : (kind, comics)
        }
    }

    @MainActor
    func comics(in library: LibraryModel) -> [Comic] {
        let local = library.comics.filter { !$0.isRemote }
        let dismissals = SmartCollectionDismissalStore.shared

        func visible(_ comics: [Comic]) -> [Comic] {
            comics.filter { !dismissals.isHidden($0, from: self) }
        }

        switch self {
        case .upNext, .rediscover:
            return library.homeSnapshot?.shelves.first { $0.kind == self }?.comics ?? []
        case .continueReading:
            return visible(library.continueReading)

        case .recentlyRead:
            return visible(library.recentlyRead)

        case .unread:
            return visible(local
                .filter { ReadingStatus.of($0.progress) == .unread }
                .sorted(by: titleSort))

        case .completed:
            return visible(local
                .filter { ReadingStatus.of($0.progress) == .completed }
                .sorted(by: titleSort))

        case .withChapters:
            return visible(local
                .filter { $0.chapterCount > 0 }
                .sorted(by: titleSort))

        case .recentlyAdded:
            return RecentlyAddedEntry.grouped(visible(local), roots: library.folders).map(\.comic)
        case .offline:
            return visible(library.offlineComics.sorted(by: titleSort))
        }
    }

    private func titleSort(_ lhs: Comic, _ rhs: Comic) -> Bool {
        lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    private func creationDate(for url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
}
