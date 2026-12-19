import Foundation
import Observation

/// Persistent file locations and volume identity. Queue state stays in DownloadManager.
@MainActor
@Observable
final class CompletedDownloadStore {
    private struct CompletedDownload: Codable, Equatable, Sendable {
        var path: String
        var volumeUUID: String?
    }
    private let defaults: UserDefaults
    private static let downloadedPathsKey = "completedComicDownloadPaths.v2"
    private static let legacyDownloadedPathsKey = "completedComicDownloadPaths"
    private var downloadedPaths: [String: CompletedDownload]
    private var unavailableDownloadIDs = Set<String>()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.downloadedPathsKey),
           let saved = try? JSONDecoder().decode([String: CompletedDownload].self, from: data) {
            downloadedPaths = saved
        } else {
            let legacy = defaults.dictionary(forKey: Self.legacyDownloadedPathsKey) as? [String: String] ?? [:]
            downloadedPaths = legacy.mapValues { path in
                let url = URL(fileURLWithPath: path)
                let volumeUUID = FileManager.default.fileExists(atPath: path) ? Self.volumeUUID(for: url) : nil
                return CompletedDownload(path: path, volumeUUID: volumeUUID)
            }
            persistCompletedDownloads()
        }
        unavailableDownloadIDs = Set(downloadedPaths.compactMap { id, record in
            Self.isAvailable(record) ? nil : id
        })
    }

    func contains(_ id: String) -> Bool { downloadedPaths[id] != nil }

    func refreshCompletedDownloads() async {
        let recorded = downloadedPaths
        let unavailable = await Task.detached(priority: .utility) {
            Set(recorded.compactMap { id, record in Self.isAvailable(record) ? nil : id })
        }.value
        guard !Task.isCancelled, recorded == downloadedPaths else { return }
        unavailableDownloadIDs = unavailable
    }

    func isUnavailableDownload(for item: CollectionItem) -> Bool {
        downloadedPaths[item.id] != nil && unavailableDownloadIDs.contains(item.id)
    }

    func forgetCompletedDownload(for item: CollectionItem) {
        downloadedPaths[item.id] = nil
        unavailableDownloadIDs.remove(item.id)
        persistCompletedDownloads()
    }

    func resolve(_ item: CollectionItem, libraryComics: [Comic]) -> URL? {
        if let record = downloadedPaths[item.id] {
            if Self.isAvailable(record) {
                unavailableDownloadIDs.remove(item.id)
                let destination = URL(fileURLWithPath: record.path)
                return FileScanner.soleArchive(in: destination) ?? destination
            }
            unavailableDownloadIDs.insert(item.id)
            return nil
        }
        // Some plugins use the same ID for a post's listing card and its download detail.
        // Only an exact completed download may override a navigable catalog card.
        guard item.remoteComic?.opensCatalog != true else { return nil }
        let title = Self.matchingTitle(item.title)
        guard !title.isEmpty else { return nil }
        let matches = libraryComics.filter {
            !$0.isRemote && Self.matchingTitle($0.title) == title
                && FileManager.default.fileExists(atPath: $0.url.path)
        }
        guard matches.count == 1 else { return nil }
        recordCompletedDownload(matches[0].url, forItem: item.id)
        return matches[0].url
    }

    func recordCompletedDownload(_ url: URL, forItem id: String) {
        downloadedPaths[id] = CompletedDownload(path: url.standardizedFileURL.path, volumeUUID: Self.volumeUUID(for: url))
        unavailableDownloadIDs.remove(id)
        persistCompletedDownloads()
    }

    private func persistCompletedDownloads() {
        guard let data = try? JSONEncoder().encode(downloadedPaths) else { return }
        defaults.set(data, forKey: Self.downloadedPathsKey)
    }

    private nonisolated static func volumeUUID(for url: URL) -> String? {
        var candidate = url.deletingLastPathComponent().standardizedFileURL
        while true {
            if let values = try? candidate.resourceValues(forKeys: [.volumeUUIDStringKey]),
               let value = values.volumeUUIDString { return value }
            let parent = candidate.deletingLastPathComponent()
            if parent == candidate { return nil }
            candidate = parent
        }
    }

    private nonisolated static func isAvailable(_ record: CompletedDownload) -> Bool {
        guard FileManager.default.fileExists(atPath: record.path) else { return false }
        guard let expected = record.volumeUUID else { return true }
        return volumeUUID(for: URL(fileURLWithPath: record.path)) == expected
    }

    private static func matchingTitle(_ title: String) -> String {
        TitleCleaner.clean(title).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}
