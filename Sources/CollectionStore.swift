import Foundation
import Observation

/// One-file-per-collection (keyed by stable id, not name) means a collection can be added, edited,
/// or removed without rewriting the others — so external edits can't clobber the set. A directory
/// watcher reloads live whenever files change on disk (in-app or dropped in from outside), so a
/// collection created externally shows up **without relaunching**.
@MainActor
@Observable
final class CollectionStore {
    static let shared = CollectionStore()

    private(set) var revision = 0
    private(set) var collections: [Collection] = [] { didSet { revision &+= 1 } }

    private let persistence: CollectionPersistence

    private var watcher: DirectoryWatcher?
    private var dir: URL { persistence.directory }

    init(directory: URL? = nil, legacyFile: URL? = nil) {
        persistence = CollectionPersistence(directory: directory, legacyFile: legacyFile)
        var migrationError: String?
        if directory == nil || legacyFile != nil {
            do { try persistence.migrateLegacyIfPresent() }
            catch { migrationError = error.localizedDescription }
        }
        reloadFromDisk()
        // A successful read of existing collection files does not mean a failed migration was
        // completed. Keep that failure visible so the preserved legacy file is not overlooked.
        if let migrationError { persistenceError = migrationError }
        watcher = DirectoryWatcher(path: dir.path) { [weak self] in
            MainActor.assumeIsolated { self?.reloadFromDisk() }
        }
        watcher?.start()
    }

    // MARK: - Disk

    /// Load every `<id>.json` from the directory (ordered by creation). Only updates the published
    /// array when the on-disk set actually differs, so the watcher can't loop on our own writes.
    func reloadFromDisk() {
        var loaded: [Collection]
        do { loaded = try persistence.loadCollections() }
        catch {
            // Keep the last known good in-memory set; one damaged file must not make
            // otherwise healthy collections disappear while watching the directory.
            persistenceError = error.localizedDescription
            return
        }
        loaded.sort {
            if $0.isWhatsNew != $1.isWhatsNew { return $0.isWhatsNew }
            return $0.created < $1.created
        }
        if loaded != collections { collections = loaded }
        persistenceError = nil
    }

    private(set) var persistenceError: String?

    func clearPersistenceError() { persistenceError = nil }

    @discardableResult
    private func commit(_ updated: Collection, at index: Int) -> Bool {
        do {
            try persistence.write(updated)
            collections[index] = updated
            persistenceError = nil
            return true
        } catch {
            persistenceError = error.localizedDescription
            return false
        }
    }

    private func commitThrowing(_ updated: Collection, at index: Int) throws {
        do {
            try persistence.write(updated)
            collections[index] = updated
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
            throw error
        }
    }

    // MARK: - Mutations

    @discardableResult
    func create(name: String, items: [CollectionItem] = [], readingOrder: [ReadingListEntry]? = nil) -> String {
        var c = Collection(name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : name)
        c.items = items
        c.readingOrder = readingOrder
        do {
            try persistence.write(c)
            collections.append(c)
            persistenceError = nil
            return c.id
        } catch {
            persistenceError = error.localizedDescription
            return ""
        }
    }

    func rename(_ id: String, to name: String) throws {
        guard let i = idx(id) else { throw CocoaError(.fileNoSuchFile) }
        var updated = collections[i]
        updated.name = name
        try commitThrowing(updated, at: i)
    }

    func makeWhatsNew(_ id: String) throws {
        guard let i = idx(id) else { throw CocoaError(.fileNoSuchFile) }
        var updated = collections[i]
        updated.name = "What's New"
        updated.specialRole = .whatsNew
        try commitThrowing(updated, at: i)
        collections = collections.filter(\.isWhatsNew) + collections.filter { !$0.isWhatsNew }
    }

    func setPinned(_ pinned: Bool, in id: String) throws {
        guard let i = idx(id) else { throw CocoaError(.fileNoSuchFile) }
        var updated = collections[i]
        updated.pinned = pinned ? true : nil
        try commitThrowing(updated, at: i)
    }

    func setCustomCover(_ filename: String?, in id: String) throws {
        guard let i = idx(id) else { throw CocoaError(.fileNoSuchFile) }
        var updated = collections[i]
        updated.customCover = filename
        try commitThrowing(updated, at: i)
    }

    func delete(_ id: String) {
        guard idx(id) != nil else { return }
        do {
            try persistence.delete(id: id)
            collections.removeAll { $0.id == id }
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    @discardableResult
    func add(_ item: CollectionItem, to id: String) -> Bool {
        add([item], to: id)
    }

    /// Apply a drop as one transaction, so the UI cannot report success after only part of a
    /// multi-item drop reached disk.
    @discardableResult
    func add(_ items: [CollectionItem], to id: String) -> Bool {
        guard let i = idx(id) else { return false }
        var updated = collections[i]
        for item in items {
            if let existing = updated.items.firstIndex(where: { $0.matchesSavedReference(item) }) {
                // Re-saving an old favorite repairs its action but preserves flags and membership.
                guard item.kind == .online, let remote = item.remoteComic else { continue }
                updated.items[existing].remoteComic = remote
                updated.items[existing].page = remote.pageURL?.absoluteString ?? updated.items[existing].page
                updated.items[existing].source = remote.sourceName
            } else {
                updated.items.append(item)
            }
        }
        guard updated != collections[i] else { return true }
        return commit(updated, at: i)
    }

    @discardableResult
    func remove(_ itemID: String, from id: String) -> Bool {
        guard let i = idx(id) else { return false }
        var updated = collections[i]
        updated.items.removeAll { $0.id == itemID }
        return commit(updated, at: i)
    }

    func removeWithUndo(_ itemID: String, from id: String, undoManager: UndoManager?) {
        guard let items = collection(id)?.items,
              let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        let removed = items[index]
        guard remove(itemID, from: id) else { return }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] store in
            store.restore(removed, at: index, to: id, undoManager: undoManager)
        }
        undoManager?.setActionName("Remove from Collection")
    }

    private func restore(_ item: CollectionItem, at index: Int, to id: String, undoManager: UndoManager?) {
        guard let i = idx(id), !collections[i].items.contains(where: { $0.id == item.id }) else { return }
        var updated = collections[i]
        updated.items.insert(item, at: min(index, updated.items.count))
        guard commit(updated, at: i) else { return }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] store in
            store.removeWithUndo(item.id, from: id, undoManager: undoManager)
        }
        undoManager?.setActionName("Remove from Collection")
    }

    func toggle(_ item: CollectionItem, in id: String) {
        if let existing = collection(id)?.items.first(where: { $0.matchesSavedReference(item) }) {
            remove(existing.id, from: id)
        } else { add(item, to: id) }
    }

    func contains(_ item: CollectionItem, in id: String) -> Bool {
        collection(id)?.items.contains { $0.matchesSavedReference(item) } ?? false
    }

    func contains(_ itemID: String, in id: String) -> Bool {
        idx(id).map { collections[$0].items.contains { $0.id == itemID } } ?? false
    }

    func collection(_ id: String) -> Collection? { collections.first { $0.id == id } }

    @discardableResult
    func setReadingOrder(_ entries: [ReadingListEntry], in id: String) -> Bool {
        guard let i = idx(id) else { return false }
        var updated = collections[i]
        updated.readingOrder = entries
        var seen = Set<String>()
        updated.items = entries.compactMap { entry in
            guard let path = entry.comicPath, seen.insert(path).inserted else { return nil }
            return CollectionItem(library: ReadingListSupport.comic(at: path))
        }
        return commit(updated, at: i)
    }

    func reorder(_ itemID: String, before targetID: String, in id: String) {
        guard let i = idx(id), itemID != targetID,
              let source = collections[i].items.firstIndex(where: { $0.id == itemID }),
              collections[i].items.contains(where: { $0.id == targetID }) else { return }
        var updated = collections[i]
        let item = updated.items.remove(at: source)
        let target = updated.items.firstIndex { $0.id == targetID }!
        updated.items.insert(item, at: target)
        guard commit(updated, at: i) else { return }
    }

    func relocateReferences(from source: URL, to destination: URL) throws {
        var updated = collections
        func moved(_ path: String) -> String { LibraryModel.relocatedPath(path, from: source.path, to: destination.path) ?? path }
        for i in updated.indices {
            for j in updated[i].items.indices {
                if let path = updated[i].items[j].path {
                    updated[i].items[j].path = moved(path)
                    updated[i].items[j].id = moved(path)
                }
                if let cover = updated[i].items[j].cover, let url = URL(string: cover), url.isFileURL {
                    updated[i].items[j].cover = URL(fileURLWithPath: moved(url.path)).absoluteString
                }
            }
            if var entries = updated[i].readingOrder {
                func page(_ key: String) -> String {
                    if let url = URL(string: key), url.isFileURL { return URL(fileURLWithPath: moved(url.path)).absoluteString }
                    return moved(key)
                }
                for j in entries.indices {
                    entries[j].comicPath = entries[j].comicPath.map(moved)
                    entries[j].chapterKey = entries[j].chapterKey.map(page)
                    entries[j].endChapterKey = entries[j].endChapterKey.map(page)
                    entries[j].resumePageKey = entries[j].resumePageKey.map(page)
                }
                updated[i].readingOrder = entries
            }
        }
        do {
            try persistence.relocate(from: collections, to: updated)
        } catch {
            persistenceError = error.localizedDescription
            throw error
        }
        collections = updated
        persistenceError = nil
    }

    private func idx(_ id: String) -> Int? { collections.firstIndex { $0.id == id } }

    /// Replace online items with the matching downloaded library comic (by normalized title), so a
    /// comic downloaded — in-app or via the browser into a scanned folder — takes the online
    /// entry's place. Called after every library scan.
    func reconcile(libraryComics: [Comic]) {
        guard !collections.isEmpty else { return }
        var byTitle: [String: Comic] = [:]
        for c in libraryComics { byTitle[Self.norm(c.title)] = c }
        for i in collections.indices {
            var updated = collections[i]
            var changed = false
            for j in updated.items.indices where updated.items[j].kind == .online {
                guard let match = byTitle[Self.norm(updated.items[j].title)] else { continue }
                updated.items[j].kind = .library
                updated.items[j].path = match.url.path
                updated.items[j].cover = match.coverURL?.absoluteString
                changed = true
            }
            if changed { _ = commit(updated, at: i) }
        }
    }

    private static func norm(_ s: String) -> String {
        TitleCleaner.clean(s).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}
