import Foundation
import AppKit
import Observation
import Security

struct NotionTrackerConnection: Codable, Equatable, Sendable {
    let databaseID: String
    let dataSourceID: String
    let titleProperty: String
}

struct NotionReadingEvent: Codable, Equatable, Sendable {
    let comicKey: String
    let title: String
    let series: String?
    let dataSourceID: String
    let finishedAt: Date?
    var status: String { finishedAt == nil ? "In progress" : "Done" }
    var queueID: String { dataSourceID + "|" + comicKey }

    static func make(key: String, title: String, series: String?, dataSourceID: String,
                     state: ComicState, now: Date = Date()) -> Self? {
        guard state.readingQualified == true, let index = state.lastIndex, index >= 0 else { return nil }
        let finished = state.pageCount.map { $0 > 0 && index >= $0 - 1 } ?? false
        return Self(comicKey: key, title: title, series: series, dataSourceID: dataSourceID,
                    finishedAt: finished ? now : nil)
    }
}

struct NotionComicMetadata: Codable, Equatable, Sendable {
    var writer = ""
    var artist = ""
    var publisher = ""
    var series = ""
    var issues = ""
    var sourceName = ""
    var sourceURL = ""
    var isEmpty: Bool { [writer, artist, publisher, series, issues].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    init() { }
    init(info: ComicInfo, source: String = "ComicInfo.xml") {
        writer = info.writer ?? ""
        var seen = Set<String>()
        artist = [info.penciller, info.inker, info.colorist].compactMap { $0 }.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ")
        publisher = info.publisher ?? ""
        if info.imprint?.caseInsensitiveCompare("Vertigo") == .orderedSame { publisher = "Vertigo" }
        series = info.series ?? ""
        issues = info.number.flatMap { $0.isEmpty ? nil : ($0.hasPrefix("#") ? $0 : "#" + $0) } ?? ""
        sourceName = source; sourceURL = info.web ?? ""
    }
    var fields: [(String, String)] { [("Writer", writer), ("Artist", artist), ("Publisher", publisher), ("Series", series), ("Issues", issues)] }
}

/// Pacing and HTTP work stay off the reader's actor. Only Notion's fixed API origin is used.
actor NotionTrackerClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    struct Failure: LocalizedError, Sendable {
        let message: String
        var shared: Bool = false
        var errorDescription: String? { message }
    }
    struct Result: Sendable { let pageID: String; let status: String }
    private let token: String
    private let transport: Transport
    private let interval: TimeInterval
    private var lastRequest: Date = .distantPast
    private var metadataSchemas: [String: [String: [String: Any]]] = [:]
    init(token: String, interval: TimeInterval = 0.36, transport: @escaping Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Failure(message: "Notion returned an invalid response.") }
        return (data, response)
    }) { self.token = token; self.interval = interval; self.transport = transport }

    static func databaseID(from input: String) throws -> String {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if let url = URL(string: input), let scheme = url.scheme {
            guard scheme == "https", let host = url.host,
                  host == "notion.so" || host.hasSuffix(".notion.so") || host == "notion.com" || host.hasSuffix(".notion.com") else {
                throw Failure(message: "Paste a Notion database link or its ID.")
            }
            candidate = url.lastPathComponent
        } else { candidate = input }
        if let uuid = UUID(uuidString: candidate) { return uuid.uuidString.lowercased() }
        let tail = String(candidate.suffix(32))
        guard tail.count == 32, tail.allSatisfy({ $0.isHexDigit }) else { throw Failure(message: "The Notion database ID is invalid.") }
        let parts = [8, 4, 4, 4, 12]
        var position = tail.startIndex
        let value = parts.map { length -> String in
            let end = tail.index(position, offsetBy: length)
            defer { position = end }
            return String(tail[position..<end])
        }.joined(separator: "-")
        guard let uuid = UUID(uuidString: value) else { throw Failure(message: "The Notion database ID is invalid.") }
        return uuid.uuidString.lowercased()
    }

    func connect(databaseID: String) async throws -> NotionTrackerConnection {
        let database = try await request("GET", "databases/" + databaseID)
        guard let sources = database["data_sources"] as? [[String: Any]], sources.count == 1,
              let sourceID = sources.first?["id"] as? String, UUID(uuidString: sourceID) != nil else {
            throw Failure(message: "Choose a tracker database containing one data source.")
        }
        let source = try await request("GET", "data_sources/" + sourceID)
        guard let properties = source["properties"] as? [String: [String: Any]],
              let title = properties.first(where: { $0.value["type"] as? String == "title" })?.key,
              properties["Status"]?["type"] as? String == "status",
              properties["Date Finished"]?["type"] as? String == "date",
              let status = properties["Status"]?["status"] as? [String: Any],
              let options = status["options"] as? [[String: Any]],
              Set(options.compactMap { $0["name"] as? String }).isSuperset(of: ["In progress", "Done"]) else {
            throw Failure(message: "The tracker needs a title, Status with In progress and Done, and a Date Finished date field.")
        }
        return .init(databaseID: databaseID, dataSourceID: sourceID, titleProperty: title)
    }

    /// Matching is exact. Ambiguous names stop rather than updating an arbitrary row.
    /// Existing credits, relations, and manually finished records are preserved.
    func sync(_ event: NotionReadingEvent, connection: NotionTrackerConnection, linkedPageID: String?, unavailablePageIDs: Set<String> = [], metadata: NotionComicMetadata? = nil) async throws -> Result {
        guard event.dataSourceID == connection.dataSourceID else { throw Failure(message: "This reading belongs to a different tracker.") }
        var existing: [String: Any]?
        if let linkedPageID, UUID(uuidString: linkedPageID) != nil {
            let page = try await request("GET", "pages/" + linkedPageID)
            guard page["in_trash"] as? Bool != true, page["archived"] as? Bool != true,
                  let parent = page["parent"] as? [String: Any],
                  (parent["data_source_id"] as? String)?.lowercased() == connection.dataSourceID.lowercased() else {
                throw Failure(message: "A linked tracker entry was moved or deleted. Restore it in Notion before syncing.")
            }
            existing = page
        } else {
            let query = try await request("POST", "data_sources/" + connection.dataSourceID + "/query", body: [
                "page_size": 2, "filter": ["property": connection.titleProperty, "title": ["equals": String(event.title.prefix(2000))]]
            ])
            guard let matches = query["results"] as? [[String: Any]] else { throw Failure(message: "Notion returned an invalid search result.") }
            guard matches.count <= 1, query["has_more"] as? Bool != true else {
                throw Failure(message: "More than one tracker entry matches “\(event.title)”. Give those entries distinct titles before syncing.")
            }
            existing = matches.first
        }
        if let id = existing?["id"] as? String, unavailablePageIDs.contains(id) {
            throw Failure(message: "Another comic already uses the tracker entry for “\(event.title)”. Give the entries distinct titles before syncing.")
        }
        let properties = existing?["properties"] as? [String: [String: Any]] ?? [:]
        let oldStatus = (properties["Status"]?["status"] as? [String: Any])?["name"] as? String
        var patch: [String: Any] = [:]
        if let metadata, !metadata.isEmpty {
            let schema = try await metadataSchema(connection.dataSourceID)
            patch = Self.missingMetadata(metadata, properties: properties, schema: schema)
        }
        if oldStatus != "Done" {
            patch["Status"] = ["status": ["name": event.status]]
            let existingDate = properties["Date Finished"]?["date"] as? [String: Any]
            if let finished = event.finishedAt, existingDate?["start"] == nil {
                patch["Date Finished"] = ["date": ["start": ISO8601DateFormatter().string(from: finished)]]
            }
        }
        if patch.isEmpty, let id = existing?["id"] as? String { return Result(pageID: id, status: oldStatus ?? event.status) }
        let page: [String: Any]
        if let id = existing?["id"] as? String {
            page = try await request("PATCH", "pages/" + id, body: ["properties": patch])
        } else {
            patch[connection.titleProperty] = ["title": [["text": ["content": String(event.title.prefix(2000))]]]]
            // Extra user-managed properties are deliberately left alone.
            page = try await request("POST", "pages", body: ["parent": ["type": "data_source_id", "data_source_id": connection.dataSourceID], "properties": patch])
        }
        guard let id = page["id"] as? String, UUID(uuidString: id) != nil else { throw Failure(message: "Notion did not return a valid tracker entry.") }
        return Result(pageID: id, status: oldStatus == "Done" ? "Done" : event.status)
    }

    func fillMetadata(_ metadata: NotionComicMetadata, connection: NotionTrackerConnection, pageID: String) async throws -> [String] {
        guard UUID(uuidString: pageID) != nil else { throw Failure(message: "This comic has no linked Notion entry yet.") }
        let page = try await request("GET", "pages/" + pageID)
        guard page["in_trash"] as? Bool != true, page["archived"] as? Bool != true,
              let parent = page["parent"] as? [String: Any],
              (parent["data_source_id"] as? String)?.lowercased() == connection.dataSourceID.lowercased() else {
            throw Failure(message: "This entry was moved or deleted. Its metadata was left unchanged.")
        }
        let schema = try await metadataSchema(connection.dataSourceID)
        let properties = page["properties"] as? [String: [String: Any]] ?? [:]
        let patch = Self.missingMetadata(metadata, properties: properties, schema: schema)
        if !patch.isEmpty { _ = try await request("PATCH", "pages/" + pageID, body: ["properties": patch]) }
        return patch.keys.sorted()
    }
    private func metadataSchema(_ id: String) async throws -> [String: [String: Any]] {
        if let cached = metadataSchemas[id] { return cached }
        let source = try await request("GET", "data_sources/" + id)
        guard let schema = source["properties"] as? [String: [String: Any]] else { throw Failure(message: "The tracker metadata fields could not be read.") }
        metadataSchemas[id] = schema; return schema
    }
    static func missingMetadata(_ metadata: NotionComicMetadata, properties: [String: [String: Any]], schema: [String: [String: Any]]) -> [String: Any] {
        var patch: [String: Any] = [:]
        for (name, raw) in metadata.fields {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, let definition = schema[name] else { continue }
            if definition["type"] as? String == "rich_text" {
                let text = properties[name]?["rich_text"] as? [[String: Any]] ?? []
                guard text.allSatisfy({ piece in
                    let text = (piece["plain_text"] as? String) ?? (piece["text"] as? [String: Any])?["content"] as? String ?? ""
                    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) else { continue }
                patch[name] = ["rich_text": [["text": ["content": String(value.prefix(2000))]]]]
            } else if name == "Publisher", definition["type"] as? String == "select",
                      (properties[name]?["select"] as? [String: Any])?["name"] == nil,
                      let options = (definition["select"] as? [String: Any])?["options"] as? [[String: Any]] {
                func normalized(_ value: String) -> String {
                    let value = value.lowercased().filter { $0.isLetter || $0.isNumber }
                    switch value { case "dccomics": return "dc"; case "marvelcomics": return "marvel"; case "darkhorsecomics": return "darkhorse"; case "imagecomics": return "image"; default: return value }
                }
                if let matched = options.compactMap({ $0["name"] as? String }).first(where: { normalized($0) == normalized(value) }) {
                    patch[name] = ["select": ["name": matched]]
                }
            }
        }
        return patch
    }

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let wait = interval - Date().timeIntervalSince(lastRequest)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            var request = URLRequest(url: URL(string: "https://api.notion.com/v1/" + path)!)
            request.httpMethod = method; request.timeoutInterval = 25
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("2025-09-03", forHTTPHeaderField: "Notion-Version")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            lastRequest = Date()
            let (data, response) = try await transport(request)
            if response.statusCode == 429, attempt < 2 {
                let delay = min(60, max(1, Double(response.value(forHTTPHeaderField: "Retry-After") ?? "2") ?? 2))
                try await Task.sleep(for: .seconds(delay)); continue
            }
            guard (200..<300).contains(response.statusCode) else {
                let message: String
                switch response.statusCode {
                case 401: message = "Notion rejected the connection secret. Reconnect with a valid secret."
                case 403, 404: message = "Notion cannot access this tracker. Share the database with your connection and allow reading, inserting, and updating content."
                case 429: message = "Notion is busy. Pending readings will be retried later."
                default: message = "Notion sync failed (HTTP \(response.statusCode)). Pending readings are retained."
                }
                // Missing individual pages/invalid item data can be isolated. Shared
                // authorization, tracker schema, throttling, and service failures stop a batch.
                let shared = response.statusCode == 401 || response.statusCode == 403
                    || response.statusCode == 429 || response.statusCode >= 500
                    || (response.statusCode == 404 && !path.hasPrefix("pages/"))
                throw Failure(message: message, shared: shared)
            }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure(message: "Notion returned an invalid response.") }
            return object
        }
        throw Failure(message: "Notion is busy. Try again later.")
    }
}

protocol NotionTrackerVault {
    func read() throws -> String?
    func save(_ secret: String) throws
    func remove() throws
    func readAsync() async throws -> String?
    func readWithoutPromptAsync() async throws -> String?
    func saveAsync(_ secret: String) async throws
    func removeAsync() async throws
}
extension NotionTrackerVault {
    func readAsync() async throws -> String? { try read() }
    func readWithoutPromptAsync() async throws -> String? {
        // A vault without an explicit silent implementation must never fall back to prompting.
        throw NotionKeychainVault.AccessFailure(status: errSecInteractionNotAllowed)
    }
    func saveAsync(_ secret: String) async throws { try save(secret) }
    func removeAsync() async throws { try remove() }
}
struct NotionKeychainVault: NotionTrackerVault, Sendable {
    private static let interactionLock = NSLock()

    /// kSecUseAuthenticationUIFail handles the data-protection backend. The existing saved
    /// credential lives in the legacy login keychain, whose UI must also be disabled explicitly.
    /// Serialize all vault operations because the legacy interaction setting is process-wide.
    static func withInteractionPolicy<T>(allowPrompt: Bool, _ operation: () throws -> T) throws -> T {
        interactionLock.lock(); defer { interactionLock.unlock() }
        guard !allowPrompt else { return try operation() }
        var previous = DarwinBoolean(true)
        let readStatus = SecKeychainGetUserInteractionAllowed(&previous)
        guard readStatus == errSecSuccess else { throw AccessFailure(status: readStatus) }
        let status = SecKeychainSetUserInteractionAllowed(false)
        guard status == errSecSuccess else { throw AccessFailure(status: status) }
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try operation()
    }
    struct AccessFailure: LocalizedError, Sendable {
        let status: OSStatus
        var errorDescription: String? {
            "Notion needs access to its saved Keychain credential. Open Settings → Notion and choose Unlock Notion and sync."
        }
    }
    func readAsync() async throws -> String? { try await Task.detached(priority: .utility) { try self.read() }.value }
    func readWithoutPromptAsync() async throws -> String? {
        try await Task.detached(priority: .utility) { try self.read(allowPrompt: false) }.value
    }
    func saveAsync(_ secret: String) async throws { try await Task.detached(priority: .utility) { try self.save(secret) }.value }
    func removeAsync() async throws { try await Task.detached(priority: .utility) { try self.remove() }.value }
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.comicviewer.notion", kSecAttrAccount as String: "tracker"] }
    func read() throws -> String? {
        try read(allowPrompt: true)
    }
    private func read(allowPrompt: Bool) throws -> String? {
        var query = query; query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = allowPrompt ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = try Self.withInteractionPolicy(allowPrompt: allowPrompt) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw failure(status) }
        return value
    }
    func save(_ secret: String) throws {
        try Self.withInteractionPolicy(allowPrompt: true) { try saveUnlocked(secret) }
    }
    private func saveUnlocked(_ secret: String) throws {
        let data = Data(secret.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw failure(added) }
        } else if status != errSecSuccess { throw failure(status) }
    }
    func remove() throws {
        try Self.withInteractionPolicy(allowPrompt: true) {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { throw failure(status) }
        }
    }
    private func failure(_ status: OSStatus) -> AccessFailure { .init(status: status) }
}

struct NotionSyncActivity: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case ready, syncing, synced, failed
        var label: String {
            switch self {
            case .ready: "Ready to sync"
            case .syncing: "Syncing…"
            case .synced: "Synced"
            case .failed: "Needs retry"
            }
        }
    }
    let id: String
    let title: String
    let readingStatus: String
    var state: State
    var updatedAt: Date?
    var error: String?
    var pageID: String?
    var metadataStatus: String? = nil
    var retryAfter: Date? = nil
    var failureCount: Int? = nil
    init(event: NotionReadingEvent, state: State, date: Date? = Date(), error: String? = nil, pageID: String? = nil) {
        self.init(id: event.queueID, title: event.title, readingStatus: event.status, state: state, date: date, error: error, pageID: pageID)
    }
    init(id: String, title: String, readingStatus: String, state: State, date: Date?, error: String? = nil, pageID: String? = nil) {
        self.id = id; self.title = title; self.readingStatus = readingStatus; self.state = state
        updatedAt = date; self.error = error; self.pageID = pageID
    }
}

@MainActor @Observable
final class NotionTracker {
    static let shared = NotionTracker()
    struct Link: Codable { let pageID: String; let status: String; var comicKey: String? = nil }
    struct Disk: Codable {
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
    }
    private(set) var connection: NotionTrackerConnection?
    private(set) var pendingCount = 0
    private(set) var activities: [NotionSyncActivity] = []
    private(set) var isBusy = false
    private(set) var needsKeychainAccess = false
    private(set) var message = "Connect your Comics Tracker to sync reading status and finish dates."
    var automatic: Bool { didSet { defaults.set(automatic, forKey: "notion.automatic"); if automatic { schedule() } else { scheduled?.cancel(); scheduled = nil } } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let vault: any NotionTrackerVault
    @ObservationIgnored private var disk: Disk
    @ObservationIgnored private var client: NotionTrackerClient?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let makeClient: (String) -> NotionTrackerClient

    init(defaults: UserDefaults = .standard, fileURL: URL = CentralStore.baseDir.appendingPathComponent("notion-tracker.json"),
         vault: any NotionTrackerVault = NotionKeychainVault(), makeClient: @escaping (String) -> NotionTrackerClient = { NotionTrackerClient(token: $0) }) {
        self.defaults = defaults; self.fileURL = fileURL; self.vault = vault; self.makeClient = makeClient
        disk = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Disk.self, from: $0) } ?? Disk()
        connection = disk.connection
        for event in disk.pending.values {
            if disk.activity[event.queueID] == nil || disk.activity[event.queueID]?.state == .syncing {
                disk.activity[event.queueID] = .init(event: event, state: .ready, date: disk.activity[event.queueID]?.updatedAt)
            }
        }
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
                disk.activity[destination] = migrated
            }
            if let metadata = disk.metadata.removeValue(forKey: source), disk.metadata[destination] == nil {
                disk.metadata[destination] = metadata
            }
        }
    }

    /// Called only after this session has qualified as real reading. No HTTP or metadata I/O here.
    func capture(key: String, state: ComicState) {
        let key = disk.identityMigrations.first(where: { $0.value == key })?.key ?? key
        guard automatic, let connection else { return }
        guard let phase = NotionReadingEvent.make(key: key, title: "", series: nil, dataSourceID: connection.dataSourceID, state: state) else { return }
        if disk.acknowledged[phase.queueID] == "Done" || disk.acknowledged[phase.queueID] == phase.status { return }
        let old = disk.pending[phase.queueID]
        if old?.status == "Done" || old?.status == phase.status { return }
        let local = LibraryModel.shared.comics.first { $0.readingKey == key }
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
                        self.disk.links[linkKey] = .init(pageID: result.pageID, status: result.status, comicKey: event.comicKey)
                        if let saved = self.disk.metadata[event.queueID] { self.disk.metadata[result.pageID] = saved }
                        self.disk.acknowledged[event.queueID] = result.status
                        let recorded = NotionReadingEvent(comicKey: event.comicKey, title: event.title, series: event.series,
                            dataSourceID: event.dataSourceID, finishedAt: result.status == "Done" ? (event.finishedAt ?? Date()) : nil)
                        // A newer reading change remains ready while this request finishes.
                        if self.disk.pending[event.queueID] == event {
                            self.disk.activity[event.queueID] = .init(event: recorded, state: .synced, pageID: result.pageID)
                        }
                        if self.disk.pending[event.queueID] == event { self.disk.pending[event.queueID] = nil }
                        do { try self.persist() }
                        catch { self.disk = beforeCommit; throw error }
                        synced += 1; self.refreshCount()
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        guard generation == self.generation else { return }
                        guard let failure = error as? NotionTrackerClient.Failure, !failure.shared else { throw error }
                        if self.disk.pending[event.queueID] == event {
                            var activity = NotionSyncActivity(event: event, state: .failed, error: self.safeMessage(error))
                            activity.failureCount = min(priorFailures + 1, 10)
                            activity.retryAfter = Date().addingTimeInterval(min(3600, 60 * pow(2, Double(priorFailures))))
                            self.disk.activity[event.queueID] = activity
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
        // Retain recent receipts; pending readings are never trimmed.
        let receipts = disk.activity.values.filter { disk.pending[$0.id] == nil }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        for receipt in receipts.dropFirst(500) { disk.activity[receipt.id] = nil }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(disk).write(to: fileURL, options: .atomic)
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

/// Reusable native rows keep a long sync history inexpensive to scroll.
final class NativeNotionActivityList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var activities: [NotionSyncActivity] = []
    private var onMetadata: ((NotionSyncActivity) -> Void)?
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter(); formatter.dateStyle = .short; formatter.timeStyle = .short; return formatter
    }()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false; hasVerticalScroller = true; scrollerStyle = .overlay
        clipsToBounds = true; contentView.clipsToBounds = true
        table.dataSource = self; table.delegate = self; table.backgroundColor = .clear
        table.rowHeight = 60; table.intercellSpacing = NSSize(width: 10, height: 2)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        let comic = NSTableColumn(identifier: .init("comic")); comic.title = "Comic"; comic.width = 430; comic.minWidth = 200
        let state = NSTableColumn(identifier: .init("state")); state.title = "Notion sync"; state.width = 170; state.minWidth = 150; state.maxWidth = 190
        let action = NSTableColumn(identifier: .init("metadata")); action.title = ""; action.width = 105; action.minWidth = 100; action.maxWidth = 110
        table.addTableColumn(comic); table.addTableColumn(state); table.addTableColumn(action)
        table.setAccessibilityLabel("Comics ready for Notion and recent sync results")
        documentView = table
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func update(_ activities: [NotionSyncActivity], onMetadata: ((NotionSyncActivity) -> Void)? = nil) {
        self.onMetadata = onMetadata
        guard self.activities != activities else { return }
        let offset = contentView.bounds.origin
        let selectedID = self.activities.indices.contains(table.selectedRow) ? self.activities[table.selectedRow].id : nil
        self.activities = activities; table.reloadData(); tile()
        if let selectedID, let index = activities.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        contentView.scroll(to: offset); reflectScrolledClipView(contentView)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { activities.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard activities.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        if identifier.rawValue == "metadata" {
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ActionCell ?? ActionCell()
            cell.identifier = identifier
            let activity = activities[row]
            cell.button.handler = { [weak self] in self?.onMetadata?(activity) }
            cell.button.setAccessibilityLabel("Metadata for " + activity.title)
            return cell
        }
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? Cell ?? Cell()
        cell.identifier = identifier
        let activity = activities[row]
        if identifier.rawValue == "comic" {
            cell.title.stringValue = activity.title
            let date = activity.updatedAt.map { dateFormatter.string(from: $0) }
            cell.detail.stringValue = activity.error ?? [activity.readingStatus, activity.metadataStatus, date].compactMap { $0 }.joined(separator: " · ")
            cell.detail.textColor = activity.state == .failed ? .systemOrange : .secondaryLabelColor
            cell.toolTip = activity.error ?? [activity.title, activity.metadataStatus].compactMap { $0 }.joined(separator: "\n")
            cell.symbol.image = nil
        } else {
            cell.title.stringValue = activity.state.label
            cell.detail.stringValue = activity.readingStatus
            cell.detail.textColor = .secondaryLabelColor
            let symbol: String
            let color: NSColor
            switch activity.state {
            case .ready: symbol = "arrow.up.circle"; color = .systemBlue
            case .syncing: symbol = "arrow.triangle.2.circlepath"; color = .secondaryLabelColor
            case .synced: symbol = "checkmark.circle.fill"; color = .systemGreen
            case .failed: symbol = "exclamationmark.triangle.fill"; color = .systemOrange
            }
            cell.symbol.image = NSImage(systemSymbolName: symbol, accessibilityDescription: activity.state.label)
            cell.symbol.contentTintColor = color
            cell.toolTip = activity.error ?? activity.state.label
        }
        cell.needsLayout = true
        return cell
    }
    private final class ActionButton: NSButton {
        var handler: (() -> Void)?
        init() {
            super.init(frame: .zero); title = "Metadata…"; bezelStyle = .rounded
            font = .systemFont(ofSize: 12); target = self; action = #selector(run)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func run() { handler?() }
    }
    private final class ActionCell: NSTableCellView {
        let button = ActionButton()
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); addSubview(button) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() { super.layout(); button.frame = NSRect(x: 2, y: (bounds.height - 28) / 2, width: max(0, bounds.width - 4), height: 28) }
    }
    private final class Cell: NSTableCellView {
        let title = NSTextField(labelWithString: "")
        let detail = NSTextField(labelWithString: "")
        let symbol = NSImageView()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            title.font = .systemFont(ofSize: 13, weight: .medium); title.lineBreakMode = .byTruncatingTail
            detail.font = .systemFont(ofSize: 11); detail.lineBreakMode = .byTruncatingTail
            addSubview(title); addSubview(detail); addSubview(symbol); textField = title
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            let inset: CGFloat = symbol.image == nil ? 4 : 28
            symbol.frame = NSRect(x: 4, y: 23, width: 18, height: 18)
            title.frame = NSRect(x: inset, y: 31, width: max(0, bounds.width - inset - 4), height: 18)
            detail.frame = NSRect(x: inset, y: 10, width: max(0, bounds.width - inset - 4), height: 16)
        }
    }
}
