import SwiftUI
import AppKit
import Darwin

/// A single portable payload lets local and online cards travel into collections.
extension CollectionItem {
    var dragValue: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return "comicviewer:item:" + data.base64EncodedString()
    }

    static func fromDrag(_ value: String) -> CollectionItem? {
        let prefix = "comicviewer:item:"
        guard value.hasPrefix(prefix), let data = Data(base64Encoded: String(value.dropFirst(prefix.count))) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

@MainActor
enum OrganizationPrompt {
    static func name(title: String, value: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    static func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { let alert = NSAlert(error: error); alert.runModal() }
    }
}

/// File operations never replace an existing item and never move a folder into itself.
/// State files are staged before the source moves; any failure restores the original paths.
@MainActor
extension LibraryModel {
    static func validateName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
    }

    @discardableResult
    func createSubfolder(named name: String, in parent: URL) throws -> URL {
        try Self.validateName(name)
        let destination = parent.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        recordCreatedFolder(destination)
        rescan()
        return destination
    }

    func relocate(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let source = source.standardizedFileURL
        let destination = destination.standardizedFileURL
        guard source.isFileURL, destination.isFileURL, source != destination else { return }
        let resolvedSource = source.resolvingSymlinksInPath().path
        let resolvedDestination = destination.resolvingSymlinksInPath().path
        guard !resolvedDestination.hasPrefix(resolvedSource + "/") else { throw CocoaError(.fileWriteInvalidFileName) }
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        flushReader(nil)

        let known = [source.path] + comics.map { $0.url.path } + Array(LibraryLocationIndex.load(locationIndexURL).locations.keys)
        let staged = try LibraryStateRelocation.stage(from: source, to: destination, knownPaths: known)
        var movedFile = false
        var movedSidecar = false
        do {
            try fm.moveItem(at: source, to: destination)
            movedFile = true
            movedSidecar = try LibraryStateRelocation.moveSidecar(from: source, to: destination)
            try relocationCollections?.relocateReferences(from: source, to: destination)
        } catch {
            if movedSidecar { try? fm.moveItem(at: ComicInfo.sidecarURL(forArchive: destination), to: ComicInfo.sidecarURL(forArchive: source)) }
            if movedFile { try? fm.moveItem(at: destination, to: source) }
            if fm.fileExists(atPath: source.path) { staged.rollback() }
            throw error
        }
        staged.commit()
        var locations = LibraryLocationIndex.load(locationIndexURL)
        locations.remap(from: source, to: destination)
        locations.register(destination, root: folders.contains(source))
        if let locationIndexURL { try? locations.save(locationIndexURL) }
        finishRelocation(from: source, to: destination)
        rescan()
    }

    func finishRelocation(from source: URL, to destination: URL) {
        updateRootAfterMove(from: source, to: destination)
        SmartCollectionDismissalStore.shared.relocate(from: source, to: destination)
        LibraryCardOrder.shared.relocate(from: source, to: destination)
        if persistsLibraryConfiguration { AppRouter.shared.relocateLibraryPaths(from: source, to: destination) }
        ComicFormatStore.shared.invalidate()
        if let key = AppModel.shared.currentComicKey {
            Task { await ComicFormatStore.shared.load(key) }
        }
        ReadingStateRevision.shared.changed()
    }

    nonisolated static func relocatedViewKey(_ key: String, from source: String, to destination: String) -> String {
        var result = key
        var searchStart = result.startIndex
        while let range = result.range(of: source, range: searchStart..<result.endIndex) {
            if range.upperBound == result.endIndex || result[range.upperBound] == "/" {
                let offset = result.distance(from: result.startIndex, to: range.lowerBound)
                result.replaceSubrange(range, with: destination)
                searchStart = result.index(result.startIndex, offsetBy: offset + destination.count)
            } else { searchStart = range.upperBound }
        }
        return result
    }

    nonisolated static func canonicalPath(_ path: String) -> String {
        LibraryPaths.canonicalPath(path)
    }

    nonisolated static func relocatedPath(_ path: String, from source: String, to destination: String) -> String? {
        LibraryPaths.relocatedPath(path, from: source, to: destination)
    }
}

enum LibraryPaths {
    /// Resolve existing ancestors too, so a disappeared old path still compares correctly across
    /// filesystem aliases (Foundation may expose /var and /private/var for the same file).
    static func canonicalPath(_ path: String) -> String {
        var ancestor = path
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor), ancestor != "/" {
            let url = URL(fileURLWithPath: ancestor)
            suffix.insert(url.lastPathComponent, at: 0)
            ancestor = url.deletingLastPathComponent().path
        }
        guard let resolved = realpath(ancestor, nil) else { return path }
        defer { free(resolved) }
        return suffix.reduce(String(cString: resolved)) { URL(fileURLWithPath: $0).appendingPathComponent($1).path }
    }

    static func relocatedPath(_ path: String, from source: String, to destination: String) -> String? {
        if path == source { return destination }
        if path.hasPrefix(source + "/") { return destination + path.dropFirst(source.count) }
        guard path.hasPrefix("/"), source.hasPrefix("/") else { return nil }
        let canonical = canonicalPath(path), base = canonicalPath(source)
        if canonical == base { return destination }
        guard canonical.hasPrefix(base + "/") else { return nil }
        return destination + canonical.dropFirst(base.count)
    }
}

/// Persistent custom order is scoped to a folder, so arranging one view leaves others alone.
@MainActor
@Observable
final class LibraryCardOrder {
    static let shared = LibraryCardOrder()
    private var orders: [String: [String]] = UserDefaults.standard.dictionary(forKey: "library.cardOrder") as? [String: [String]] ?? [:]

    func sorted<T>(_ values: [T], at key: String, id: (T) -> String) -> [T] {
        guard let order = orders[key], !order.isEmpty else { return values }
        let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return values.enumerated().sorted {
            let a = ranks[id($0.element)] ?? Int.max, b = ranks[id($1.element)] ?? Int.max
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    func relocate(from source: URL, to destination: URL) {
        var updated: [String: [String]] = [:]
        for (key, values) in orders {
            let newKey = LibraryModel.relocatedViewKey(key, from: source.path, to: destination.path)
            updated[newKey] = values.map { LibraryPaths.relocatedPath($0, from: source.path, to: destination.path) ?? $0 }
        }
        orders = updated
        UserDefaults.standard.set(orders, forKey: "library.cardOrder")
    }

    func move(_ source: String, before target: String, among ids: [String], at key: String) {
        guard source != target, ids.contains(source), ids.contains(target) else { return }
        var ordered = sorted(ids, at: key, id: { $0 }).filter { $0 != source }
        guard let index = ordered.firstIndex(of: target) else { return }
        ordered.insert(source, at: index)
        orders[key] = ordered
        UserDefaults.standard.set(orders, forKey: "library.cardOrder")
    }
}

/// Persist filesystem identity separately from paths. Copies receive a different identity;
/// bookmarks let configured roots follow Finder renames even when their old path is gone.
struct LibraryLocationIndex: Codable, Sendable {
    struct Location: Codable, Sendable { var identity: String; var bookmark: Data? }
    var locations: [String: Location] = [:]

    static func load(_ url: URL?) -> Self {
        guard let url, let data = try? Data(contentsOf: url), let index = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return index
    }
    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
    static func identity(_ url: URL) -> String? {
        // Match FileManager's symlink identity without its extended-attribute scan.
        var metadata = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            path.map { lstat($0, &metadata) == 0 } ?? false
        }),
              let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .creationDateKey]),
              let volume = values.volumeUUIDString,
              let created = values.creationDate else { return nil }
        return "\(volume)|\(UInt64(metadata.st_ino))|\(created.timeIntervalSinceReferenceDate)"
    }
    func resolvedRoot(_ url: URL) -> URL {
        guard !FileManager.default.fileExists(atPath: url.path),
              let old = locations[LibraryPaths.canonicalPath(url.path)], let bookmark = old.bookmark else { return url }
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
              Self.identity(resolved) == old.identity else { return url }
        return resolved.standardizedFileURL
    }
    mutating func remap(from source: URL, to destination: URL) {
        for (path, location) in locations {
            if let moved = LibraryPaths.relocatedPath(path, from: source.path, to: destination.path) {
                locations.removeValue(forKey: path)
                locations[LibraryPaths.canonicalPath(moved)] = location
            }
        }
    }
    mutating func register(_ url: URL, root: Bool = false) {
        guard let identity = Self.identity(url) else { return }
        let bookmark = root ? try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        locations[LibraryPaths.canonicalPath(url.path)] = Location(identity: identity, bookmark: bookmark)
    }
}

/// Copies state first and removes the old version only after all reference updates succeed.
/// JSON is migrated without decoding to ComicState so future/unknown metadata is retained too.
struct LibraryStateRelocation: Sendable {
    struct Pair: Sendable { let old: URL; let new: URL; let created: Bool }
    var files: [Pair] = []

    static func stage(from source: URL, to destination: URL, knownPaths: [String] = [],
                      directory: URL = CentralStore.stateDir) throws -> Self {
        let fm = FileManager.default
        let fallback = Dictionary(knownPaths.map { (CentralStore.sha256(CentralStore.key(for: URL(fileURLWithPath: $0))) + ".json", $0) }, uniquingKeysWith: { first, _ in first })
        var result = Self()
        do {
            for file in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let path = object["path"] as? String ?? fallback[file.lastPathComponent],
                      let moved = LibraryPaths.relocatedPath(path, from: source.path, to: destination.path) else { continue }
                func page(_ key: String) -> String {
                    if let url = URL(string: key), url.isFileURL,
                       let remapped = LibraryPaths.relocatedPath(url.path, from: source.path, to: destination.path) {
                        return URL(fileURLWithPath: remapped).absoluteString
                    }
                    return LibraryPaths.relocatedPath(key, from: source.path, to: destination.path) ?? key
                }
                object["path"] = moved
                if let key = object["lastPage"] as? String { object["lastPage"] = page(key) }
                if let chapters = object["chapters"] as? [String] { object["chapters"] = chapters.map(page) }
                if let names = object["chapterNames"] as? [String: String] {
                    object["chapterNames"] = Dictionary(names.map { (page($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
                }
                let target = directory.appendingPathComponent(CentralStore.sha256(CentralStore.key(for: URL(fileURLWithPath: moved))) + ".json")
                let exists = fm.fileExists(atPath: target.path)
                if exists {
                    let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: target))
                    guard NSDictionary(dictionary: object).isEqual(existing) else { throw CocoaError(.fileWriteFileExists) }
                } else {
                    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: target, options: .atomic)
                    result.files.append(Pair(old: file, new: target, created: true))
                    if let date = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] {
                        try fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
                    }
                }
                if exists { result.files.append(Pair(old: file, new: target, created: false)) }
            }
            return result
        } catch { result.rollback(); throw error }
    }
    func commit() { for pair in files { try? FileManager.default.removeItem(at: pair.old) } }
    func rollback() { for pair in files where pair.created { try? FileManager.default.removeItem(at: pair.new) } }

    static func moveSidecar(from source: URL, to destination: URL) throws -> Bool {
        guard ArchiveExtractor.isArchive(source) else { return false }
        let old = ComicInfo.sidecarURL(forArchive: source), new = ComicInfo.sidecarURL(forArchive: destination)
        guard FileManager.default.fileExists(atPath: old.path) else { return false }
        guard !FileManager.default.fileExists(atPath: new.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: old, to: new)
        return true
    }
}

struct LibraryLocationMove: Sendable { let source: URL; let destination: URL }

extension LibraryModel {
    /// Where a downloaded comic titled `title` is saved: the first library root, auto-filed into a
    /// series/character subfolder when the title maps to one (Batman/, X-Men/, Spawn/, …), else the
    /// root itself. With no library configured yet, a `Comics` root is created under Application
    /// Support and registered. Created on demand.
    func downloadFolder(forTitle title: String) -> URL {
        let fm = FileManager.default
        let root: URL
        if let first = folders.first {
            root = first
        } else {
            root = CentralStore.baseDir.appendingPathComponent("Comics", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            addFolder(root)   // register + scan so downloads become a browsable library
        }
        if let series = SeriesMapper.folder(for: title) {
            let folder = root.appendingPathComponent(series, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        return root
    }
}
