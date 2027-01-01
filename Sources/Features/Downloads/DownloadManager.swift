import SwiftUI
import Foundation

/// Bounded FIFO downloads with mirror fallback, format validation, and per-job recovery details.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    /// Effects crossing into other features are supplied by the app, not the queue.
    struct Services {
        let offline: OfflineComicStore
        let destination: DownloadDestinationStore
        let libraryFolder: @MainActor (String) -> URL
        let rescan: @MainActor () -> Void
        let removed: @MainActor (OfflineComicStore.Entry, [URL]) -> Void
        let notify: @MainActor (String) -> Void
        let resources: @MainActor (RemoteComic) async throws -> [PluginResourceRequest]
        let mirrors: @MainActor (String?) async -> [String]
    }
    private let services: Services
    var offlineStore: OfflineComicStore { services.offline }
    var destination: DownloadDestinationStore { services.destination }

    /// `.idle` = not in the queue. `.queued` = waiting for a slot. `downloading(nil)` =
    /// started/indeterminate; `downloading(x)` = fraction 0…1.
    enum Status: Equatable { case idle, queued, downloading(Double?), done, needsBrowser, failed }

    /// One tracked download. `id` is the item's id (so at most one job per comic).
    struct Job: Identifiable, Equatable {
        let id: String
        let item: CollectionItem
        var status: Status
        let added: Date
        var errorMessage: String? = nil
        var completedPages: Int? = nil
        var totalPages: Int? = nil
        var isOffline: Bool { item.remoteComic?.canRead == true && item.remoteComic?.opensCatalog != true }
    }

    static let maxConcurrent = 2                    // simultaneous downloads; rest queue

    /// The queue, newest first. The single source of truth for both the cards and the panel.
    private(set) var jobs: [Job] = []
    /// In-flight download tasks, keyed by job id, so a job can be cancelled.
    private var tasks: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private let completed: CompletedDownloadStore
    private let transfers: any FileTransferring

    init(defaults: UserDefaults, services: Services, transfers: any FileTransferring = FileDownloadService()) {
        self.services = services
        self.transfers = transfers
        completed = CompletedDownloadStore(defaults: defaults)
        jobs = services.offline.entries.map {
            Job(id: $0.comic.id, item: CollectionItem(remote: $0.comic), status: .done, added: $0.savedAt)
        }
    }

    func status(forItem id: String) -> Status { jobs.first { $0.id == id }?.status ?? .idle }

    /// Grid rendering uses the recorded completion state, without walking download folders.
    func hasCompletedDownload(for item: CollectionItem) -> Bool {
        switch status(forItem: item.id) {
        case .idle, .done: return completed.contains(item.id)
        default: return false
        }
    }

    func refreshCompletedDownloads() async { await completed.refreshCompletedDownloads() }

    func isUnavailableDownload(for item: CollectionItem) -> Bool {
        completed.isUnavailableDownload(for: item)
    }

    func forgetCompletedDownload(for item: CollectionItem) {
        completed.forgetCompletedDownload(for: item)
        jobs.removeAll { $0.id == item.id && $0.status == .done }
    }

    /// Use the actual finished destination, including custom folders and extracted bundles.
    /// Older downloads can be recovered from an unambiguous local library match.
    func downloadedURL(for item: CollectionItem, libraryComics: [Comic]) -> URL? {
        guard item.kind == .online, item.remoteComic?.canRead != true else { return nil }
        switch status(forItem: item.id) {
        case .queued, .downloading, .failed, .needsBrowser: return nil
        case .idle, .done: break
        }
        return completed.resolve(item, libraryComics: libraryComics)
    }

    func recordCompletedDownload(_ url: URL, forItem id: String) {
        completed.recordCompletedDownload(url, forItem: id)
        setStatus(id, .done)
    }

    var activeCount: Int {
        jobs.filter { switch $0.status { case .downloading, .queued: return true; default: return false } }.count
    }
    var hasFinished: Bool {
        jobs.contains { switch $0.status { case .done, .failed, .needsBrowser: return true; default: return false } }
    }

    // MARK: - Queue control

    /// Enqueue an online item (or re-enqueue a finished/failed one). No-op if it's already queued
    /// or downloading. Newly enqueued jobs go to the front and the queue is pumped.
    func download(_ item: CollectionItem) {
        guard item.kind == .online else { return }
        if let comic = item.remoteComic, services.offline.entry(for: comic) != nil { return }
        let id = item.id
        if let existing = jobs.first(where: { $0.id == id }) {
            switch existing.status {
            case .queued, .downloading: return              // already going
            default: jobs.removeAll { $0.id == id }         // finished/failed → re-enqueue fresh
            }
        }
        jobs.insert(Job(id: id, item: item, status: .queued, added: Date()), at: 0)
        pump()
        if item.remoteComic?.canRead == true { services.notify("Queued for offline reading: \(item.title)") }
    }

    func removeOffline(_ entry: OfflineComicStore.Entry) {
        do {
            let localPages = services.offline.localPages(for: entry)
            try services.offline.remove(entry)
            cancel(entry.comic.id)
            services.removed(entry, localPages)
            services.notify("Offline copy removed: \(entry.comic.title)")
        } catch { services.notify("Couldn't remove offline copy: \(error.localizedDescription)") }
    }

    /// Retry a finished/failed job using its stored item.
    func retry(_ id: String) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        download(job.item)
    }

    /// Cancel a queued or in-flight job and drop it from the queue, then fill the freed slot.
    func cancel(_ id: String) {
        generations[id] = nil
        tasks[id]?.cancel()
        tasks[id] = nil
        jobs.removeAll { $0.id == id }
        pump()
    }

    /// Quit cancels every active transfer without starting another queued job.
    func cancelAll() {
        generations.removeAll()
        let running = Array(tasks.values)
        tasks.removeAll()
        for task in running { task.cancel() }
        jobs.removeAll { if case .done = $0.status { return false }; return true }
    }

    /// Remove all finished/failed/needs-browser jobs from the list (leaves active ones running).
    func clearFinished() {
        jobs.removeAll {
            switch $0.status { case .done, .failed, .needsBrowser: return true; default: return false }
        }
    }

    /// Start queued jobs until `maxConcurrent` are downloading.
    private func pump() {
        let active = jobs.filter { if case .downloading = $0.status { return true } else { return false } }.count
        var slots = Self.maxConcurrent - active
        guard slots > 0 else { return }
        // At most two slots. Avoid sorting the entire completed history to fill them.
        while slots > 0, let next = jobs.lazy.filter({ $0.status == .queued }).min(by: { $0.added < $1.added }) {
            start(next.id)
            slots -= 1
        }
    }

    private func setStatus(_ id: String, _ status: Status) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].status = status }
    }

    /// Run one job: try its mirrors in order until one downloads a real file. Mirrors may be inline
    /// (Collections items carry them) or resolved on demand from `MirrorStore` by the page link.
    private func start(_ id: String) {
        guard let item = jobs.first(where: { $0.id == id })?.item else { return }
        setStatus(id, .downloading(nil))
        let generation = UUID()
        generations[id] = generation
        tasks[id] = Task { @MainActor in
            defer { if generations[id] == generation { tasks[id] = nil; pump() } }   // free the slot and advance the queue, always

            if let comic = item.remoteComic, comic.canRead, !comic.opensCatalog {
                do {
                    let resources = try await services.resources(comic)
                    try Task.checkCancellation()
                    try await services.offline.download(comic, resources: resources, onProgress: { completed, total in
                        guard self.generations[id] == generation, let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                        self.jobs[index].completedPages = completed
                        self.jobs[index].totalPages = total
                        self.setStatus(id, .downloading(Double(completed) / Double(total)))
                    })
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    setStatus(id, .done)
                    services.notify("Available offline: \(item.title)")
                } catch {
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].errorMessage = error.localizedDescription }
                    setStatus(id, .failed)
                }
                return
            }

            let destinationFolder = destinationFolder(for: item.title)
            var mirrorStrings = item.mirrors
            if mirrorStrings.isEmpty { mirrorStrings = await services.mirrors(item.page) }
            guard !Task.isCancelled else { return }
            let urls = mirrorStrings.compactMap { URL(string: $0) }.filter { ["http", "https", "file"].contains($0.scheme ?? "") }
            guard !urls.isEmpty else { setStatus(id, .needsBrowser); return }

            var lastFailure = "No downloadable archive was found."
            var needsBrowser = false
            for url in urls {
                if Task.isCancelled { return }   // job cancelled → cancel() already removed it
                setStatus(id, .downloading(nil))
                do {
                    let downloadedURL = try await transfers.perform(from: url, title: item.title,
                                                 destinationFolder: destinationFolder, referrer: item.page.flatMap(URL.init(string:))) { frac in
                        Task { @MainActor in
                            if self.generations[id] == generation, case .downloading = self.status(forItem: id) {
                                self.setStatus(id, .downloading(frac))
                            }
                        }
                    }
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    if ArchiveExtractor.isArchive(downloadedURL) {
                        Task.detached(priority: .utility) {
                            guard ArchiveExtractor.hasImageEntries(downloadedURL) else { return }
                            _ = await ArchiveCover.preserveThumbnail(for: downloadedURL)
                        }
                    }
                    recordCompletedDownload(downloadedURL, forItem: id)
                    let destinationMessage = services.destination.isCustom
                        ? "Downloaded: \(item.title)"
                        : "Downloaded to Library: \(item.title)"
                    services.notify(destinationMessage)
                    services.rescan()   // rescan → reconcile replaces the item
                    return
                } catch {
                    if Task.isCancelled { return }   // cancelled mid-download → bail quietly
                    lastFailure = error.localizedDescription
                    if let error = error as? DownloadValidationError { needsBrowser = needsBrowser || error.needsBrowser }
                    continue
                }
            }
            if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].errorMessage = lastFailure }
            setStatus(id, needsBrowser ? .needsBrowser : .failed)
        }
    }

    func openInBrowser(_ item: CollectionItem) {
        if let s = item.page ?? item.mirrors.first, let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// Resolve the destination once before starting a download so all filesystem work stays
    /// on the main actor and the async transfer can use a fixed path.
    private func destinationFolder(for title: String) -> URL {
        if let custom = services.destination.customFolder {
            try? FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
            return custom
        }
        return services.libraryFolder(title)
    }
}
