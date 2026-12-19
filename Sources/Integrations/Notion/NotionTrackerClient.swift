import Foundation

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
