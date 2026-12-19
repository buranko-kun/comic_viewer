import XCTest
@testable import Comic_Viewer

private actor ProgressSender {
    var rows: [PendingReadingProgress] = []
    var shouldFail = false
    var delay: Duration = .zero
    func configure(fail: Bool, delay: Duration = .zero) { shouldFail = fail; self.delay = delay }
    func send(_ row: PendingReadingProgress) async throws {
        rows.append(row)
        let fail = shouldFail
        try await Task.sleep(for: delay)
        if fail { throw URLError(.networkConnectionLost) }
    }
    func sent() -> [PendingReadingProgress] { rows }
}

@MainActor
final class ProgressSyncTests: XCTestCase {
    func testLateAcknowledgementAfterDisconnectLeavesProgressForRetry() async throws {
        let suite = "ProgressSyncTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("first.local", forKey: "conn.host")
        let started = expectation(description: "Sending")
        let returned = expectation(description: "Late acknowledgement")
        let connection = ServerConnection(defaults: defaults, sendProgress: { _, _ in
            started.fulfill()
            // Simulate a transport that reports success even after cancellation.
            try? await Task.sleep(for: .seconds(10))
            returned.fulfill()
        })
        connection.queueProgress(comicID: "issue", index: 7, count: 12, seconds: 10, visited: 3)
        connection.retryPendingProgress()
        await fulfillment(of: [started], timeout: 3)
        connection.disconnect()
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        let data = try XCTUnwrap(defaults.data(forKey: "progress.pending"))
        let pending = try JSONDecoder().decode([String: PendingReadingProgress].self, from: data)
        XCTAssertEqual(pending.values.first?.index, 7)
    }

    func testRetrySleepDoesNotRetainDiscardedConnection() async throws {
        let suite = "ProgressSyncTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("first.local", forKey: "conn.host")
        var connection: ServerConnection? = ServerConnection(defaults: defaults, progressRetryDelay: .seconds(10),
            sendProgress: { _, _ in throw URLError(.networkConnectionLost) })
        weak var reference = connection
        connection?.queueProgress(comicID: "issue", index: 1, count: 3, seconds: 10, visited: 3)
        connection?.retryPendingProgress()
        for _ in 0..<100 where connection?.progressSyncError == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(connection?.progressSyncError)
        connection = nil
        XCTAssertNil(reference)
    }

    func testLiveMacPairingImagesAndAcknowledgedProgress() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["CV_SHARING_HOST"], let url = URL(string: raw),
              let expected = env["CV_SHARING_PIN"], let code = env["CV_SHARING_CODE"] else {
            throw XCTSkip("Requires the isolated Mac sharing fixture")
        }
        let observed = try await PinnedSharingTransport.discoverCertificate(url)
        XCTAssertEqual(observed, expected)
        let probe = ServerClient(baseURL: url, code: code, fingerprint: expected)
        let pairing = try await probe.pair()
        let client = ServerClient(baseURL: url, code: "", token: pairing.token, fingerprint: expected)
        let library = try await client.library(dir: nil)
        let comic = try XCTUnwrap(library.comics.first)
        let pages = try await client.pages(comicId: comic.id)
        XCTAssertEqual(pages.count, 1)
        let image = try await client.imageData(at: client.pageURL(comicId: comic.id, index: 0, width: 400))
        XCTAssertFalse(image.isEmpty)
        let row = PendingReadingProgress(server: url.absoluteString, comicID: comic.id, index: 0, count: 1,
            readingSeconds: 31, visitedPages: 1, clientID: UUID().uuidString, sequence: 1)
        try await client.postProgress(comicId: comic.id, payload: row)
        let saved = try await client.pages(comicId: comic.id)
        XCTAssertEqual(saved.progress?.index, 0)
        XCTAssertEqual(saved.progress?.count, 1)
    }

    func testDroppedConnectionRestoresPendingPositionAndRetries() async throws {
        let suite = "ProgressSyncTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("127.0.0.1", forKey: "conn.host")
        let sender = ProgressSender()
        await sender.configure(fail: true)
        var connection: ServerConnection? = ServerConnection(defaults: defaults, progressRetryDelay: .milliseconds(20),
            sendProgress: { _, row in try await sender.send(row) })
        connection!.queueProgress(comicID: "issue", index: 8, count: 20, seconds: 31, visited: 4)
        connection!.retryPendingProgress()
        try await Task.sleep(for: .milliseconds(80))
        connection!.disconnect()
        connection = nil
        let restored = ServerConnection(defaults: defaults, progressRetryDelay: .milliseconds(20),
            sendProgress: { _, row in try await sender.send(row) })
        XCTAssertEqual(restored.resumeIndex(comicID: "issue", fallback: 0), 8)
        await sender.configure(fail: false)
        restored.retryPendingProgress()
        for _ in 0..<100 {
            let rows = try JSONDecoder().decode([String: PendingReadingProgress].self, from: XCTUnwrap(defaults.data(forKey: "progress.pending")))
            if rows.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pending = try JSONDecoder().decode([String: PendingReadingProgress].self, from: XCTUnwrap(defaults.data(forKey: "progress.pending")))
        XCTAssertTrue(pending.isEmpty)
        let sent = await sender.sent()
        XCTAssertGreaterThan(sent.count, 1)
        XCTAssertEqual(sent.last?.index, 8)
        restored.disconnect()
    }

    func testDelayedAcknowledgementCannotDiscardNewerPosition() async throws {
        let suite = "ProgressSyncTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("127.0.0.1", forKey: "conn.host")
        let sender = ProgressSender()
        await sender.configure(fail: false, delay: .milliseconds(100))
        let connection = ServerConnection(defaults: defaults, sendProgress: { _, row in try await sender.send(row) })
        connection.queueProgress(comicID: "issue", index: 3, count: 20, seconds: 10, visited: 3)
        connection.retryPendingProgress()
        try await Task.sleep(for: .milliseconds(30))
        connection.queueProgress(comicID: "issue", index: 11, count: 20, seconds: 31, visited: 6)
        for _ in 0..<100 {
            let rows = try JSONDecoder().decode([String: PendingReadingProgress].self, from: XCTUnwrap(defaults.data(forKey: "progress.pending")))
            if rows.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let sent = await sender.sent()
        XCTAssertEqual(sent.map(\.index), [3, 11])
        XCTAssertLessThan(try XCTUnwrap(sent.first?.sequence), try XCTUnwrap(sent.last?.sequence))
        connection.disconnect()
    }

    func testPendingPositionCannotBeSentToAnotherServer() async throws {
        let suite = "ProgressSyncTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("first.local", forKey: "conn.host")
        let sender = ProgressSender()
        let connection = ServerConnection(defaults: defaults, sendProgress: { _, row in try await sender.send(row) })
        connection.queueProgress(comicID: "issue", index: 8, count: 20, seconds: 31, visited: 4)
        connection.host = "second.local"
        connection.retryPendingProgress()
        try await Task.sleep(for: .milliseconds(50))
        let sent = await sender.sent()
        XCTAssertTrue(sent.isEmpty)
        connection.host = "first.local"
        XCTAssertEqual(connection.resumeIndex(comicID: "issue", fallback: 0), 8)
        connection.disconnect()
    }
}
