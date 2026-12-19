import Foundation

/// Durable sync state. Queue mutations have no dependency on the UI, network or Keychain.
struct NotionSyncQueue: Codable {
    struct Link: Codable { let pageID: String; let status: String; var comicKey: String? = nil }
    var connection: NotionTrackerConnection?
    var pending: [String: NotionReadingEvent] = [:]
    var links: [String: Link] = [:]
    var acknowledged: [String: String] = [:]
    var activity: [String: NotionSyncActivity] = [:]
    var metadata: [String: NotionComicMetadata] = [:]
    var identityMigrations: [String: String] = [:]
    init() { }
    private enum CodingKeys: String, CodingKey { case connection, pending, links, acknowledged, activity, metadata, identityMigrations }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connection = try c.decodeIfPresent(NotionTrackerConnection.self, forKey: .connection)
        pending = try c.decodeIfPresent([String: NotionReadingEvent].self, forKey: .pending) ?? [:]
        links = try c.decodeIfPresent([String: Link].self, forKey: .links) ?? [:]
        acknowledged = try c.decodeIfPresent([String: String].self, forKey: .acknowledged) ?? [:]
        activity = try c.decodeIfPresent([String: NotionSyncActivity].self, forKey: .activity) ?? [:]
        metadata = try c.decodeIfPresent([String: NotionComicMetadata].self, forKey: .metadata) ?? [:]
        identityMigrations = try c.decodeIfPresent([String: String].self, forKey: .identityMigrations) ?? [:]
    }

    static func migrateReferences(in disk: inout NotionSyncQueue, from old: String, to new: String) {
        func changedEvent(_ event: NotionReadingEvent) -> NotionReadingEvent {
            NotionReadingEvent(comicKey: new, title: event.title, series: event.series,
                dataSourceID: event.dataSourceID, finishedAt: event.finishedAt)
        }
        var moves: [String: String] = [:]
        for (key, event) in disk.pending where event.comicKey == old {
            let changed = changedEvent(event)
            moves[key] = changed.queueID
            if disk.pending[changed.queueID]?.status != "Done" { disk.pending[changed.queueID] = changed }
            disk.pending[key] = nil
        }
        for (key, link) in disk.links where link.comicKey == old || key.hasSuffix("|" + old) {
            let prefix = String(key.dropLast(old.count))
            let destination = key.hasSuffix("|" + old) ? prefix + new : key
            moves[key] = destination
            if disk.links[destination] == nil || destination == key {
                disk.links[destination] = Link(pageID: link.pageID, status: link.status, comicKey: new)
            }
            if destination != key { disk.links[key] = nil }
        }
        for key in Set(disk.acknowledged.keys).union(disk.activity.keys) where key.hasSuffix("|" + old) {
            moves[key] = String(key.dropLast(old.count)) + new
        }
        for (source, destination) in moves where source != destination {
            if let status = disk.acknowledged.removeValue(forKey: source), disk.acknowledged[destination] != "Done" {
                disk.acknowledged[destination] = status
            }
            if let row = disk.activity.removeValue(forKey: source), disk.activity[destination] == nil {
                var migrated = NotionSyncActivity(id: destination, title: row.title, readingStatus: row.readingStatus,
                    state: row.state, date: row.updatedAt, error: row.error, pageID: row.pageID)
                migrated.metadataStatus = row.metadataStatus
                migrated.failureCount = row.failureCount
                migrated.retryAfter = row.retryAfter
                disk.activity[destination] = migrated
            }
            if let metadata = disk.metadata.removeValue(forKey: source), disk.metadata[destination] == nil {
                disk.metadata[destination] = metadata
            }
        }
    }

    mutating func acknowledge(_ event: NotionReadingEvent, linkKey: String, pageID: String, status: String) {
        links[linkKey] = Link(pageID: pageID, status: status, comicKey: event.comicKey)
        if let saved = metadata[event.queueID] { metadata[pageID] = saved }
        acknowledged[event.queueID] = status
        // A new reading may have arrived while the request was in flight.
        guard pending[event.queueID] == event else { return }
        let recorded = NotionReadingEvent(comicKey: event.comicKey, title: event.title, series: event.series,
            dataSourceID: event.dataSourceID, finishedAt: status == "Done" ? (event.finishedAt ?? Date()) : nil)
        activity[event.queueID] = .init(event: recorded, state: .synced, pageID: pageID)
        pending[event.queueID] = nil
    }

    mutating func recordFailure(_ event: NotionReadingEvent, message: String, priorFailures: Int, now: Date = Date()) {
        guard pending[event.queueID] == event else { return }
        let count = min(10, max(0, priorFailures))
        var row = NotionSyncActivity(event: event, state: .failed, date: now, error: message)
        row.failureCount = min(count + 1, 10)
        row.retryAfter = now.addingTimeInterval(min(3600, 60 * pow(2, Double(count))))
        activity[event.queueID] = row
    }

    mutating func recoverInterruptedWork() {
        for event in pending.values {
            if activity[event.queueID] == nil || activity[event.queueID]?.state == .syncing {
                activity[event.queueID] = .init(event: event, state: .ready, date: activity[event.queueID]?.updatedAt)
            }
        }
    }
}

struct NotionQueueStore {
    let fileURL: URL

    func load() -> NotionSyncQueue {
        guard let data = try? Data(contentsOf: fileURL),
              var queue = try? JSONDecoder().decode(NotionSyncQueue.self, from: data) else { return .init() }
        queue.recoverInterruptedWork()
        return queue
    }

    func save(_ queue: inout NotionSyncQueue) throws {
        // Apply retention only after a successful write. Pending readings never expire.
        let receipts = queue.activity.values.filter { queue.pending[$0.id] == nil }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        var snapshot = queue
        for receipt in receipts.dropFirst(500) { snapshot.activity[receipt.id] = nil }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
        queue = snapshot
    }
}
