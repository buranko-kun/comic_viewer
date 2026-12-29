import Foundation

/// Owns reader navigation state and chapter semantics for the currently opened page set.
///
/// This is a value type so mutations remain visible through ReaderSession's @Observable storage
/// without introducing a second observable object graph.
struct ReaderNavigation {
    private(set) var items: [URL] = []
    private(set) var index = 0
    private var direction = 1

    private(set) var chapters: Set<String> = []
    private(set) var chapterNames: [String: String] = [:]

    private var bookmarkNames: [String: String] = [:]
    private var folder: URL?
    private var lastPage: String?
    private var pageKeys: [String] = []
    private var presentPageKeys: Set<String> = []
    private var resolvedChapterFiles: Set<String> = []
    private var resolvedChapterIndices: [Int] = []

    mutating func configure(items: [URL], folder: URL?) {
        self.items = items
        self.folder = folder
        pageKeys = items.map { pageKey(for: $0) }
        presentPageKeys = Set(pageKeys)
        index = 0
        direction = 1
        resetState()
        loadBookmarkChapters()
        rebuildChapterIndex()
    }

    mutating func loadState(_ state: ComicState?) {
        defer { rebuildChapterIndex() }
        chapters = []
        chapterNames = [:]
        lastPage = nil

        guard let state else { return }

        let present = presentPageKeys

        chapters = Set(state.chapters.compactMap { key in
            if present.contains(key) {
                return key
            }
            return legacyPageKey(for: key)
        })

        for (key, name) in state.chapterNames {
            if present.contains(key) {
                chapterNames[key] = name
            } else if let mapped = legacyPageKey(for: key) {
                chapterNames[mapped] = name
            }
        }

        if let saved = state.lastPage {
            lastPage = present.contains(saved)
                ? saved
                : legacyPageKey(
                    for: saved,
                    preferredIndex: state.lastIndex
                )
        }
    }

    func resumeIndex() -> Int? {
        guard let lastPage else { return nil }
        return pageKeys.firstIndex(of: lastPage)
    }

    func makeState(comicKey: String?) -> ComicState {
        let ordered = orderedChapterIndices().map { pageKeys[$0] }
        let names = chapterNames.filter { chapters.contains($0.key) }

        return ComicState(
            version: 3,
            chapters: ordered,
            chapterNames: names,
            lastPage: lastPage,
            lastIndex: lastPage == nil ? nil : index,
            pageCount: lastPage == nil ? nil : items.count,
            manualRotate: nil,
            path: comicKey
        )
    }

    // MARK: Page navigation

    @discardableResult
    mutating func next() -> Bool {
        move(1)
    }

    @discardableResult
    mutating func prev() -> Bool {
        move(-1)
    }

    @discardableResult
    mutating func first() -> Bool {
        setIndex(0)
    }

    @discardableResult
    mutating func last() -> Bool {
        setIndex(items.count - 1)
    }

    @discardableResult
    mutating func goTo(index: Int) -> Bool {
        setIndex(index)
    }

    // MARK: Chapters

    var isCurrentChapter: Bool {
        guard index < items.count else { return false }
        return chapterFiles().contains(pageKeys[index])
    }

    var orderedChapters: [(page: Int, name: String)] {
        orderedChapterIndices().enumerated().map { ordinal, idx in
            (
                page: idx + 1,
                name: chapterLabel(at: idx, ordinal: ordinal + 1)
            )
        }
    }

    var chapterEntries: [
        (ordinal: Int, page: Int, index: Int, url: URL, name: String)
    ] {
        orderedChapterIndices().enumerated().map { ordinal, idx in
            (
                ordinal: ordinal + 1,
                page: idx + 1,
                index: idx,
                url: items[idx],
                name: chapterLabel(at: idx, ordinal: ordinal + 1)
            )
        }
    }

    var readingProgress: Double {
        guard !items.isEmpty else { return 0 }

        let idxs = orderedChapterIndices()
        guard !idxs.isEmpty else {
            return Double(index + 1) / Double(items.count)
        }

        let start = idxs.last { $0 <= index } ?? 0
        let next = idxs.first { $0 > start } ?? items.count

        return Double(index - start + 1) / Double(max(1, next - start))
    }

    @discardableResult
    mutating func toggleChapter() -> String {
        guard index < items.count else { return "No image" }

        let key = pageKey(for: items[index])

        if chapters.contains(key) {
            chapters.remove(key)
            rebuildChapterIndex()
            return chapters.isEmpty
                ? "Chapter removed"
                : "Chapter removed  (\(chapters.count) left)"
        }

        chapters.insert(key)
        rebuildChapterIndex()
        let ordered = orderedChapterIndices()
        let ordinal = (ordered.firstIndex(of: index) ?? 0) + 1
        return "Chapter \(ordinal) of \(ordered.count) set"
    }

    @discardableResult
    mutating func nextChapter() -> String {
        jumpChapter(forward: true)
    }

    @discardableResult
    mutating func prevChapter() -> String {
        jumpChapter(forward: false)
    }

    @discardableResult
    mutating func firstOfChapter() -> Bool {
        let idxs = orderedChapterIndices()
        return setIndex(idxs.last { $0 <= index } ?? 0)
    }

    @discardableResult
    mutating func lastOfChapter() -> Bool {
        let nextStart = orderedChapterIndices().first { $0 > index }
        return setIndex(nextStart.map { $0 - 1 } ?? (items.count - 1))
    }

    @discardableResult
    mutating func jumpToChapter(orderedIndex: Int) -> Bool {
        let idxs = orderedChapterIndices()
        guard idxs.indices.contains(orderedIndex) else { return false }
        return setIndex(idxs[orderedIndex])
    }

    @discardableResult
    mutating func renameChapter(atIndex i: Int, to name: String) -> Bool {
        guard items.indices.contains(i) else { return false }

        let key = pageKey(for: items[i])
        guard chapterFiles().contains(key) else { return false }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            chapterNames[key] = nil
        } else {
            chapterNames[key] = trimmed
        }
        return true
    }

    @discardableResult
    mutating func deleteChapter(atIndex i: Int) -> Bool {
        guard items.indices.contains(i) else { return false }

        let key = pageKey(for: items[i])
        chapters.remove(key)
        chapterNames[key] = nil
        rebuildChapterIndex()
        return true
    }

    // MARK: Prefetch support

    func neighbors() -> [URL] {
        guard !items.isEmpty else { return [] }

        var result: [URL] = []
        if index + 1 < items.count { result.append(items[index + 1]) }
        if index > 0 { result.append(items[index - 1]) }
        if index + 2 < items.count { result.append(items[index + 2]) }
        return result
    }

    func remoteNeighbors(ahead: Int = 5, includeTail: Bool = false) -> [URL] {
        var distances = Array(1...max(1, ahead)) + [-1]
        if includeTail && items.count <= 48 && ahead < items.count {
            distances += Array((ahead + 1)...items.count)
        }
        return distances.compactMap { distance in
            let position = index + direction * distance
            return items.indices.contains(position) ? items[position] : nil
        }
    }

    // MARK: Identity

    func pageKey(for url: URL) -> String {
        if url.isFileURL, let folder {
            let base = folder.standardizedFileURL.path
            let path = url.standardizedFileURL.path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(prefix) {
                return String(path.dropFirst(prefix.count))
            }
        }
        return url.absoluteString
    }

    func contains(_ url: URL) -> Bool {
        items.contains(url)
    }

    // MARK: Private

    private mutating func resetState() {
        chapters = []
        chapterNames = [:]
        bookmarkNames = [:]
        lastPage = nil
    }

    private mutating func loadBookmarkChapters() {
        bookmarkNames = [:]
        guard let folder, let info = ComicInfo.load(fromFolder: folder) else { return }

        for bookmark in info.bookmarks where items.indices.contains(bookmark.imageIndex) {
            bookmarkNames[
                pageKey(for: items[bookmark.imageIndex])
            ] = bookmark.name
        }
    }

    private mutating func setIndex(_ requested: Int) -> Bool {
        guard items.indices.contains(requested) else { return false }

        if requested != index { direction = requested > index ? 1 : -1 }
        index = requested
        lastPage = pageKeys[requested]
        return true
    }

    private mutating func move(_ delta: Int) -> Bool {
        guard !items.isEmpty else { return false }
        return setIndex(index + delta)
    }

    private mutating func jumpChapter(forward: Bool) -> String {
        let idxs = orderedChapterIndices()
        guard !idxs.isEmpty else { return "No chapters" }

        let target = forward
            ? (idxs.first { $0 > index } ?? idxs.first!)
            : (idxs.last { $0 < index } ?? idxs.last!)

        _ = setIndex(target)

        let ordinal = (idxs.firstIndex(of: target) ?? 0) + 1
        return "Chapter \(ordinal) of \(idxs.count)"
    }

    private func chapterFiles() -> Set<String> {
        resolvedChapterFiles
    }

    private func orderedChapterIndices() -> [Int] {
        resolvedChapterIndices
    }

    /// Page identities and chapter boundaries change only when pages or markers change,
    /// not when the reader advances. Avoid repeatedly resolving every URL on the UI thread.
    private mutating func rebuildChapterIndex() {
        resolvedChapterFiles = chapters.union(bookmarkNames.keys).intersection(presentPageKeys)
        resolvedChapterIndices = pageKeys.indices.filter { resolvedChapterFiles.contains(pageKeys[$0]) }
    }

    private func chapterLabel(at i: Int, ordinal: Int) -> String {
        let key = pageKeys[i]
        return chapterNames[key] ?? bookmarkNames[key] ?? "Chapter \(ordinal)"
    }

    private func legacyPageKey(for basename: String, preferredIndex: Int? = nil) -> String? {
        let matches = items.enumerated().filter {
            $0.element.lastPathComponent == basename
        }

        if matches.count == 1, let match = matches.first {
            return pageKey(for: match.element)
        }

        if let preferredIndex,
           items.indices.contains(preferredIndex),
           items[preferredIndex].lastPathComponent == basename {
            return pageKey(for: items[preferredIndex])
        }

        return nil
    }
}

/// Shared by number-row and keypad input. Time is monotonic and injectable for tests.
struct ReaderNumberInput {
    static let delay: TimeInterval = 1
    private(set) var digits = ""
    private(set) var deadline: TimeInterval?
    var number: Int? { Int(digits).flatMap { $0 > 0 ? $0 : nil } }

    mutating func append(_ digit: Int, at time: TimeInterval) {
        guard (0...9).contains(digit) else { return }
        if let deadline, time >= deadline { cancel() }
        digits += String(digit)
        deadline = time + Self.delay
    }

    /// Prefer the combined number; otherwise start a fresh prefix with the latest digit.
    mutating func resolve(maximum: Int) -> Int? {
        if let number, number <= maximum { return number }
        guard digits.count > 1, let last = digits.last, let digit = last.wholeNumberValue,
              digit > 0, digit <= maximum else { return nil }
        digits = String(last)
        return digit
    }

    mutating func removeLast(at time: TimeInterval) {
        if !digits.isEmpty { digits.removeLast() }
        deadline = digits.isEmpty ? nil : time + Self.delay
    }

    mutating func cancel() { digits = ""; deadline = nil }
}

/// Checks only immediate sibling comics and small metadata entries, on its own executor.
/// It never extracts page images or performs a recursive library scan.
actor NumberedIssueNavigator {
    static let shared = NumberedIssueNavigator()

    enum Failure: LocalizedError {
        case noFolder, standaloneFolder, outsideRange(Int), containsChapters, cannotInspect
        var errorDescription: String? {
            switch self {
            case .noFolder: return "No local issue folder is available."
            case .standaloneFolder: return "Number shortcuts only select chapters in standalone comics."
            case .outsideRange(let count): return "Choose an issue from 1 to \(count)."
            case .containsChapters: return "This folder contains chapters. Open an issue and use its chapter numbers."
            case .cannotInspect: return "Couldn't check this folder for chapters."
            }
        }
    }

    private struct Inspection {
        let archive: ArchiveFingerprint
        let sidecar: ArchiveFingerprint?
        let hasChapters: Bool
    }
    private var inspections: [URL: Inspection] = [:]

    static func ordered(_ urls: [URL]) -> [URL] {
        urls.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    func target(number: Int, current: URL, libraryRoots: [URL] = []) throws -> URL {
        guard current.isFileURL else { throw Failure.noFolder }
        let current = current.standardizedFileURL
        let parent = current.deletingLastPathComponent()
        guard LibraryIssueNavigation.isSeriesFolder(parent, roots: libraryRoots) else { throw Failure.standaloneFolder }
        let children = try FileManager.default.contentsOfDirectory(at: parent,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles])
        let siblings = Self.ordered(try children.filter { url in
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isRegularFile == true { return ArchiveExtractor.isArchive(url) }
            return values.isDirectory == true && !FileScanner.scan(url).isEmpty
        }.map(\.standardizedFileURL))
        guard siblings.contains(current), !siblings.isEmpty else { throw Failure.noFolder }
        guard number > 0, number <= siblings.count else { throw Failure.outsideRange(siblings.count) }
        for sibling in siblings {
            try Task.checkCancellation()
            let state = CentralStore.loadState(forKey: CentralStore.key(for: sibling))
            if !(state?.chapters.isEmpty ?? true) { throw Failure.containsChapters }
            if try hasEmbeddedChapters(sibling) { throw Failure.containsChapters }
        }
        try Task.checkCancellation()
        return siblings[number - 1]
    }

    private func hasEmbeddedChapters(_ url: URL) throws -> Bool {
        guard ArchiveExtractor.isArchive(url) else {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            guard files.contains(where: { $0.lastPathComponent.caseInsensitiveCompare(ComicInfo.fileName) == .orderedSame }) else { return false }
            guard let info = ComicInfo.load(fromFolder: url) else { throw Failure.cannotInspect }
            return !info.bookmarks.isEmpty
        }
        guard let fingerprint = ArchiveFingerprint(archive: url) else { throw Failure.cannotInspect }
        let sidecar = ComicInfo.sidecarURL(forArchive: url)
        let sidecarFingerprint = ArchiveFingerprint(archive: sidecar)
        if let cached = inspections[url], cached.archive == fingerprint, cached.sidecar == sidecarFingerprint {
            return cached.hasChapters
        }
        var hasChapters = false
        if sidecarFingerprint != nil {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try FileManager.default.copyItem(at: sidecar, to: tmp.appendingPathComponent(ComicInfo.fileName))
            guard let info = ComicInfo.load(fromFolder: tmp) else { throw Failure.cannotInspect }
            hasChapters = !info.bookmarks.isEmpty
        } else {
            guard let listing = ArchiveExtractor.list(url), !listing.type.isEmpty else { throw Failure.cannotInspect }
            if let entry = listing.entries.first(where: {
                ($0 as NSString).lastPathComponent.caseInsensitiveCompare(ComicInfo.fileName) == .orderedSame
            }) {
                guard !entry.hasPrefix("/"), !(entry as NSString).pathComponents.contains("..") else { throw Failure.cannotInspect }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                ArchiveExtractor.extractEntries(url, [entry], into: tmp)
                guard let info = ComicInfo.load(fromFolder: tmp.appendingPathComponent(entry).deletingLastPathComponent()) else {
                    throw Failure.cannotInspect
                }
                hasChapters = !info.bookmarks.isEmpty
            }
        }
        guard ArchiveFingerprint(archive: url) == fingerprint,
              ArchiveFingerprint(archive: sidecar) == sidecarFingerprint else { throw Failure.cannotInspect }
        if inspections.count >= 256 { inspections.removeAll() }
        inspections[url] = Inspection(archive: fingerprint, sidecar: sidecarFingerprint, hasChapters: hasChapters)
        return hasChapters
    }
}


/// A shared library container does not imply that its comics belong to one series.
enum LibraryIssueNavigation {
    static func isSeriesFolder(_ folder: URL, roots: [URL]) -> Bool {
        let folder = folder.standardizedFileURL
        guard folder.lastPathComponent.caseInsensitiveCompare("Comics") != .orderedSame else { return false }
        return !roots.contains { $0.standardizedFileURL.path == folder.path }
    }
}
