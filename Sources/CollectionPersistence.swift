import Foundation

/// Owns the collection files and their on-disk format. `CollectionStore` decides when a change is
/// published; this type only reports whether the corresponding disk operation succeeded.
struct CollectionPersistence {
    let directory: URL
    let legacyFile: URL

    init(directory: URL? = nil, legacyFile: URL? = nil) {
        self.directory = directory ?? CentralStore.baseDir.appendingPathComponent("collections", isDirectory: true)
        self.legacyFile = legacyFile ?? CentralStore.baseDir.appendingPathComponent("collections.json")
    }

    func fileURL(for id: String) -> URL { directory.appendingPathComponent(id + ".json") }

    func loadCollections() throws -> [Collection] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "json" }.map { file in
            do {
                return try JSONDecoder().decode(Collection.self, from: Data(contentsOf: file))
            } catch {
                throw CollectionPersistenceError.reading(file: file.lastPathComponent, underlying: error)
            }
        }
    }

    func write(_ collection: Collection) throws {
        CentralStore.ensureDirs()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(collection)
        try data.write(to: fileURL(for: collection.id), options: .atomic)
    }

    func delete(id: String) throws {
        try FileManager.default.removeItem(at: fileURL(for: id))
    }

    /// Migrate the old monolithic file only after every per-collection destination is verified.
    func migrateLegacyIfPresent() throws {
        guard FileManager.default.fileExists(atPath: legacyFile.path) else { return }
        let collections = try JSONDecoder().decode([Collection].self, from: Data(contentsOf: legacyFile))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for collection in collections {
            let destination = fileURL(for: collection.id)
            let existing: Collection? = try? JSONDecoder().decode(Collection.self, from: Data(contentsOf: destination))
            // A prior launch may already have migrated this collection and the user may since
            // have edited it. Keep a valid destination; only repair a missing or corrupt file.
            if existing?.id != collection.id { try write(collection) }
            let saved = try JSONDecoder().decode(Collection.self, from: Data(contentsOf: destination))
            guard saved.id == collection.id else { throw CocoaError(.fileReadCorruptFile) }
        }
        let retired = legacyFile.appendingPathExtension("migrated")
        try? FileManager.default.removeItem(at: retired)
        try FileManager.default.moveItem(at: legacyFile, to: retired)
    }

    /// Atomically replaces only changed collection files and restores already-written files if a
    /// later write fails, keeping the visible set and persisted set aligned.
    func relocate(from oldCollections: [Collection], to newCollections: [Collection]) throws {
        var written: [Collection] = []
        do {
            for (old, new) in zip(oldCollections, newCollections) where old != new {
                try write(new)
                written.append(old)
            }
        } catch {
            for old in written { try? write(old) }
            throw error
        }
    }
}

private enum CollectionPersistenceError: LocalizedError {
    case reading(file: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case let .reading(file, underlying):
            return "Couldn’t read \(file): \(underlying.localizedDescription)"
        }
    }
}
