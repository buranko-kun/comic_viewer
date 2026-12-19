import Foundation
import Observation

@MainActor @Observable
final class NotionTracker {
    static let shared = NotionTracker()
    typealias Disk = NotionSyncQueue
    private(set) var connection: NotionTrackerConnection?
    private(set) var pendingCount = 0
    private(set) var activities: [NotionSyncActivity] = []
    private(set) var isBusy = false
    private(set) var needsKeychainAccess = false
    private(set) var message = "Connect your Comics Tracker to sync reading status and finish dates."
    var automatic: Bool { didSet { defaults.set(automatic, forKey: "notion.automatic"); if automatic { schedule() } else { scheduled?.cancel(); scheduled = nil } } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: NotionQueueStore
    @ObservationIgnored private let vault: any NotionTrackerVault
    @ObservationIgnored private var disk: Disk
    @ObservationIgnored private var client: NotionTrackerClient?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let makeClient: (String) -> NotionTrackerClient

    init(defaults: UserDefaults = .standard, fileURL: URL = CentralStore.baseDir.appendingPathComponent("notion-tracker.json"),
         vault: any NotionTrackerVault = NotionKeychainVault(), makeClient: @escaping (String) -> NotionTrackerClient = { NotionTrackerClient(token: $0) }) {
        let store = NotionQueueStore(fileURL: fileURL)
        self.defaults = defaults
        self.store = store
        self.vault = vault
        self.makeClient = makeClient
        disk = store.load()
        connection = disk.connection
        automatic = defaults.bool(forKey: "notion.automatic")
        restorePreviousReceipts()
        if !disk.identityMigrations.isEmpty { applyIdentityMigrations(); try? persist() }
        refreshCount()
        if connection != nil { message = "Connected to Comics Tracker." }
    }
    static var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil }
    func start() { guard !Self.isTestHost else { return }; if automatic { schedule() } }

    func connect(secret: String, database: String) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false; if automatic { schedule() } }
        do {
            let id = try NotionTrackerClient.databaseID(from: database)
            let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.isEmpty else { throw NotionTrackerClient.Failure(message: "Enter the Notion connection secret.") }
            let next = makeClient(secret)
            let validated = try await next.connect(databaseID: id)
            let previous = disk.connection
            let previousSecret = try await vault.readAsync()
            try await vault.saveAsync(secret)
            disk.connection = validated
            do { try persist() }
            catch {
                disk.connection = previous
                if let previousSecret { try? await vault.saveAsync(previousSecret) } else { try? await vault.removeAsync() }
                throw error
            }
            connection = validated; client = next; needsKeychainAccess = false; automatic = true
            defaults.set(database, forKey: "notion.database")
            message = "Connected. Reading status and finish dates can now sync."
            restorePreviousReceipts(); refreshCount()
        } catch { message = safeMessage(error) }
    }
    func disconnect() async {
        scheduled?.cancel(); scheduled = nil; worker?.cancel(); worker = nil
        generation = UUID(); isBusy = true; automatic = false; client = nil
        defer { isBusy = false }
        do {
            try await vault.removeAsync()
            disk.connection = nil; try persist(); connection = nil; refreshCount()
            message = "Disconnected. Your Notion entries are unchanged."
        } catch { message = safeMessage(error) }
    }

    /// Identity changes move local receipts and queue references without creating Notion pages.
    /// An active worker finishes first so its returned page ID cannot be lost during migration.
    func migrateComicIdentity(from old: String, to new: String) {
        guard old != new else { return }
        let hasReferences = disk.pending.values.contains { $0.comicKey == old }
            || disk.links.values.contains { $0.comicKey == old }
            || disk.acknowledged.keys.contains { $0.hasSuffix("|" + old) }
            || disk.activity.keys.contains { $0.hasSuffix("|" + old) }
        guard hasReferences else { return }
        disk.identityMigrations[old] = new
        if !isBusy { applyIdentityMigrations() }
        do { try persist() } catch { message = safeMessage(error) }
    }

    private func applyIdentityMigrations() {
        for (old, new) in disk.identityMigrations {
            Self.migrateReferences(in: &disk, from: old, to: new)
        }
        disk.identityMigrations = [:]
        refreshCount()
    }

    static func migrateReferences(in disk: inout Disk, from old: String, to new: String) {
        Disk.migrateReferences(in: &disk, from: old, to: new)
    }

    /// Called only after this session has qualified as real reading. No HTTP or metadata I/O here.
    func capture(key: String, state: ComicState) {
        let key = disk.identityMigrations.first(where: { $0.value == key })?.key ?? key
        guard automatic, let connection else { return }
        guard let phase = NotionReadingEvent.make(key: key, title: "", series: nil, dataSourceID: connection.dataSourceID, state: state) else { return }
        if disk.acknowledged[phase.queueID] == "Done" || disk.acknowledged[phase.queueID] == phase.status { return }
        let old = disk.pending[phase.queueID]
        if old?.status == "Done" || old?.status == phase.status { return }
        let local = LibraryModel.shared.comic(forReadingKey: key)
        let remote = RemoteReadingHistory.shared.issues.first { $0.readingKey == key }
        let title = local?.title ?? remote?.title ?? TitleCleaner.clean(URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent)
        let event = NotionReadingEvent(comicKey: key, title: title, series: local?.series ?? remote?.series,
                                      dataSourceID: connection.dataSourceID, finishedAt: phase.finishedAt)
        disk.pending[event.queueID] = event
        disk.activity[event.queueID] = .init(event: event, state: .ready)
        refreshCount()
        do { try persist(); schedule() }
        catch {
            message = safeMessage(error)
            disk.activity[event.queueID] = .init(event: event, state: .failed, error: message)
            refreshCount()
        }
    }
    func syncNow(allowKeychainPrompt: Bool = true) {
        guard !isBusy, let connection else { return }
        guard allowKeychainPrompt || !needsKeychainAccess else { return }
        guard disk.pending.values.contains(where: { $0.dataSourceID == connection.dataSourceID }) else {
            message = "No pending readings. New reading sessions will sync automatically when enabled."
            return
        }
        scheduled?.cancel(); scheduled = nil
        isBusy = true
        let generation = generation
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if generation == self.generation { self.isBusy = false; self.worker = nil; self.applyIdentityMigrations(); try? self.persist(); if self.automatic && self.pendingCount > 0 { self.schedule(delay: 60) } } }
            var activeEvent: NotionReadingEvent?
            do {
                let client = try await self.authenticatedClient(allowPrompt: allowKeychainPrompt)
                let events = self.disk.pending.values.filter { $0.dataSourceID == connection.dataSourceID }.sorted { $0.queueID < $1.queueID }
                var synced = 0
                var failed = 0
                for event in events {
                    guard self.disk.pending[event.queueID] == event else { continue }
                    if !allowKeychainPrompt, let retry = self.disk.activity[event.queueID]?.retryAfter, retry > Date() { continue }
                    activeEvent = event
                    let priorFailures = min(10, max(0, self.disk.activity[event.queueID]?.failureCount ?? 0))
                    do {
                        try Task.checkCancellation()
                        self.disk.activity[event.queueID] = .init(event: event, state: .syncing)
                        self.refreshCount()
                        let identity = await Task.detached(priority: .utility) {
                            guard !event.comicKey.contains("://"), !event.comicKey.hasPrefix("online:") else { return event.comicKey }
                            return LibraryLocationIndex.identity(URL(fileURLWithPath: event.comicKey)) ?? event.comicKey
                        }.value
                        let linkKey = connection.dataSourceID + "|" + identity
                        let old = self.disk.links[linkKey]
                        let result: NotionTrackerClient.Result
                        let metadata = await self.readMetadata(key: event.comicKey, pageID: old?.pageID, queueID: event.queueID)
                        if (old?.status == "Done" || old?.status == event.status), let old, metadata.isEmpty {
                            result = .init(pageID: old.pageID, status: old.status)
                        } else {
                            let claimed = Set(self.disk.links.filter {
                                $0.key.hasPrefix(connection.dataSourceID + "|") && $0.key != linkKey && $0.value.comicKey != event.comicKey
                            }.values.map(\.pageID))
                            result = try await client.sync(event, connection: connection, linkedPageID: old?.pageID, unavailablePageIDs: claimed, metadata: metadata.isEmpty ? nil : metadata)
                        }
                        try Task.checkCancellation()
                        guard generation == self.generation else { return }
                        let beforeCommit = self.disk
                        self.disk.acknowledge(event, linkKey: linkKey, pageID: result.pageID, status: result.status)
                        do { try self.persist() }
                        catch { self.disk = beforeCommit; throw error }
                        synced += 1; self.refreshCount()
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        guard generation == self.generation else { return }
                        guard let failure = error as? NotionTrackerClient.Failure, !failure.shared else { throw error }
                        if self.disk.pending[event.queueID] == event {
                            self.disk.recordFailure(event, message: self.safeMessage(error), priorFailures: priorFailures)
                            try self.persist(); self.refreshCount()
                        }
                        failed += 1
                    }
                }
                if failed > 0 {
                    self.message = "Synced \(synced) comics · \(failed) need retry. See each entry for details."
                } else {
                    self.message = synced == 0 ? "Pending readings are waiting to retry. Use Sync now to retry immediately." : "Synced \(synced) comic\(synced == 1 ? "" : "s") to Comics Tracker."
                }
            } catch is CancellationError { }
            catch {
                if generation == self.generation {
                    self.message = self.safeMessage(error)
                    let affected = activeEvent.map { [$0] } ?? self.disk.pending.values.filter { $0.dataSourceID == connection.dataSourceID }
                    for event in affected where self.disk.pending[event.queueID] == event {
                        self.disk.activity[event.queueID] = .init(event: event, state: .failed, error: self.message)
                    }
                    try? self.persist(); self.refreshCount()
                }
            }
        }
    }
    private func authenticatedClient(allowPrompt: Bool) async throws -> NotionTrackerClient {
        if let client { return client }
        do {
            let secret = try await (allowPrompt ? vault.readAsync() : vault.readWithoutPromptAsync())
            guard let secret else {
                needsKeychainAccess = true
                throw NotionTrackerClient.Failure(message: "The saved Notion credential is missing. Reconnect in Settings → Notion.")
            }
            let loaded = makeClient(secret)
            client = loaded; needsKeychainAccess = false
            return loaded
        } catch {
            if error is NotionKeychainVault.AccessFailure { needsKeychainAccess = true }
            throw error
        }
    }
    func metadata(for activity: NotionSyncActivity) async -> NotionComicMetadata {
        let key = String(activity.id.dropFirst((connection?.dataSourceID.count ?? 36) + 1))
        return await readMetadata(key: key, pageID: activity.pageID, queueID: activity.id)
    }
    private func readMetadata(key: String, pageID: String?, queueID: String) async -> NotionComicMetadata {
        if let saved = disk.metadata[pageID ?? queueID] ?? disk.metadata[queueID] { return saved }
        guard !key.contains("://"), key.hasPrefix("/") else { return .init() }
        return await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: key)
            guard FileManager.default.fileExists(atPath: key), let info = ComicInfo.load(forComic: url, isArchive: ArchiveExtractor.isArchive(url)) else { return NotionComicMetadata() }
            return NotionComicMetadata(info: info)
        }.value
    }
    func applyMetadata(_ metadata: NotionComicMetadata, to activity: NotionSyncActivity) async -> Bool {
        guard !isBusy, let connection else { return false }
        scheduled?.cancel(); scheduled = nil
        isBusy = true; defer { isBusy = false; if automatic { schedule() } }
        return await fillMetadata(metadata, activity: disk.activity[activity.id] ?? activity, connection: connection)
    }
    private func fillMetadata(_ metadata: NotionComicMetadata, activity: NotionSyncActivity, connection: NotionTrackerConnection) async -> Bool {
        do {
            disk.metadata[activity.pageID ?? activity.id] = metadata
            try persist()
            let summary: String
            if let pageID = activity.pageID {
                let client = try await authenticatedClient(allowPrompt: true)
                let fields = try await client.fillMetadata(metadata, connection: connection, pageID: pageID)
                try Task.checkCancellation()
                summary = fields.isEmpty ? "Metadata checked · existing fields preserved" : "Metadata added: " + fields.joined(separator: ", ")
            } else { summary = "Metadata saved for the next sync" }
            disk.activity[activity.id]?.metadataStatus = summary
            disk.activity[activity.id]?.updatedAt = Date()
            try persist(); refreshCount(); message = summary
            return true
        } catch {
            message = safeMessage(error)
            disk.activity[activity.id]?.metadataStatus = "Metadata needs retry · " + message
            try? persist(); refreshCount(); return false
        }
    }
    func fillMissingMetadata() {
        guard !isBusy, let connection else { return }
        scheduled?.cancel(); scheduled = nil
        isBusy = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer { self.isBusy = false; self.worker = nil; if self.automatic { self.schedule() } }
            let items = self.activities.filter { $0.pageID != nil }
            var filled = 0, missing = 0, failed = 0
            for activity in items {
                guard !Task.isCancelled else { return }
                let metadata = await self.metadata(for: activity)
                if metadata.isEmpty {
                    self.disk.activity[activity.id]?.metadataStatus = "No embedded metadata · Choose an online match"
                    missing += 1; continue
                }
                if await self.fillMetadata(metadata, activity: activity, connection: connection) { filled += 1 } else { failed += 1 }
            }
            try? self.persist(); self.refreshCount()
            self.message = "Metadata checked for \(filled) comics" + (missing == 0 ? "" : " · \(missing) need an online match") + (failed == 0 ? "." : " · \(failed) need retry.")
        }
    }
    private func schedule(delay: TimeInterval = 15) {
        guard automatic, !needsKeychainAccess, connection != nil, pendingCount > 0, scheduled == nil, !isBusy else { return }
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.scheduled = nil; self.syncNow(allowKeychainPrompt: false)
        }
    }
    private func persist() throws {
        try store.save(&disk)
    }
    private func restorePreviousReceipts() {
        let legacy = disk.links.filter { key, link in
            guard let comic = link.comicKey else { return false }
            let source = String(key.prefix(36))
            return UUID(uuidString: source) != nil && disk.activity[source + "|" + comic] == nil && disk.pending[source + "|" + comic] == nil
        }
        guard !legacy.isEmpty else { return }
        var titles: [String: String] = [:]
        for comic in LibraryModel.shared.comics { titles[comic.readingKey] = comic.title }
        for comic in RemoteReadingHistory.shared.issues {
            titles[comic.readingKey] = comic.title
        }
        for (key, link) in legacy {
            guard let comic = link.comicKey else { continue }
            let source = String(key.prefix(36))
            let url = comic.contains("://") ? URL(string: comic) : URL(fileURLWithPath: comic)
            let fallback = url.map { ArchiveExtractor.isArchive($0) ? $0.deletingPathExtension().lastPathComponent : $0.lastPathComponent } ?? comic
            let id = source + "|" + comic
            disk.activity[id] = .init(id: id, title: titles[comic] ?? TitleCleaner.clean(fallback), readingStatus: link.status,
                                     state: .synced, date: nil, pageID: link.pageID)
        }
    }
    private func refreshCount() {
        pendingCount = disk.pending.values.filter { $0.dataSourceID == connection?.dataSourceID }.count
        let prefix = connection.map { $0.dataSourceID + "|" }
        activities = disk.activity.values.filter { activity in prefix.map { activity.id.hasPrefix($0) } ?? false }
            .sorted {
                let left = $0.state == .synced ? 1 : 0, right = $1.state == .synced ? 1 : 0
                if left != right { return left < right }
                if $0.updatedAt != $1.updatedAt { return ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                return $0.id < $1.id
            }
    }
    private func safeMessage(_ error: Error) -> String {
        if let failure = error as? NotionKeychainVault.AccessFailure { return failure.localizedDescription }
        if let failure = error as? NotionTrackerClient.Failure { return failure.message }
        if error is URLError { return "Notion could not be reached. Pending readings are retained for retry." }
        return "The Notion connection or sync could not be saved. Pending readings are retained for retry."
    }
}
