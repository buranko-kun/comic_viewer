import SwiftUI
import Foundation

/// Bounded FIFO downloads with mirror fallback, format validation, and per-job recovery details.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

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

    private struct CompletedDownload: Codable, Equatable, Sendable {
        var path: String
        var volumeUUID: String?
    }

    static let maxConcurrent = 2                    // simultaneous downloads; rest queue

    /// The queue, newest first. The single source of truth for both the cards and the panel.
    private(set) var jobs: [Job] = []
    /// In-flight download tasks, keyed by job id, so a job can be cancelled.
    private var tasks: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private let defaults: UserDefaults
    private static let downloadedPathsKey = "completedComicDownloadPaths.v2"
    private static let legacyDownloadedPathsKey = "completedComicDownloadPaths"
    private var downloadedPaths: [String: CompletedDownload]
    private var unavailableDownloadIDs = Set<String>()

    init(defaults: UserDefaults = .standard) {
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
        jobs = OfflineComicStore.shared.entries.map {
            Job(id: $0.comic.id, item: CollectionItem(remote: $0.comic), status: .done, added: $0.savedAt)
        }
    }

    func status(forItem id: String) -> Status { jobs.first { $0.id == id }?.status ?? .idle }

    /// Grid rendering uses the recorded completion state, without walking download folders.
    func hasCompletedDownload(for item: CollectionItem) -> Bool {
        switch status(forItem: item.id) {
        case .idle, .done: return downloadedPaths[item.id] != nil
        default: return false
        }
    }

    func refreshCompletedDownloads() async {
        let recorded = downloadedPaths
        let unavailable = await Task.detached(priority: .utility) {
            Set(recorded.compactMap { id, record in Self.isAvailable(record) ? nil : id })
        }.value
        guard !Task.isCancelled else { return }
        unavailableDownloadIDs = unavailable
    }

    func isUnavailableDownload(for item: CollectionItem) -> Bool {
        downloadedPaths[item.id] != nil && unavailableDownloadIDs.contains(item.id)
    }

    func forgetCompletedDownload(for item: CollectionItem) {
        downloadedPaths[item.id] = nil
        unavailableDownloadIDs.remove(item.id)
        jobs.removeAll { $0.id == item.id && $0.status == .done }
        persistCompletedDownloads()
    }

    /// Use the actual finished destination, including custom folders and extracted bundles.
    /// Older downloads can be recovered from an unambiguous local library match.
    func downloadedURL(for item: CollectionItem, libraryComics: [Comic]) -> URL? {
        guard item.kind == .online, item.remoteComic?.canRead != true else { return nil }
        switch status(forItem: item.id) {
        case .queued, .downloading, .failed, .needsBrowser: return nil
        case .idle, .done: break
        }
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
        setStatus(id, .done)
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

    var isDownloading: Bool {
        jobs.contains { if case .downloading = $0.status { return true } else { return false } }
    }
    /// Downloading + queued — drives the toolbar badge.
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
        if let comic = item.remoteComic, OfflineComicStore.shared.entry(for: comic) != nil { return }
        let id = item.id
        if let existing = jobs.first(where: { $0.id == id }) {
            switch existing.status {
            case .queued, .downloading: return              // already going
            default: jobs.removeAll { $0.id == id }         // finished/failed → re-enqueue fresh
            }
        }
        jobs.insert(Job(id: id, item: item, status: .queued, added: Date()), at: 0)
        pump()
        if item.remoteComic?.canRead == true { AppNoticeCenter.shared.show("Queued for offline reading: \(item.title)") }
    }

    func removeOffline(_ entry: OfflineComicStore.Entry) {
        do {
            let localPages = OfflineComicStore.shared.localPages(for: entry)
            try OfflineComicStore.shared.remove(entry)
            Task { for page in localPages { await ThumbnailCache.shared.invalidate(page) } }
            cancel(entry.comic.id)
            if let url = entry.comic.pageURL,
               AppModel.shared.currentComicKey == entry.comic.readingKey {
                AppModel.shared.openRemote(Comic(url: url, series: entry.comic.series ?? entry.comic.title,
                    isArchive: false, coverURL: entry.comic.coverURL, pageCount: entry.resources.count,
                    progress: nil, chapterCount: 0, metaTitle: entry.comic.title, tooltip: nil,
                    remotePages: entry.resources.map { PluginResourceRegistry.shared.boundURL(for: $0) }, onlineIdentity: entry.comic.onlineIdentity),
                    startIndex: AppModel.shared.index)
            }
            AppNoticeCenter.shared.show("Offline copy removed: \(entry.comic.title)")
        } catch { AppNoticeCenter.shared.show("Couldn't remove offline copy: \(error.localizedDescription)") }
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
        for job in jobs.sorted(by: { $0.added < $1.added }) where slots > 0 {
            if case .queued = job.status { start(job.id); slots -= 1 }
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
                    guard let pluginID = comic.sourceID, let plugin = SourcePluginStore.shared.plugin(id: pluginID), plugin.enabled else {
                        throw OfflineComicStore.StoreError.invalidIssue
                    }
                    let resources = try await SourcePluginRuntime.shared.pageResources(for: plugin, comic: comic)
                    try Task.checkCancellation()
                    try await OfflineComicStore.shared.download(comic, resources: resources, onProgress: { completed, total in
                        guard self.generations[id] == generation, let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
                        self.jobs[index].completedPages = completed
                        self.jobs[index].totalPages = total
                        self.setStatus(id, .downloading(Double(completed) / Double(total)))
                    })
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    setStatus(id, .done)
                    AppNoticeCenter.shared.show("Available offline: \(item.title)")
                } catch {
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].errorMessage = error.localizedDescription }
                    setStatus(id, .failed)
                }
                return
            }

            let destinationFolder = destinationFolder(for: item.title)
            var mirrorStrings = item.mirrors
            if mirrorStrings.isEmpty { mirrorStrings = await MirrorStore.shared.mirrors(forLink: item.page) }
            guard !Task.isCancelled else { return }
            let urls = mirrorStrings.compactMap { URL(string: $0) }.filter { ["http", "https", "file"].contains($0.scheme ?? "") }
            guard !urls.isEmpty else { setStatus(id, .needsBrowser); return }

            var lastFailure = "No downloadable archive was found."
            var needsBrowser = false
            for url in urls {
                if Task.isCancelled { return }   // job cancelled → cancel() already removed it
                setStatus(id, .downloading(nil))
                do {
                    let downloadedURL = try await Self.perform(from: url, title: item.title,
                                                 destinationFolder: destinationFolder, referrer: item.page.flatMap(URL.init(string:))) { frac in
                        Task { @MainActor in
                            if self.generations[id] == generation, case .downloading = self.status(forItem: id) {
                                self.setStatus(id, .downloading(frac))
                            }
                        }
                    }
                    guard !Task.isCancelled, generations[id] == generation else { return }
                    if ArchiveExtractor.isArchive(downloadedURL), ArchiveExtractor.hasImageEntries(downloadedURL) {
                        Task.detached(priority: .utility) {
                            _ = await ArchiveCover.preserveThumbnail(for: downloadedURL)
                        }
                    }
                    recordCompletedDownload(downloadedURL, forItem: id)
                    let destinationMessage = DownloadDestinationStore.shared.isCustom
                        ? "Downloaded: \(item.title)"
                        : "Downloaded to Library: \(item.title)"
                    AppNoticeCenter.shared.show(destinationMessage)
                    LibraryModel.shared.rescan()   // rescan → reconcile replaces the item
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


    /// Validate file signatures, including small archives, before moving anything into the library.
    @discardableResult
    static func perform(from url: URL, title: String,
                                destinationFolder: URL, referrer: URL?,
                                onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let fm = FileManager.default

        let tempURL: URL
        if url.isFileURL {
            tempURL = try TemporaryWorkStore.shared.makeURL(beside: destinationFolder, extension: "part")
            do { try fm.copyItem(at: url, to: tempURL) }
            catch {
                try? fm.removeItem(at: tempURL)
                TemporaryWorkStore.shared.release(tempURL)
                throw error
            }
        }
        else {
            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            if let referrer, ["http", "https"].contains(referrer.scheme ?? "") {
                // Do not leak signed source queries to a mirror or downgrade HTTPS referrers.
                if !(referrer.scheme == "https" && url.scheme == "http") {
                    var safe = URLComponents(url: referrer, resolvingAgainstBaseURL: false)
                    safe?.query = nil; safe?.fragment = nil; safe?.user = nil; safe?.password = nil
                    if referrer.host != url.host { safe?.path = "/" }
                    request.setValue(safe?.url?.absoluteString, forHTTPHeaderField: "Referer")
                }
            }
            tempURL = try await transfer(request, destinationFolder: destinationFolder, onProgress: onProgress)
        }
        defer {
            try? fm.removeItem(at: tempURL)
            TemporaryWorkStore.shared.release(tempURL)
        }
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: tempURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 512) ?? Data()
        let detected = try DownloadValidationError.archiveExtension(prefix)
        if detected != "pdf" {
            let valid = await Task.detached(priority: .utility) {
                ArchiveExtractor.isReadableComicArchive(tempURL)
            }.value
            guard valid else { throw DownloadValidationError.invalidFile }
        }
        let dest = destinationURL(title: title, ext: detected, folder: destinationFolder)
        // Staging lives beside the destination: the final rename cannot leave a half-copied book.
        try fm.moveItem(at: tempURL, to: dest)

        return await Task.detached(priority: .utility) {
            // If the downloaded archive is a bundle of nested comics (no page images at the top level),
            // auto-extract it into a folder so those comics are browsable, then drop the wrapper.
            if ArchiveExtractor.isArchive(dest), !ArchiveExtractor.hasImageEntries(dest),
               let folder = ArchiveExtractor.extractInto(dest, preferred: dest.deletingPathExtension()) {
                try? fm.removeItem(at: dest)
                return folder
            }
            // Normalise a RAR-backed comic to ZIP (in place) so it streams page-by-page for fast opens.
            // Best-effort and lossless; on failure the original is kept and still opens via full extract.
            if ArchiveExtractor.isArchive(dest), ArchiveExtractor.hasImageEntries(dest) {
                ArchiveExtractor.normalizeToZip(dest)
            }
            return dest
        }.value
    }

    private static func transfer(_ request: URLRequest, destinationFolder: URL,
                                 onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        for attempt in 0..<3 {
            do {
                let delegate = try ProgressDelegate(destinationFolder: destinationFolder, onProgress: onProgress)
                let configuration = URLSessionConfiguration.default
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                let (url, response) = try await delegate.download(request, using: session)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: url)
                    throw DownloadValidationError.http(http.statusCode)
                }
                return url
            } catch {
                try Task.checkCancellation()
                let retryable: Bool
                if let error = error as? DownloadValidationError { retryable = error.retryable }
                else if let error = error as? URLError { retryable = [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) }
                else { retryable = false }
                guard retryable, attempt < 2 else { throw error }
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw DownloadValidationError.invalidFile
    }

    /// A unique, filesystem-safe destination inside the selected folder.
    private static func destinationURL(title: String, ext: String, folder: URL) -> URL {
        let base = sanitize(title)
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Resolve the destination once before starting a download so all filesystem work stays
    /// on the main actor and the async transfer can use a fixed path.
    private func destinationFolder(for title: String) -> URL {
        if let custom = DownloadDestinationStore.shared.customFolder {
            try? FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
            return custom
        }
        return LibraryModel.shared.downloadFolder(forTitle: title)
    }

    private static func sanitize(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "comic" : cleaned
    }
}

/// Reports progress without rejecting valid small comics.
private final class ProgressDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var task: URLSessionDataTask?
    private var cancelled = false
    private let stagedURL: URL
    private var handle: FileHandle?
    private var response: URLResponse?
    private var received: Int64 = 0
    init(destinationFolder: URL, onProgress: @escaping @Sendable (Double?) -> Void) throws {
        self.onProgress = onProgress
        stagedURL = try TemporaryWorkStore.shared.makeURL(beside: destinationFolder, extension: "part")
        guard FileManager.default.createFile(atPath: stagedURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            TemporaryWorkStore.shared.release(stagedURL)
            throw CocoaError(.fileWriteUnknown)
        }
        do { handle = try FileHandle(forWritingTo: stagedURL) }
        catch {
            try? FileManager.default.removeItem(at: stagedURL)
            TemporaryWorkStore.shared.release(stagedURL)
            throw error
        }
    }

    func download(_ request: URLRequest, using session: URLSession) async throws -> (URL, URLResponse) {
        // The async convenience API takes over download delegate callbacks. Use a
        // delegate-backed task so didWriteData is delivered throughout the transfer.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    try? FileManager.default.removeItem(at: stagedURL)
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                    let task = session.dataTask(with: request)
                    self.task = task
                    task.resume()
                    lock.unlock()
                }
            }
        } onCancel: {
            self.lock.lock()
            self.cancelled = true
            let task = self.task
            self.lock.unlock()
            task?.cancel()
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        self.task = nil
        try? handle?.close()
        handle = nil
        lock.unlock()
        if case .failure = result {
            try? FileManager.default.removeItem(at: stagedURL)
            TemporaryWorkStore.shared.release(stagedURL)
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(DownloadValidationError.http(http.statusCode)))
            completionHandler(.cancel)
            return
        }
        self.response = response
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard let handle else { lock.unlock(); return }
        do {
            try handle.write(contentsOf: data)
            received += Int64(data.count)
            let length = response?.expectedContentLength ?? -1
            let fraction = length > 0 ? min(1, Double(received) / Double(length)) : nil
            lock.unlock()
            onProgress(fraction)
        } catch {
            lock.unlock()
            dataTask.cancel()
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else if let response { finish(.success((stagedURL, response))) }
        else { finish(.failure(URLError(.badServerResponse))) }
    }
}

enum DownloadValidationError: LocalizedError {
    case http(Int), webpage, invalidFile
    var needsBrowser: Bool {
        switch self { case .webpage, .http(401), .http(403): return true; default: return false }
    }
    var retryable: Bool {
        if case .http(let status) = self { return (500...599).contains(status) }
        return false
    }
    var errorDescription: String? {
        switch self {
        case .http(401): return "The download requires login. Open the source in your browser."
        case .http(403): return "The host blocked this download. Open the source in your browser."
        case .http(429): return "The download host is rate limiting requests. Wait before retrying."
        case .http(let code): return "The download host returned HTTP \(code)."
        case .webpage: return "The mirror returned a webpage instead of a comic archive. Open it in your browser."
        case .invalidFile: return "The download is damaged or isn't a readable comic archive or PDF. Try another mirror."
        }
    }
    static func archiveExtension(_ prefix: Data) throws -> String {
        let bytes = Array(prefix)
        if bytes.count >= 22, bytes.starts(with: [0x50, 0x4b, 0x03, 0x04]) || bytes.starts(with: [0x50, 0x4b, 0x05, 0x06]) { return "cbz" }
        if bytes.count >= 14, bytes.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) { return "cbr" }
        if bytes.count >= 32, bytes.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { return "7z" }
        if bytes.count >= 8, bytes.starts(with: Array("%PDF-".utf8)) { return "pdf" }
        let text = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.contains("<head") { throw Self.webpage }
        throw Self.invalidFile
    }
}
