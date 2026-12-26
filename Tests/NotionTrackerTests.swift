import XCTest
import AppKit
import Security
import LocalAuthentication
@testable import ComicViewer

final class NotionSyncQueueTests: XCTestCase {
    private let event = NotionReadingEvent(comicKey: "old", title: "Issue", series: nil,
                                           dataSourceID: "source", finishedAt: nil)

    func testBackgroundKeychainContextNeverAllowsInteraction() {
        let background = NotionKeychainVault.authenticationContext(allowPrompt: false)
        let explicit = NotionKeychainVault.authenticationContext(allowPrompt: true)
        XCTAssertTrue(background.interactionNotAllowed)
        XCTAssertFalse(explicit.interactionNotAllowed)
        XCTAssertFalse(background === explicit)
    }

    func testLateAcknowledgementDoesNotDiscardNewerCompletion() {
        var queue = NotionSyncQueue()
        let newer = NotionReadingEvent(comicKey: event.comicKey, title: event.title, series: nil,
                                       dataSourceID: event.dataSourceID, finishedAt: Date())
        queue.pending[newer.queueID] = newer
        queue.activity[newer.queueID] = .init(event: newer, state: .ready)
        queue.acknowledge(event, linkKey: "source|file", pageID: "page", status: event.status)
        queue.recordFailure(event, message: "stale", priorFailures: 0)
        XCTAssertEqual(queue.links["source|file"]?.pageID, "page")
        XCTAssertEqual(queue.pending[newer.queueID], newer)
        XCTAssertEqual(queue.activity[newer.queueID]?.state, .ready)
        queue.acknowledge(newer, linkKey: "source|file", pageID: "page", status: newer.status)
        XCTAssertNil(queue.pending[newer.queueID])
        XCTAssertEqual(queue.acknowledged[newer.queueID], "Done")
    }

    func testRetryScheduleSurvivesMoveAndRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = NotionQueueStore(fileURL: folder.appendingPathComponent("queue.json"))
        let now = Date(timeIntervalSince1970: 1000)
        var queue = NotionSyncQueue()
        queue.pending[event.queueID] = event
        queue.recordFailure(event, message: "retry", priorFailures: 2, now: now)
        NotionSyncQueue.migrateReferences(in: &queue, from: "old", to: "new")
        try store.save(&queue)
        let restored = store.load()
        XCTAssertNil(restored.activity[event.queueID])
        XCTAssertEqual(restored.pending["source|new"]?.comicKey, "new")
        XCTAssertEqual(restored.activity["source|new"]?.failureCount, 3)
        XCTAssertEqual(restored.activity["source|new"]?.retryAfter, now.addingTimeInterval(240))
    }

    func testReceiptRetentionOnlyAfterSuccessfulWriteAndNeverForPendingItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var queue = NotionSyncQueue()
        for i in 0...500 {
            let id = "receipt-\(i)"
            queue.activity[id] = .init(id: id, title: "Issue", readingStatus: "Done", state: .synced,
                                       date: Date(timeIntervalSince1970: Double(i)))
        }
        queue.pending[event.queueID] = event
        queue.activity[event.queueID] = .init(event: event, state: .syncing, date: .distantPast)
        let blocked = root.appendingPathComponent("file")
        try Data().write(to: blocked)
        XCTAssertThrowsError(try NotionQueueStore(fileURL: blocked.appendingPathComponent("queue.json")).save(&queue))
        XCTAssertEqual(queue.activity.count, 502)
        let store = NotionQueueStore(fileURL: root.appendingPathComponent("queue.json"))
        try store.save(&queue)
        let restored = store.load()
        XCTAssertEqual(restored.activity.count, 501)
        XCTAssertNil(restored.activity["receipt-0"])
        XCTAssertEqual(restored.pending[event.queueID], event)
        XCTAssertEqual(restored.activity[event.queueID]?.state, .ready)
    }
}

@MainActor
final class NotionTrackerTests: XCTestCase {
    func testStableIdentityMigrationPreservesLinkedPagesAndAcknowledgements() throws {
        let old = "online:v1:https://example.com/issue"
        let key = OnlineIssueIdentity(sourceID: "source", issueID: "issue").key
        let event = NotionReadingEvent(comicKey: old, title: "Issue", series: "Series",
            dataSourceID: UUID().uuidString.lowercased(), finishedAt: Date())
        let nextID = event.dataSourceID + "|" + key
        var disk = NotionTracker.Disk()
        disk.pending[event.queueID] = event
        disk.links[event.queueID] = .init(pageID: "existing-page", status: "Done", comicKey: old)
        disk.acknowledged[event.queueID] = "Done"
        disk.activity[event.queueID] = .init(event: event, state: .synced, pageID: "existing-page")
        NotionTracker.migrateReferences(in: &disk, from: old, to: key)
        XCTAssertNil(disk.pending[event.queueID])
        XCTAssertEqual(disk.pending[nextID]?.comicKey, key)
        XCTAssertEqual(disk.links[nextID]?.pageID, "existing-page")
        XCTAssertEqual(disk.acknowledged[nextID], "Done")
        XCTAssertEqual(disk.activity[nextID]?.pageID, "existing-page")
        XCTAssertEqual(disk.activity[nextID]?.id, nextID)
        NotionTracker.migrateReferences(in: &disk, from: old, to: key)
        XCTAssertEqual(disk.pending.count, 1)
    }

    func testSilentKeychainPolicySuppressesLegacyUIAndRestoresItAfterFailure() throws {
        var before = DarwinBoolean(true)
        XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&before), errSecSuccess)
        XCTAssertThrowsError(try NotionKeychainVault.withInteractionPolicy(allowPrompt: false) {
            var during = DarwinBoolean(true)
            XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&during), errSecSuccess)
            XCTAssertFalse(during.boolValue)
            throw CocoaError(.userCancelled)
        })
        var after = DarwinBoolean(false)
        XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&after), errSecSuccess)
        XCTAssertEqual(after.boolValue, before.boolValue)
    }

    func testVaultWithoutSilentImplementationNeverFallsBackToInteractiveRead() async throws {
        final class InteractiveVault: NotionTrackerVault {
            var reads = 0
            func read() throws -> String? { reads += 1; return "fake" }
            func save(_ secret: String) throws { }
            func remove() throws { }
        }
        let vault = InteractiveVault()
        do { _ = try await vault.readWithoutPromptAsync(); XCTFail("Silent access must fail closed") }
        catch let error as NotionKeychainVault.AccessFailure { XCTAssertEqual(error.status, errSecInteractionNotAllowed) }
        XCTAssertEqual(vault.reads, 0)
    }

    private let database = "10000000-0000-0000-0000-000000000001"
    private let source = "20000000-0000-0000-0000-000000000002"
    private let page = "30000000-0000-0000-0000-000000000003"
    private struct Reply: Sendable { let code: Int; let data: Data }
    private actor Server {
        var replies: [Reply]
        var calls: [URLRequest] = []
        init(_ replies: [Reply]) { self.replies = replies }
        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            calls.append(request)
            guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
            let reply = replies.removeFirst()
            return (reply.data, HTTPURLResponse(url: request.url!, statusCode: reply.code, httpVersion: nil, headerFields: nil)!)
        }
    }
    private final class Vault: NotionTrackerVault {
        var secret: String?
        var fail = false
        var reads = 0
        var silentReads = 0
        var readError: Error?
        var silentError: Error?
        func read() throws -> String? { reads += 1; if let readError { throw readError }; return secret }
        func readWithoutPromptAsync() async throws -> String? {
            silentReads += 1
            if let silentError { throw silentError }
            return secret
        }
        func save(_ secret: String) throws { if fail { throw CocoaError(.fileWriteNoPermission) }; self.secret = secret }
        func remove() throws { secret = nil }
    }
    private func reply(_ object: [String: Any], code: Int = 200) throws -> Reply {
        Reply(code: code, data: try JSONSerialization.data(withJSONObject: object))
    }
    private func schemaReplies() throws -> [Reply] {
        try [reply(["data_sources": [["id": source]]]), reply(["properties": [
            "Title": ["type": "title"], "Status": ["type": "status", "status": ["options": [["name": "In progress"], ["name": "Done"]]]],
            "Date Finished": ["type": "date"]
        ]])]
    }
    private var connection: NotionTrackerConnection { .init(databaseID: database, dataSourceID: source, titleProperty: "Title") }
    private func event(finished: Bool = false) -> NotionReadingEvent {
        .init(comicKey: "/fixture/book.cbz", title: "Book #1", series: "Book", dataSourceID: source, finishedAt: finished ? Date(timeIntervalSince1970: 1_000_000) : nil)
    }
    private func client(_ server: Server) -> NotionTrackerClient {
        NotionTrackerClient(token: "fake-test-secret", interval: 0, transport: { try await server.send($0) })
    }
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
    private func wait(_ tracker: NotionTracker) async throws {
        for _ in 0..<200 {
            if !tracker.isBusy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Sync did not finish")
    }

    func testEmptyQueueNeverRequestsKeychainAccess() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let file = folder.appendingPathComponent("tracker.json")
        var disk = NotionTracker.Disk(); disk.connection = connection
        try JSONEncoder().encode(disk).write(to: file)
        let vault = Vault()
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault)
        tracker.syncNow()
        tracker.syncNow(allowKeychainPrompt: false)
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(vault.reads, 0)
        XCTAssertEqual(vault.silentReads, 0)
    }

    func testBackgroundAuthorizationFailureWaitsForExplicitUnlockAndPreservesQueue() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let file = folder.appendingPathComponent("tracker.json")
        var disk = NotionTracker.Disk(); disk.connection = connection; disk.pending[event().queueID] = event()
        try JSONEncoder().encode(disk).write(to: file)
        let vault = Vault(); vault.secret = "fake-test-secret"
        vault.silentError = NotionKeychainVault.AccessFailure(status: -25308)
        let server = Server(try [reply(["results": []]), reply(["id": page])])
        let nextClient = client(server)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in nextClient })
        tracker.automatic = true
        tracker.syncNow(allowKeychainPrompt: false); try await wait(tracker)
        XCTAssertTrue(tracker.needsKeychainAccess)
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(vault.silentReads, 1)
        XCTAssertEqual(vault.reads, 0)
        XCTAssertTrue(tracker.message.contains("Settings"), "Explain the explicit unlock action without a startup dialog")
        tracker.syncNow(allowKeychainPrompt: false)
        XCTAssertEqual(vault.silentReads, 1)
        tracker.syncNow(); try await wait(tracker)
        XCTAssertFalse(tracker.needsKeychainAccess)
        XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertEqual(vault.reads, 1)
        tracker.automatic = false
    }

    func testCancelledManualUnlockDoesNotRetryInBackground() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let file = folder.appendingPathComponent("tracker.json")
        var disk = NotionTracker.Disk(); disk.connection = connection; disk.pending[event().queueID] = event()
        try JSONEncoder().encode(disk).write(to: file)
        let vault = Vault(); vault.readError = NotionKeychainVault.AccessFailure(status: -128)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault)
        tracker.syncNow(); try await wait(tracker)
        XCTAssertTrue(tracker.needsKeychainAccess)
        tracker.syncNow(allowKeychainPrompt: false)
        XCTAssertEqual(vault.reads, 1)
        XCTAssertEqual(vault.silentReads, 0)
        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func testDatabaseLinksIgnoreViewIDsAndRejectOtherSites() throws {
        XCTAssertEqual(try NotionTrackerClient.databaseID(from: database), database)
        XCTAssertEqual(try NotionTrackerClient.databaseID(from: "https://www.notion.so/Comics-10000000000000000000000000000001?v=not-a-database"), database)
        XCTAssertEqual(try NotionTrackerClient.databaseID(from: "https://app.notion.com/p/10000000000000000000000000000001?pvs=204"), database)
        XCTAssertThrowsError(try NotionTrackerClient.databaseID(from: "https://attacker.invalid/10000000000000000000000000000001"))
        XCTAssertThrowsError(try NotionTrackerClient.databaseID(from: "invalid"))
    }
    func testConnectionChecksSchemaAndUsesVersionedAuthenticatedAPI() async throws {
        let server = Server(try schemaReplies())
        let result = try await client(server).connect(databaseID: database)
        XCTAssertEqual(result, connection)
        let calls = await server.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].url?.host, "api.notion.com")
        XCTAssertEqual(calls[0].value(forHTTPHeaderField: "Notion-Version"), "2025-09-03")
        XCTAssertEqual(calls[0].value(forHTTPHeaderField: "Authorization"), "Bearer fake-test-secret")
    }
    func testInvalidSchemaDoesNotWriteAnything() async throws {
        let server = Server(try [reply(["data_sources": [["id": source]]]), reply(["properties": ["Title": ["type": "title"]]])])
        do { _ = try await client(server).connect(databaseID: database); XCTFail("Invalid schema accepted") } catch { }
        let calls = await server.calls
        XCTAssertTrue(calls.allSatisfy { $0.httpMethod == "GET" })
    }
    func testCreatingAndFinishingAComicUsesOneLinkedPageAndOnlyOwnedFields() async throws {
        let server = Server(try [reply(["results": [], "has_more": false]), reply(["id": page]),
            reply(["id": page, "parent": ["data_source_id": source], "properties": ["Status": ["status": ["name": "In progress"]], "Writer": ["rich_text": [["text": ["content": "Keep this"]]]]]]), reply(["id": page])])
        let client = client(server)
        let created = try await client.sync(event(), connection: connection, linkedPageID: nil)
        let finished = try await client.sync(event(finished: true), connection: connection, linkedPageID: created.pageID)
        XCTAssertEqual(created.pageID, finished.pageID); XCTAssertEqual(finished.status, "Done")
        let calls = await server.calls
        XCTAssertEqual(calls.map(\.httpMethod), ["POST", "POST", "GET", "PATCH"])
        let creation = try body(calls[1]); let parent = try XCTUnwrap(creation["parent"] as? [String: String])
        XCTAssertEqual(parent["data_source_id"], source)
        let patch = try XCTUnwrap(body(calls[3])["properties"] as? [String: Any])
        XCTAssertEqual(Set(patch.keys), ["Status", "Date Finished"])
    }
    func testExactMatchPreservesPreviouslyFinishedStatusAndDate() async throws {
        let server = Server(try [reply(["results": [["id": page, "properties": ["Status": ["status": ["name": "Done"]], "Date Finished": ["date": ["start": "2020-01-01"]]]]], "has_more": false])])
        let result = try await client(server).sync(event(), connection: connection, linkedPageID: nil)
        XCTAssertEqual(result.status, "Done")
        let calls = await server.calls
        XCTAssertEqual(calls.count, 1)
        let query = try body(calls[0]); let filter = try XCTUnwrap(query["filter"] as? [String: Any])
        XCTAssertEqual((filter["title"] as? [String: String])?["equals"], "Book #1")
    }
    func testAmbiguousAndMalformedSearchesNeverCreateOrUpdatePages() async throws {
        for response in [["results": [["id": page], ["id": database]], "has_more": false], ["unexpected": true]] as [[String: Any]] {
            let server = Server(try [reply(response)])
            do { _ = try await client(server).sync(event(), connection: connection, linkedPageID: nil); XCTFail("Unsafe result accepted") } catch { }
            let calls = await server.calls; XCTAssertEqual(calls.count, 1)
        }
    }
    func testMovedLinkedPagesAreNotUpdatedAndSecretsAreNotEchoedInErrors() async throws {
        let moved = Server(try [reply(["id": page, "parent": ["data_source_id": database]])])
        do { _ = try await client(moved).sync(event(), connection: connection, linkedPageID: page); XCTFail("Moved entry updated") } catch { }
        let calls = await moved.calls; XCTAssertEqual(calls.count, 1)
        let rejected = Server(try [reply(["message": "fake-test-secret"], code: 401)])
        do { _ = try await client(rejected).connect(databaseID: database); XCTFail("Unauthorized connection accepted") }
        catch { XCTAssertFalse(error.localizedDescription.contains("fake-test-secret")) }
    }
    func testSameTitleCannotOverwriteAnotherComicsLinkedEntry() async throws {
        let server = Server(try [reply(["results": [["id": page, "properties": ["Status": ["status": ["name": "In progress"]]]]], "has_more": false])])
        do {
            _ = try await client(server).sync(event(finished: true), connection: connection, linkedPageID: nil, unavailablePageIDs: [page])
            XCTFail("Another comic's linked entry was updated")
        } catch { }
        let calls = await server.calls; XCTAssertEqual(calls.count, 1)
    }

    func testRejectedItemDoesNotStarveHealthyReadingAndBackoffSurvivesRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let bad = NotionReadingEvent(comicKey: "online:v2:a", title: "Bad", series: nil, dataSourceID: source, finishedAt: nil)
        let good = NotionReadingEvent(comicKey: "online:v2:z", title: "Good", series: nil, dataSourceID: source, finishedAt: nil)
        var disk = NotionTracker.Disk(); disk.connection = connection
        disk.pending = [bad.queueID: bad, good.queueID: good]
        disk.links[bad.queueID] = .init(pageID: database, status: "", comicKey: bad.comicKey)
        disk.links[good.queueID] = .init(pageID: page, status: "", comicKey: good.comicKey)
        let file = folder.appendingPathComponent("tracker.json")
        try JSONEncoder().encode(disk).write(to: file)
        let server = Server(try [reply([:], code: 404), reply([
            "id": page, "parent": ["data_source_id": source],
            "properties": ["Status": ["status": ["name": "Done"]]]
        ])])
        let vault = Vault(); vault.secret = "fake-test-secret"
        let client = client(server)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        tracker.syncNow(); try await wait(tracker)
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.activities.first { $0.id == good.queueID }?.state, .synced)
        XCTAssertEqual(tracker.activities.first { $0.id == bad.queueID }?.state, .failed)
        let saved = try JSONDecoder().decode(NotionTracker.Disk.self, from: Data(contentsOf: file))
        XCTAssertNotNil(saved.activity[bad.queueID]?.retryAfter)
        XCTAssertEqual(saved.activity[bad.queueID]?.failureCount, 1)
        let restored = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        restored.syncNow(allowKeychainPrompt: false); try await wait(restored)
        let calls = await server.calls
        XCTAssertEqual(calls.count, 2, "Automatic retry must respect the saved item backoff")
        tracker.automatic = false; restored.automatic = false
    }

    func testSharedNotionFailureStopsBatchAndRetainsEveryItem() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        var disk = NotionTracker.Disk(); disk.connection = connection
        for key in ["online:v2:a", "online:v2:z"] {
            let row = NotionReadingEvent(comicKey: key, title: key, series: nil, dataSourceID: source, finishedAt: nil)
            disk.pending[row.queueID] = row
        }
        let file = folder.appendingPathComponent("tracker.json")
        try JSONEncoder().encode(disk).write(to: file)
        let server = Server(try [reply([:], code: 401)])
        let vault = Vault(); vault.secret = "fake-test-secret"; let client = client(server)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        tracker.syncNow(); try await wait(tracker)
        XCTAssertEqual(tracker.pendingCount, 2)
        let calls = await server.calls; XCTAssertEqual(calls.count, 1)
        tracker.automatic = false
    }

    func testPreviewsAndUnknownPageCountsCannotBecomeFinishedEntries() {
        var state = ComicState(lastPage: "last", lastIndex: 4, pageCount: 5, readingQualified: false)
        XCTAssertNil(NotionReadingEvent.make(key: "comic", title: "Comic", series: nil, dataSourceID: source, state: state))
        state.readingQualified = true; state.pageCount = 0
        XCTAssertEqual(NotionReadingEvent.make(key: "comic", title: "Comic", series: nil, dataSourceID: source, state: state)?.status, "In progress")
        state.pageCount = 5
        XCTAssertEqual(NotionReadingEvent.make(key: "comic", title: "Comic", series: nil, dataSourceID: source, state: state)?.status, "Done")
    }
    func testDurableQueueExcludesPreviewsAndPreservesCompletionUntilRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let server = Server(try schemaReplies() + [reply([:], code: 503)])
        let vault = Vault(); let client = client(server)
        let file = folder.appendingPathComponent("tracker.json")
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        await tracker.connect(secret: "fake-test-secret", database: database)
        XCTAssertNotNil(tracker.connection); XCTAssertTrue(tracker.automatic)
        var state = ComicState(lastPage: "page", lastIndex: 0, pageCount: 5, readingQualified: false)
        tracker.capture(key: "/fixture/book.cbz", state: state); XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertTrue(tracker.activities.isEmpty)
        state.readingQualified = true
        tracker.capture(key: "/fixture/book.cbz", state: state); XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.activities.first?.state, .ready)
        XCTAssertEqual(tracker.activities.first?.readingStatus, "In progress")
        state.lastIndex = 4; tracker.capture(key: "/fixture/book.cbz", state: state)
        state.lastIndex = 1; tracker.capture(key: "/fixture/book.cbz", state: state)
        let queued = try JSONDecoder().decode(NotionTracker.Disk.self, from: Data(contentsOf: file))
        XCTAssertEqual(queued.pending.values.first?.status, "Done")
        XCTAssertEqual(tracker.activities.first?.readingStatus, "Done")
        tracker.syncNow(); try await wait(tracker)
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.activities.first?.state, .failed)
        XCTAssertTrue(tracker.activities.first?.error?.contains("503") == true)
        let restored = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        XCTAssertEqual(restored.pendingCount, 1)
        XCTAssertEqual(restored.activities.first?.state, .failed)
        XCTAssertEqual(restored.connection, connection)
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("fake-test-secret"))
        tracker.automatic = false; restored.automatic = false
    }
    func testSuccessfulSyncIsDurableAndRepeatedPagesDoNotQueueMoreWrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let server = Server(try schemaReplies() + [reply(["results": [], "has_more": false]), reply(["id": page])])
        let client = client(server); let vault = Vault(); let file = folder.appendingPathComponent("tracker.json")
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        await tracker.connect(secret: "fake-test-secret", database: database)
        var state = ComicState(lastPage: "page", lastIndex: 0, pageCount: 5, readingQualified: true)
        tracker.capture(key: "/fixture/book.cbz", state: state); tracker.syncNow(); try await wait(tracker)
        XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertEqual(tracker.activities.first?.state, .synced)
        XCTAssertEqual(tracker.activities.first?.pageID, page)
        XCTAssertNotNil(tracker.activities.first?.updatedAt)
        let saved = try Data(contentsOf: file)
        state.lastIndex = 1; tracker.capture(key: "/fixture/book.cbz", state: state)
        XCTAssertEqual(tracker.pendingCount, 0); XCTAssertEqual(try Data(contentsOf: file), saved)
        let restored = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        restored.capture(key: "/fixture/book.cbz", state: state)
        XCTAssertEqual(restored.pendingCount, 0)
        let disk = try JSONDecoder().decode(NotionTracker.Disk.self, from: saved)
        XCTAssertEqual(disk.links.values.first?.pageID, page)
        let calls = await server.calls; XCTAssertEqual(calls.count, 4)
        tracker.automatic = false; restored.automatic = false
    }

    func testAnotherTrackerCannotReceiveQueuedEvents() async throws {
        let server = Server([])
        let wrong = NotionTrackerConnection(databaseID: database, dataSourceID: database, titleProperty: "Title")
        do { _ = try await client(server).sync(event(), connection: wrong, linkedPageID: nil); XCTFail("Cross-tracker write accepted") } catch { }
        let calls = await server.calls; XCTAssertTrue(calls.isEmpty)
    }

    func testOlderSavedConnectionsAndQueuesGainActivityWithoutLosingTheirData() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let event = event(); var disk = NotionTracker.Disk()
        disk.connection = connection; disk.pending[event.queueID] = event
        disk.links["existing"] = .init(pageID: page, status: "In progress", comicKey: event.comicKey)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(disk)) as? [String: Any])
        legacy.removeValue(forKey: "activity")
        let file = folder.appendingPathComponent("tracker.json")
        try JSONSerialization.data(withJSONObject: legacy).write(to: file)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: Vault())
        XCTAssertEqual(tracker.connection, connection); XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.activities.first?.title, event.title)
        XCTAssertEqual(tracker.activities.first?.state, .ready)
        let decoded = try JSONDecoder().decode(NotionTracker.Disk.self, from: Data(contentsOf: file))
        XCTAssertEqual(decoded.links["existing"]?.pageID, page)
        XCTAssertEqual(decoded.pending[event.queueID], event)
    }

    func testAlreadySyncedComicsAreVisibleWhenUpgradingWithoutInventingATimestamp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        var disk = NotionTracker.Disk(); disk.connection = connection
        disk.links[source + "|old-file-identity"] = .init(pageID: page, status: "Done", comicKey: "/fixture/Older Comic.cbz")
        let file = folder.appendingPathComponent("tracker.json")
        try JSONEncoder().encode(disk).write(to: file)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: Vault())
        XCTAssertEqual(tracker.activities.count, 1)
        XCTAssertEqual(tracker.activities.first?.title, "Older Comic")
        XCTAssertEqual(tracker.activities.first?.readingStatus, "Done")
        XCTAssertEqual(tracker.activities.first?.state, .synced)
        XCTAssertNil(tracker.activities.first?.updatedAt)
        XCTAssertEqual(tracker.activities.first?.pageID, page)
    }

    func testInterruptedSyncDisplaysReadyAfterRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let event = event(); var disk = NotionTracker.Disk()
        disk.connection = connection; disk.pending[event.queueID] = event
        disk.activity[event.queueID] = .init(event: event, state: .syncing)
        let file = folder.appendingPathComponent("tracker.json")
        try JSONEncoder().encode(disk).write(to: file)
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: Vault())
        XCTAssertEqual(tracker.activities.first?.state, .ready)
        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func testLargeNativeActivityListReusesVisibleRowsAndKeepsItsScrollPosition() throws {
        let scroll = NativeNotionActivityList(frame: NSRect(x: 0, y: 0, width: 700, height: 260))
        let items = (0..<1000).map { index in
            NotionSyncActivity(event: .init(comicKey: "comic-\(index)", title: "Comic \(index)", series: nil,
                dataSourceID: source, finishedAt: nil), state: .ready)
        }
        scroll.update(items)
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = scroll; window.orderFront(nil)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        XCTAssertEqual(table.numberOfRows, 1000)
        let allocated = (0..<1000).filter { table.rowView(atRow: $0, makeIfNecessary: false) != nil }.count
        XCTAssertLessThan(allocated, 40)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1200)); scroll.reflectScrolledClipView(scroll.contentView)
        var updated = items; updated[20].state = .synced
        scroll.update(updated); scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 1200, accuracy: 1)
        let cell = try XCTUnwrap(table.view(atColumn: 1, row: 20, makeIfNecessary: true))
        XCTAssertTrue(cell.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Synced" })
    }

    private func metadataSchema() -> [String: [String: Any]] {
        ["Writer": ["type": "rich_text"], "Artist": ["type": "rich_text"], "Series": ["type": "rich_text"], "Issues": ["type": "rich_text"],
         "Publisher": ["type": "select", "select": ["options": [["name": "DC"], ["name": "Marvel"], ["name": "Other"]]]]]
    }
    private func metadata() -> NotionComicMetadata {
        var metadata = NotionComicMetadata(); metadata.writer = "Writer"; metadata.artist = "Artist"
        metadata.publisher = "DC Comics"; metadata.series = "Series"; metadata.issues = "#606"
        metadata.sourceName = "Fixture source"; return metadata
    }
    func testMissingMetadataPreservesEnteredFieldsAndUsesExistingPublisherOptions() throws {
        let existing: [String: [String: Any]] = [
            "Writer": ["rich_text": [["plain_text": "My writer"]]], "Issues": ["rich_text": [["text": ["content": "My issues"]]]]
        ]
        let patch = NotionTrackerClient.missingMetadata(metadata(), properties: existing, schema: metadataSchema())
        XCTAssertEqual(Set(patch.keys), ["Artist", "Publisher", "Series"])
        XCTAssertEqual((patch["Publisher"] as? [String: [String: String]])?["select"]?["name"], "DC")
        var unknown = metadata(); unknown.publisher = "A publisher not in the tracker"
        XCTAssertNil(NotionTrackerClient.missingMetadata(unknown, properties: [:], schema: metadataSchema())["Publisher"])
        let protected: [String: [String: Any]] = ["Publisher": ["select": ["name": "Marvel"]]]
        XCTAssertNil(NotionTrackerClient.missingMetadata(metadata(), properties: protected, schema: metadataSchema())["Publisher"])
    }
    func testCompletedComicCanReceiveMetadataWithoutChangingItsStatusOrFinishDate() async throws {
        let server = Server(try [reply(["results": [["id": page, "properties": ["Status": ["status": ["name": "Done"]], "Date Finished": ["date": ["start": "2020-01-01"]]]]], "has_more": false]),
            reply(["properties": metadataSchema()]), reply(["id": page])])
        let result = try await client(server).sync(event(), connection: connection, linkedPageID: nil, metadata: metadata())
        XCTAssertEqual(result.status, "Done")
        let calls = await server.calls
        XCTAssertEqual(calls.count, 3)
        let patch = try XCTUnwrap(body(calls[2])["properties"] as? [String: Any])
        XCTAssertEqual(Set(patch.keys), ["Writer", "Artist", "Publisher", "Series", "Issues"])
        XCTAssertNil(patch["Status"]); XCTAssertNil(patch["Date Finished"]); XCTAssertNil(patch["Title"])
    }
    func testNewComicsIncludeAvailableMetadataInTheSameNotionCreation() async throws {
        let server = Server(try [reply(["results": [], "has_more": false]), reply(["properties": metadataSchema()]), reply(["id": page])])
        _ = try await client(server).sync(event(), connection: connection, linkedPageID: nil, metadata: metadata())
        let calls = await server.calls
        let fields = try XCTUnwrap(body(calls[2])["properties"] as? [String: Any])
        XCTAssertNotNil(fields["Writer"]); XCTAssertNotNil(fields["Artist"]); XCTAssertNotNil(fields["Title"]); XCTAssertNotNil(fields["Status"])
        XCTAssertNil(fields["Source"])
    }
    func testMetadataBackfillUpdatesOnlyEmptyFieldsOnTheLinkedEntry() async throws {
        let server = Server(try [reply(["id": page, "parent": ["data_source_id": source], "properties": [
            "Writer": ["rich_text": [["plain_text": "Preserved"]]], "Series": ["rich_text": [["plain_text": "Preserved"]]],
            "Issues": ["rich_text": [["plain_text": "Preserved"]]], "Publisher": ["select": ["name": "Marvel"]]
        ]]), reply(["properties": metadataSchema()]), reply(["id": page])])
        let fields = try await client(server).fillMetadata(metadata(), connection: connection, pageID: page)
        XCTAssertEqual(fields, ["Artist"])
        let calls = await server.calls
        let patch = try XCTUnwrap(body(calls[2])["properties"] as? [String: Any])
        XCTAssertEqual(Set(patch.keys), ["Artist"])
    }
    func testEmbeddedMetadataMapsDistinctArtCreditsAndIssueNumber() {
        var info = ComicInfo(); info.writer = "Writer"; info.series = "Series"; info.number = "606"; info.publisher = "DC Comics"
        info.penciller = "A, B"; info.inker = "B, C"; info.colorist = "C, D"
        let metadata = NotionComicMetadata(info: info)
        XCTAssertEqual(metadata.artist, "A, B, C, D"); XCTAssertEqual(metadata.writer, "Writer")
        XCTAssertEqual(metadata.issues, "#606"); XCTAssertEqual(metadata.sourceName, "ComicInfo.xml")
    }
    func testComicVineCreditsComeFromTheRequestedIssueRatherThanTheFirst() async throws {
        var paths: [String] = []
        let info = try await ComicVine.trackerInfo(forVolume: 99, issueNumber: "606", request: { path, items in
            paths.append(path)
            if path.hasPrefix("/volume") { return ["results": ["name": "Action Comics Weekly", "publisher": ["name": "DC Comics"], "first_issue": ["id": 1]]] }
            if path == "/issues" {
                XCTAssertEqual(items.first { $0.name == "filter" }?.value, "volume:99,issue_number:606")
                return ["results": [["id": 606]], "number_of_total_results": 1]
            }
            return ["results": ["issue_number": "606", "person_credits": [["name": "Actual writer", "role": "writer"], ["name": "Actual artist", "role": "penciller"]]]]
        })
        XCTAssertEqual(info.writer, "Actual writer"); XCTAssertEqual(info.penciller, "Actual artist")
        XCTAssertEqual(paths.last, "/issue/4000-606"); XCTAssertFalse(paths.contains("/issue/4000-1"))
    }
    func testComicVineDoesNotGuessCreditsForAnUnspecifiedMultiIssueVolume() async throws {
        var calls = 0
        let info = try await ComicVine.trackerInfo(forVolume: 99, issueNumber: "", request: { path, _ in
            calls += 1
            if path.hasPrefix("/volume") { return ["results": ["name": "Series", "publisher": ["name": "DC Comics"]]] }
            return ["results": [["id": 1], ["id": 2]], "number_of_total_results": 60]
        })
        XCTAssertEqual(calls, 2); XCTAssertNil(info.writer); XCTAssertNil(info.penciller)
        XCTAssertEqual(info.publisher, "DC Comics")
    }
    func testComicVineSingleIssueCollectedEditionHasAnUnambiguousCreditSource() async throws {
        let info = try await ComicVine.trackerInfo(forVolume: 99, issueNumber: "", request: { path, _ in
            if path.hasPrefix("/volume") { return ["results": ["name": "Omnibus"]] }
            if path == "/issues" { return ["results": [["id": 777]], "number_of_total_results": 1] }
            XCTAssertEqual(path, "/issue/4000-777")
            return ["results": ["issue_number": "1", "person_credits": [["name": "Book writer", "role": "writer"]]]]
        })
        XCTAssertEqual(info.writer, "Book writer"); XCTAssertEqual(info.number, "1")
    }

    func testAutomaticSyncReadsEmbeddedMetadataWithoutDoingWorkOnTheReader() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let book = folder.appendingPathComponent("Book")
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try Data("<ComicInfo><Writer>Embedded writer</Writer><Series>Embedded series</Series><Number>606</Number><Publisher>DC Comics</Publisher></ComicInfo>".utf8).write(to: book.appendingPathComponent("ComicInfo.xml"))
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let server = Server(try schemaReplies() + [reply(["results": [], "has_more": false]), reply(["properties": metadataSchema()]), reply(["id": page])])
        let client = client(server); let vault = Vault()
        let tracker = NotionTracker(defaults: defaults, fileURL: folder.appendingPathComponent("tracker.json"), vault: vault, makeClient: { _ in client })
        await tracker.connect(secret: "fake-test-secret", database: database)
        tracker.capture(key: book.path, state: ComicState(lastPage: "page", lastIndex: 0, pageCount: 5, readingQualified: true))
        tracker.syncNow(); try await wait(tracker)
        XCTAssertEqual(tracker.pendingCount, 0)
        let calls = await server.calls
        let fields = try XCTUnwrap(body(calls.last!)["properties"] as? [String: Any])
        XCTAssertNotNil(fields["Writer"]); XCTAssertNotNil(fields["Series"]); XCTAssertNotNil(fields["Issues"])
        tracker.automatic = false
    }
    func testReviewedMetadataSurvivesRestartAndIsRecordedAsFeedback() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        var disk = NotionTracker.Disk(); disk.connection = connection
        disk.links[source + "|identity"] = .init(pageID: page, status: "In progress", comicKey: "/fixture/book.cbz")
        let file = folder.appendingPathComponent("tracker.json"); try JSONEncoder().encode(disk).write(to: file)
        let server = Server(try [reply(["id": page, "parent": ["data_source_id": source], "properties": [:]]), reply(["properties": metadataSchema()]), reply(["id": page])])
        let client = client(server); let vault = Vault(); vault.secret = "fake-test-secret"
        let tracker = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        let activity = try XCTUnwrap(tracker.activities.first)
        let success = await tracker.applyMetadata(metadata(), to: activity)
        XCTAssertTrue(success)
        XCTAssertTrue(tracker.activities.first?.metadataStatus?.contains("Writer") == true)
        let restored = NotionTracker(defaults: defaults, fileURL: file, vault: vault, makeClient: { _ in client })
        let saved = await restored.metadata(for: try XCTUnwrap(restored.activities.first))
        XCTAssertEqual(saved.writer, "Writer"); XCTAssertEqual(saved.sourceName, "Fixture source")
        XCTAssertEqual(restored.activities.first?.readingStatus, "In progress")
        XCTAssertEqual(restored.activities.first?.state, .synced)
    }

    func testCredentialFailureDoesNotEnableSync() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString; let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let server = Server(try schemaReplies()); let client = client(server)
        let vault = Vault(); vault.fail = true
        let tracker = NotionTracker(defaults: defaults, fileURL: folder.appendingPathComponent("tracker.json"), vault: vault, makeClient: { _ in client })
        await tracker.connect(secret: "fake-test-secret", database: database)
        XCTAssertNil(tracker.connection); XCTAssertFalse(tracker.automatic)
        XCTAssertNil(vault.secret)
    }
}
