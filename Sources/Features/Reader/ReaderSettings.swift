import Foundation

/// User-facing reader preferences, persisted in `UserDefaults`. Read by the reader (`ContentView`)
/// and the page model (`AppModel`); editable in Settings → Reader.
@MainActor
@Observable
final class ReaderSettings {
    static let shared = ReaderSettings()

    enum ReadingLayout: String, CaseIterable, Identifiable {
        case pages, continuous
        var id: String { rawValue }
        var label: String { self == .pages ? "Pages" : "Continuous scroll" }
    }
    var readingLayout: ReadingLayout {
        didSet { UserDefaults.standard.set(readingLayout.rawValue, forKey: "reader.readingLayout") }
    }

    /// How a comic opens by default.
    /// - `horizontal`: everything shown as-is (portrait pages upright, landscape pages landscape).
    /// - `vertical`: portrait pages spun 90° to landscape; landscape pages shown as-is. (This is the
    ///   mode where "fit to width" applies — every page ends up wide.)
    enum DefaultView: String, CaseIterable, Identifiable {
        case horizontal, vertical
        var id: String { rawValue }
        var label: String { self == .horizontal ? "Horizontal" : "Vertical" }
        /// `readingPortrait` value: vertical spins portrait pages to landscape; horizontal doesn't.
        var rotated: Bool { self == .vertical }
    }

    /// How pages are arranged and how horizontal keyboard navigation is interpreted.
    /// Logical page order remains unchanged so saved progress continues to point at the same page.
    enum ReadingDirection: String, CaseIterable, Identifiable {
        case leftToRight, rightToLeft

        var id: String { rawValue }

        var label: String {
            switch self {
            case .leftToRight: return "Left to right"
            case .rightToLeft: return "Right to left"
            }
        }

        var isRightToLeft: Bool {
            self == .rightToLeft
        }

        /// Whether the physical right arrow advances to the next logical page.
        var rightArrowAdvances: Bool {
            !isRightToLeft
        }

    }

    var defaultView: DefaultView {
        didSet { UserDefaults.standard.set(defaultView.rawValue, forKey: Keys.defaultView) }
    }
    /// In **Vertical** view, wide pages fill the screen width and pan vertically instead of shrinking
    /// to fit the whole page. (No effect in Horizontal.)
    var fitWideToWidth: Bool {
        didSet { UserDefaults.standard.set(fitWideToWidth, forKey: Keys.fitWide) }
    }
    /// Show the thin reading progress timeline along the bottom of the reader.
    var showProgressBar: Bool {
        didSet { UserDefaults.standard.set(showProgressBar, forKey: Keys.progressBar) }
    }

    /// Which portion of the reader the bottom scrub timeline represents.
    enum TimelineScope: String, CaseIterable, Identifiable {
        case chapter, issue, series

        var id: String { rawValue }

        var label: String {
            switch self {
            case .chapter: return "Chapter"
            case .issue: return "Issue"
            case .series: return "Series"
            }
        }
    }

    /// Visual appearance only; both styles retain the same navigation and preview behavior.
    enum TimelineStyle: String, CaseIterable, Identifiable {
        case classic, minimal
        var id: String { rawValue }
        var label: String { self == .classic ? "Classic" : "Minimal" }
    }

    var timelineStyle: TimelineStyle {
        didSet { UserDefaults.standard.set(timelineStyle.rawValue, forKey: Keys.timelineStyle) }
    }

    /// Whether chapter boundaries are shown as markers on the Issue/Series timeline.
    var showChapterMarkers: Bool {
        didSet { UserDefaults.standard.set(showChapterMarkers, forKey: Keys.chapterMarkers) }
    }

    var timelineScope: TimelineScope {
        didSet { UserDefaults.standard.set(timelineScope.rawValue, forKey: Keys.timelineScope) }
    }

    var readingDirection: ReadingDirection {
        didSet { UserDefaults.standard.set(readingDirection.rawValue, forKey: Keys.readingDirection) }
    }

    private enum Keys {
        static let defaultView = "reader.defaultView"
        static let fitWide = "reader.fitWideToWidth"
        static let progressBar = "reader.showProgressBar"
        static let chapterMarkers = "reader.showChapterMarkers"
        static let timelineScope = "reader.timelineScope"
        static let timelineStyle = "reader.timelineStyle"
        static let readingDirection = "reader.readingDirection"
    }

    private init() {
        let d = UserDefaults.standard
        readingLayout = ReadingLayout(rawValue: d.string(forKey: "reader.readingLayout") ?? "") ?? .pages
        defaultView = DefaultView(rawValue: d.string(forKey: Keys.defaultView) ?? "") ?? .horizontal
        // Default the two toggles ON (their previous fixed behavior) unless the user changed them.
        fitWideToWidth = d.object(forKey: Keys.fitWide) as? Bool ?? true
        showProgressBar = d.object(forKey: Keys.progressBar) as? Bool ?? true
        showChapterMarkers = d.object(forKey: Keys.chapterMarkers) as? Bool ?? true
        timelineStyle = TimelineStyle(rawValue: d.string(forKey: Keys.timelineStyle) ?? "") ?? .minimal
        timelineScope = TimelineScope(
            rawValue: d.string(forKey: Keys.timelineScope) ?? ""
        ) ?? .issue
        readingDirection = ReadingDirection(
            rawValue: d.string(forKey: Keys.readingDirection) ?? ""
        ) ?? .leftToRight
    }
}

/// Lazily loads only visible issues' format preferences. Image rendering never reads the disk.
@MainActor @Observable
final class ComicFormatStore {
    static let shared = ComicFormatStore(willChange: { key in
        if ComicFormatStore.affects(key, comic: AppModel.shared.currentComicKey) { AppModel.shared.flushCurrentState() }
    }, didChange: { key in
        if ComicFormatStore.affects(key, comic: AppModel.shared.currentComicKey) { AppModel.shared.applyComicFormatPreference() }
    })
    // Missing means inherit; an explicit false lets an issue opt out of a horizontal series.
    private var flags: [String: Bool] = [:]
    @ObservationIgnored private var loaded: Set<String> = []
    @ObservationIgnored private var pending: [String: Task<Bool?, Never>] = [:]
    @ObservationIgnored private var lineages: [String: [String]] = [:]
    private(set) var generation = 0
    @ObservationIgnored private let stateURL: (String) -> URL
    @ObservationIgnored private let willChange: (String) -> Void
    @ObservationIgnored private let didChange: (String) -> Void

    init(stateURL: @escaping (String) -> URL = { CentralStore.stateURL(for: $0) },
         willChange: @escaping (String) -> Void = { _ in },
         didChange: @escaping (String) -> Void = { _ in }) {
        self.stateURL = stateURL; self.willChange = willChange; self.didChange = didChange
    }
    static func affects(_ key: String, comic: String?) -> Bool {
        guard let comic else { return false }
        return comic == key || (key.hasPrefix("/") && comic.hasPrefix(key.hasSuffix("/") ? key : key + "/"))
    }
    private static func lineage(_ key: String) -> [String] {
        guard key.hasPrefix("/") else { return [key] }
        var keys = [key]
        var url = URL(fileURLWithPath: key).standardizedFileURL
        while true {
            let parent = url.deletingLastPathComponent()
            guard parent.path != url.path else { break }
            keys.append(parent.path); url = parent
        }
        return keys
    }
    private func keys(for key: String) -> [String] {
        if let cached = lineages[key] { return cached }
        let keys = Self.lineage(key)
        lineages[key] = keys
        return keys
    }
    func isHorizontal(_ key: String?) -> Bool {
        guard let key else { return false }
        return keys(for: key).compactMap { flags[$0] }.first ?? false
    }
    func remember(_ horizontal: Bool?, for key: String) {
        if flags[key] != horizontal { flags[key] = horizontal }
        loaded.insert(key)
    }
    func invalidate() {
        flags = [:]; loaded = []; pending = [:]; generation &+= 1
    }
    func load(_ key: String) async {
        let started = generation
        for candidate in keys(for: key) {
            guard started == generation else { return }
            if loaded.contains(candidate) { continue }
            let job: Task<Bool?, Never>
            if let existing = pending[candidate] { job = existing }
            else {
                let url = stateURL(candidate)
                job = Task.detached(priority: .utility) {
                    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ComicState.self, from: $0) }?.horizontalFormat
                }
                pending[candidate] = job
            }
            let horizontal = await job.value
            guard started == generation else { return }
            // An edit made during a read takes precedence over that read's stale result.
            if !loaded.contains(candidate) { remember(horizontal, for: candidate) }
            pending[candidate] = nil
        }
    }
    func setHorizontal(_ enabled: Bool, for key: String) throws {
        // Read the parent rule before deciding whether clearing this flag needs an explicit opt-out.
        let parentKeys = Array(keys(for: key).dropFirst())
        for parent in parentKeys where !loaded.contains(parent) {
            remember(try readState(parent)?.horizontalFormat, for: parent)
        }
        let inherited = parentKeys.compactMap { flags[$0] }.first ?? false
        try setPreference(enabled ? true : (inherited ? false : nil), for: key)
    }

    /// One folder default covers future issues too. Clear descendant overrides so this explicit
    /// "all issues" action really applies to every current issue, including nested folders.
    func setHorizontal(_ enabled: Bool, forSeries folder: URL, comicKeys: [String]) throws {
        let key = folder.standardizedFileURL.path
        let descendants = Set(comicKeys.filter { $0 != key && Self.affects(key, comic: $0) }
            .flatMap { keys(for: $0).filter { $0 != key && Self.affects(key, comic: $0) } })
        let targets = [key] + descendants.sorted()
        // Preflight all state before changing any preference. Never replace damaged annotations.
        for target in targets { willChange(target) }
        let originals = try targets.map { target -> (key: String, data: Data?, date: Date?) in
            let url = stateURL(target)
            let data = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            if let data { _ = try JSONDecoder().decode(ComicState.self, from: data) }
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return (target, data, date)
        }
        var attempted: Set<String> = []
        do {
            attempted.insert(key)
            try setHorizontal(enabled, for: key)
            for child in descendants.sorted() where try readState(child)?.horizontalFormat != nil {
                attempted.insert(child)
                try setPreference(nil, for: child)
            }
        } catch {
            // Roll back preferences when a write fails; operations are serialized on MainActor.
            // Preserve any original file even when only one member of a series is unwritable.
            var unrestored = 0
            for original in originals where attempted.contains(original.key) {
                let url = stateURL(original.key)
                do {
                    if let data = original.data {
                        if (try? Data(contentsOf: url)) == data { continue }
                        try data.write(to: url, options: .atomic)
                        if let date = original.date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
                    } else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                } catch { unrestored += 1 }
            }
            invalidate()
            if unrestored > 0 { throw SeriesChangeFailure(cause: error, unrestored: unrestored) }
            throw error
        }
    }
    private struct SeriesChangeFailure: LocalizedError {
        let cause: Error
        let unrestored: Int
        var errorDescription: String? {
            "Could not update the series format: \(cause.localizedDescription) The previous format could not be restored for \(unrestored) item(s). Check file permissions and try again."
        }
    }
    private func readState(_ key: String) throws -> ComicState? {
        let url = stateURL(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: url))
    }
    private func setPreference(_ value: Bool?, for key: String) throws {
        willChange(key)
        let url = stateURL(key)
        var state = try readState(key) ?? ComicState()
        let previousDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        state.horizontalFormat = value
        state.path = key
        if state.lastPage == nil, state.readingQualified == nil { state.readingQualified = false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        if let previousDate { try? FileManager.default.setAttributes([.modificationDate: previousDate], ofItemAtPath: url.path) }
        remember(value, for: key)
        didChange(key)
        ReadingStateRevision.shared.changed()
    }
}
