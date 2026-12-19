import XCTest
import CryptoKit
import Security

@testable import ComicViewer

@MainActor
final class ServerAuthenticationTests: XCTestCase {
    func testSharingLibrariesUseIndependentCatalogs() {
        let first = LibraryModel(rootFolders: [])
        let second = LibraryModel(rootFolders: [])
        let a = SharingLibrary(library: { first }, collections: { [] }, flush: { _ in })
        let b = SharingLibrary(library: { second }, collections: { [] }, flush: { _ in })
        XCTAssertTrue(a.library() === first)
        XCTAssertTrue(b.library() === second)
        XCTAssertFalse(a.online === b.online)
    }

    func testCodeExpiresAndDeviceCredentialsPersistAndRevoke() throws {
        let secrets = SharingSecrets(persistent: false)
        let server = ComicServer(secrets: secrets)
        let token = try XCTUnwrap(server.issueSessionToken(for: server.pairingCode))
        XCTAssertNil(server.issueSessionToken(for: server.pairingCode, now: Date().addingTimeInterval(301)))
        let restored = ComicServer(secrets: secrets)
        _ = try XCTUnwrap(restored.issueSessionToken(for: restored.pairingCode))
        XCTAssertTrue(restored.pairedDevices.contains { $0.token == token })
        let id = try XCTUnwrap(restored.pairedDevices.first { $0.token == token }?.id)
        restored.revokeDevice(id)
        XCTAssertFalse(restored.pairedDevices.contains { $0.id == id })
    }

    func testProgressCommitRejectsLateRequestsAndPreservesAnnotations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = "/fixture/book", client = UUID().uuidString
        let file = directory.appendingPathComponent(CentralStore.sha256(key) + ".json")
        let original = ComicState(chapters: ["chapter.jpg"], chapterNames: ["chapter.jpg": "Chapter"], customCover: "art.jpg")
        try JSONEncoder().encode(original).write(to: file)
        XCTAssertTrue(try ServerProgress.commit(key: key, index: 14, count: 20, lastPage: "14.jpg",
            seconds: 31, visited: 4, clientID: client, sequence: 2, directory: directory))
        XCTAssertFalse(try ServerProgress.commit(key: key, index: 3, count: 20, lastPage: "3.jpg",
            seconds: 31, visited: 4, clientID: client, sequence: 1, directory: directory))
        let saved = try JSONDecoder().decode(ComicState.self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.lastIndex, 14)
        XCTAssertEqual(saved.chapters, original.chapters)
        XCTAssertEqual(saved.customCover, original.customCover)
        XCTAssertEqual(saved.readingQualified, true)
        XCTAssertNotNil(saved.lastReadAt)
        XCTAssertEqual(saved.progressVersions?[client], 2)
        let blocked = directory.appendingPathComponent("not-a-directory")
        try Data().write(to: blocked)
        XCTAssertThrowsError(try ServerProgress.commit(key: key, index: 1, count: 20, lastPage: "1.jpg",
            seconds: 31, visited: 4, clientID: client, sequence: 3, directory: blocked))
    }

    func testPairingAttemptsAreBoundedAndExpire() {
        let limiter = PairingAttemptLimiter()
        for _ in 0..<10 { XCTAssertTrue(limiter.allow(now: 100)) }
        XCTAssertFalse(limiter.allow(now: 159))
        XCTAssertTrue(limiter.allow(now: 160))
    }

    func testPairingCodeIssuesUniqueSessionToken() {
        let server = ComicServer(secrets: SharingSecrets(persistent: false))
        let wrong = server.issueSessionToken(for: server.pairingCode == "000000" ? "000001" : "000000")
        XCTAssertNil(wrong)

        let first = server.issueSessionToken(for: server.pairingCode)
        let second = server.issueSessionToken(for: server.pairingCode)

        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
    }

    func testRegeneratePairingCodeInvalidatesPreviousTokens() {
        let server = ComicServer(secrets: SharingSecrets(persistent: false))
        let oldCode = server.pairingCode
        let token = server.issueSessionToken(for: oldCode)
        defer { UserDefaults.standard.set(oldCode, forKey: "ComicServer.code") }

        XCTAssertNotNil(token)
        server.regeneratePairingCode()

        XCTAssertNotEqual(server.pairingCode, oldCode)
        XCTAssertNil(server.issueSessionToken(for: oldCode))
    }

    func testBasicAuthPasswordParsingRemainsSupported() {
        let credentials = Data("ComicViewer:123456".utf8).base64EncodedString()
        XCTAssertEqual(
            ComicServer.basicAuthPassword("Basic \(credentials)"),
            "123456"
        )
        XCTAssertNil(ComicServer.basicAuthPassword("Bearer 123456"))
    }
}

private final class TestSharingTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    let fingerprint: String
    init(_ fingerprint: String) { self.fingerprint = fingerprint }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let trust = challenge.protectionSpace.serverTrust,
              let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let actual = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02X", $0) }.joined()
        if actual == fingerprint { completionHandler(.useCredential, URLCredential(trust: trust)) }
        else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
}

extension ServerAuthenticationTests {
    func testLiveTLSRejectsWrongPinAndEnforcesRevocation() async throws {
        let secrets = SharingSecrets(persistent: false)
        let server = ComicServer(secrets: secrets, listeningPort: 0)
        server.start()
        defer { server.stop() }
        // Key generation and listener startup can take longer on hosted runners.
        let deadline = ContinuousClock.now + .seconds(60)
        while !server.isRunning && server.lastError == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard server.isRunning, server.port > 0 else {
            return XCTFail(server.lastError ?? "TLS server did not bind a port within 60 seconds")
        }
        XCTAssertNil(server.lastError)
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:\(server.port)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: TestSharingTrust(server.certificateFingerprint), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (pingData, ping) = try await session.data(from: base.appendingPathComponent("api/ping"))
        XCTAssertEqual((ping as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNoThrow(try JSONDecoder().decode(AppInfo.self, from: pingData))
        var pair = URLRequest(url: base.appendingPathComponent("api/pair"))
        pair.httpMethod = "POST"
        pair.httpBody = try JSONSerialization.data(withJSONObject: ["code": server.pairingCode, "deviceName": "Test phone"])
        let (data, response) = try await session.data(for: pair)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let pairing = try JSONDecoder().decode(PairingResponse.self, from: data)
        let token = pairing.token
        var protected = URLRequest(url: base.appendingPathComponent("api/collections"))
        protected.setValue(token, forHTTPHeaderField: "X-Comic-Auth")
        let (collectionData, accepted) = try await session.data(for: protected)
        XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNoThrow(try JSONDecoder().decode(CollectionsResponse.self, from: collectionData))
        var libraryRequest = URLRequest(url: base.appendingPathComponent("api/library"))
        libraryRequest.setValue(token, forHTTPHeaderField: "X-Comic-Auth")
        let (libraryData, libraryResponse) = try await session.data(for: libraryRequest)
        XCTAssertEqual((libraryResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNoThrow(try JSONDecoder().decode(LibraryLevel.self, from: libraryData))
        var opds = URLRequest(url: base.appendingPathComponent("opds"))
        opds.setValue("Basic " + Data(("reader:" + server.opdsPassword).utf8).base64EncodedString(),
                      forHTTPHeaderField: "Authorization")
        let (feed, opdsResponse) = try await session.data(for: opds)
        XCTAssertEqual((opdsResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: feed, as: UTF8.self).contains("<feed"))
        var forbidden = URLRequest(url: base.appendingPathComponent("api/collections"))
        forbidden.setValue("Basic " + Data(("reader:" + server.opdsPassword).utf8).base64EncodedString(),
                           forHTTPHeaderField: "Authorization")
        let (_, readOnly) = try await session.data(for: forbidden)
        XCTAssertEqual((readOnly as? HTTPURLResponse)?.statusCode, 401)
        let before = server.certificateFingerprint
        server.stop()
        server.start()
        for _ in 0..<500 {
            if server.isRunning || server.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(server.certificateFingerprint, before)
        protected.url = URL(string: "https://127.0.0.1:\(server.port)/api/collections")
        let (_, afterRestart) = try await session.data(for: protected)
        XCTAssertEqual((afterRestart as? HTTPURLResponse)?.statusCode, 200)
        let device = try XCTUnwrap(server.pairedDevices.first)
        server.revokeDevice(device.id)
        let (_, denied) = try await session.data(for: protected)
        XCTAssertEqual((denied as? HTTPURLResponse)?.statusCode, 401)
        let wrong = URLSession(configuration: .ephemeral, delegate: TestSharingTrust("wrong"), delegateQueue: nil)
        defer { wrong.invalidateAndCancel() }
        do {
            _ = try await wrong.data(from: URL(string: "https://127.0.0.1:\(server.port)/api/ping")!)
            XCTFail("Certificate mismatch must fail before HTTP authentication")
        } catch { }
    }
}
