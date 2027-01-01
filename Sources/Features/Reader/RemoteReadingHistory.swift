import Foundation
import Observation

/// Stores reading state for streamed remote comics independently of any particular source.
/// Remote source plugins register an opened issue here so the Home screen can restore in-progress
/// reads without knowing which plugin provided them.
@Observable
final class RemoteReadingHistory {
    static let shared = RemoteReadingHistory()

    struct ReadIssue: Codable, Equatable, Sendable {
        let key: String
        var onlineIdentity: OnlineIssueIdentity? = nil
        var readingKey: String { onlineIdentity?.key ?? URL(string: key).map { CentralStore.key(for: $0) } ?? key }
        let series: String
        let title: String
        let cover: String?
        let pages: [String]
        var coverResource: PluginResourceRequest? = nil
        var pageResources: [PluginResourceRequest]? = nil
    }

    private(set) var revision = 0
    private(set) var issues: [ReadIssue] = [] { didSet { revision &+= 1 } }
    private let fileURL: URL

    /// Page request aliases depend on the saved issue, not its changing reading position.
    /// Keep this cache outside Observation: populating it during a view derivation must not
    /// invalidate that same view. Reading state and offline availability are still resolved fresh.
    private struct PreparedResources {
        let issue: ReadIssue
        let pages: [URL]
        let cover: URL?
    }
    @ObservationIgnored private var preparedResources: [String: PreparedResources] = [:]

    @MainActor private func resources(for issue: ReadIssue) -> PreparedResources {
        if let cached = preparedResources[issue.readingKey], cached.issue == issue { return cached }
        for request in issue.pageResources ?? [] { PluginResourceRegistry.shared.register(request) }
        if let request = issue.coverResource { PluginResourceRegistry.shared.register(request) }
        let pages = issue.pageResources?.map { PluginResourceRegistry.shared.boundURL(for: $0) }
            ?? issue.pages.compactMap(URL.init(string:))
        let cover = issue.coverResource.map { PluginResourceRegistry.shared.boundURL(for: $0) }
            ?? issue.cover.flatMap(URL.init(string:)) ?? pages.first
        let prepared = PreparedResources(issue: issue, pages: pages, cover: cover)
        preparedResources[issue.readingKey] = prepared
        return prepared
    }

    init(fileURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ComicViewer/remote-reading-history.json")) {
        self.fileURL = fileURL
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let rows = try? JSONDecoder().decode([ReadIssue].self, from: data) else { return }
        CentralStore.migrateOnlineStates(rows, directory: fileURL.deletingLastPathComponent().appendingPathComponent("state"))
        issues = rows
        preparedResources = [:]
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(issues) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Record (or refresh) an opened remote issue, keeping the most-recent entries first.
    @MainActor func record(_ comic: Comic, offlineStore: OfflineComicStore? = nil) {
        let store = offlineStore ?? OfflineComicStore.shared
        guard comic.isRemote else { return }
        let offline = store.entry(for: comic)
        let coverResource = offline?.resources.first ?? comic.coverURL.map { PluginResourceRegistry.shared.request(for: $0) }
        if let identity = comic.onlineIdentity {
            let previous = issues.filter { $0.key == comic.url.absoluteString }
            let knownOwner = !previous.isEmpty && previous.allSatisfy { issue in
                if let saved = issue.onlineIdentity { return saved == identity }
                let sources = Set((issue.pageResources ?? []).compactMap(\.pluginID))
                return sources == [identity.sourceID]
            }
            if knownOwner {
                let oldKey = CentralStore.key(for: comic.url)
                let stateDirectory = fileURL.deletingLastPathComponent().appendingPathComponent("state")
                CentralStore.migrateOnlineState(from: oldKey, to: comic.readingKey, directory: stateDirectory)
                #if ENABLE_NOTION
                if !AppRuntime.isTestHost {
                    NotionTracker.shared.migrateComicIdentity(from: oldKey, to: comic.readingKey)
                    let marker = stateDirectory.appendingPathComponent(CentralStore.sha256(oldKey) + ".online-migrated")
                    if FileManager.default.fileExists(atPath: marker.path) {
                        NotionTracker.shared.migrateComicIdentity(from: comic.url.standardizedFileURL.path, to: comic.readingKey)
                    }
                }
                #endif
            }
        }
        let issue = ReadIssue(
            key: comic.url.absoluteString,
            onlineIdentity: comic.onlineIdentity,
            series: comic.series,
            title: comic.title,
            cover: coverResource?.url.absoluteString,
            pages: (comic.remotePages ?? []).map(\.absoluteString),
            coverResource: coverResource,
            pageResources: comic.remotePages?.map { PluginResourceRegistry.shared.request(for: $0) }
        )
        issues.removeAll {
            $0.readingKey == issue.readingKey ||
                ($0.onlineIdentity == nil && $0.key == issue.key &&
                 Set(($0.pageResources ?? []).compactMap(\.pluginID)) == Set([comic.onlineIdentity?.sourceID].compactMap { $0 }))
        }
        preparedResources[issue.readingKey] = nil
        issues.insert(issue, at: 0)
        if issues.count > 60 {
            issues.removeLast(issues.count - 60)
            let retained = Set(issues.map(\.readingKey))
            preparedResources = preparedResources.filter { retained.contains($0.key) }
        }
        save()
    }

    /// Reset entries disappear immediately; reading the issue again records it anew.
    func remove(_ url: URL) {
        issues.removeAll { $0.key == url.absoluteString }
        preparedResources[url.absoluteString] = nil
        save()
    }

    func remove(_ comic: Comic) {
        issues.removeAll { $0.readingKey == comic.readingKey }
        preparedResources[comic.readingKey] = nil
        save()
    }

    /// Rebuild all remote issues with reading activity, including completed issues.
    @MainActor func recentlyReadComics(offlineStore: OfflineComicStore? = nil) -> [Comic] {
        let store = offlineStore ?? OfflineComicStore.shared
        return issues.compactMap { issue -> Comic? in
            guard let url = URL(string: issue.key),
                  let state = CentralStore.loadState(forKey: issue.readingKey),
                  let count = state.pageCount,
                  count > 0,
                  let index = state.lastIndex else { return nil }

            let page = index + 1
            guard page >= 1 else { return nil }

            let prepared = resources(for: issue)
            let offline = issue.onlineIdentity.flatMap { identity in
                store.entries.first { $0.comic.onlineIdentity == identity }
            } ?? (issue.onlineIdentity == nil ? store.displayEntry(for: url) : nil)
            let offlineCover = offline.flatMap { store.coverURL(for: $0) }
            let cover = offlineCover ?? prepared.cover

            return Comic(
                url: url,
                series: issue.series,
                isArchive: false,
                coverURL: cover,
                pageCount: count,
                progress: ComicProgress(page: page, count: count),
                chapterCount: 0,
                metaTitle: issue.title,
                tooltip: nil,
                remotePages: prepared.pages, onlineIdentity: issue.onlineIdentity
            )
        }
    }

    /// Apply the same progress threshold used for local Continue Reading entries.
    @MainActor func continueComics(offlineStore: OfflineComicStore? = nil) -> [Comic] {
        recentlyReadComics(offlineStore: offlineStore).filter {
            guard let progress = $0.progress else { return false }
            return progress.page >= 3 && progress.page < progress.count
        }
    }
}
