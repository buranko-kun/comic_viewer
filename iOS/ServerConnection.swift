import Foundation
import SwiftUI

/// The current connection to a desktop comic server: host, port, pairing code — persisted so the
/// app reconnects on launch. Owns the shared `ServerClient` used by the rest of the app.
@MainActor
@Observable
final class ServerConnection {
    var host: String { didSet { save(); invalidateConnection() } }
    var port: Int { didSet { save(); invalidateConnection() } }
    var code: String { didSet { save(); invalidateConnection() } }
    private var token: String { didSet { save() } }
    /// True once we've had a successful authenticated connection with the current settings.
    private(set) var isConnected = false
    private(set) var isConnecting = false
    private var pendingProgress: [String: PendingReadingProgress] = [:]
    private var progressTask: Task<Void, Never>?
    private let progressClientID: String
    private var progressSequence: Int64
    private var readingProgress: [String: Progress] = [:]
    private(set) var lastError: String?
    private(set) var progressSyncError: String?
    private(set) var certificateToVerify: String?
    private var certificateEndpoint: URL?
    private var currentFingerprint = ""
    private var progressGeneration = UUID()
    private let defaults: UserDefaults
    private let sendProgress: @Sendable (ServerClient, PendingReadingProgress) async throws -> Void
    private let progressRetryDelay: Duration

    private static let hostKey = "conn.host"
    private static let portKey = "conn.port"
    private static let codeKey = "conn.code"
    private static let tokenKey = "conn.token"

    init(defaults: UserDefaults = .standard,
         progressRetryDelay: Duration = .seconds(5),
         sendProgress: @escaping @Sendable (ServerClient, PendingReadingProgress) async throws -> Void = { client, row in
             try await client.postProgress(comicId: row.comicID, payload: row)
         }) {
        self.defaults = defaults
        self.sendProgress = sendProgress
        self.progressRetryDelay = progressRetryDelay
        let d = defaults
        progressClientID = d.string(forKey: "progress.clientID") ?? UUID().uuidString
        d.set(progressClientID, forKey: "progress.clientID")
        progressSequence = Int64(d.integer(forKey: "progress.sequence"))
        if let data = d.data(forKey: "progress.pending"),
           let rows = try? JSONDecoder().decode([String: PendingReadingProgress].self, from: data) {
            pendingProgress = rows
        }
        host = d.string(forKey: Self.hostKey) ?? ""
        port = d.integer(forKey: Self.portKey) == 0 ? 8080 : d.integer(forKey: Self.portKey)
        code = MobileSharingSecrets.read(Self.codeKey) ?? d.string(forKey: Self.codeKey) ?? ""
        token = MobileSharingSecrets.read(Self.tokenKey) ?? d.string(forKey: Self.tokenKey) ?? ""
        progressSequence = max(progressSequence, pendingProgress.values.filter { $0.clientID == progressClientID }.map(\.sequence).max() ?? 0)
    }

    private func save() {
        let d = defaults
        d.set(host, forKey: Self.hostKey)
        d.set(port, forKey: Self.portKey)
        do {
            try MobileSharingSecrets.write(code, key: Self.codeKey)
            if !currentFingerprint.isEmpty {
                try MobileSharingSecrets.write(token, key: "device|" + currentFingerprint)
                try MobileSharingSecrets.write("", key: Self.tokenKey)
            }
            d.removeObject(forKey: Self.codeKey)
            d.removeObject(forKey: Self.tokenKey)
        } catch { lastError = "Couldn't save sharing credentials in Keychain." }
    }

    private func invalidateConnection() {
        currentFingerprint = ""
        token = ""
        readingProgress = [:]
        progressGeneration = UUID()
        progressTask?.cancel(); progressTask = nil
        certificateToVerify = nil
        certificateEndpoint = nil
        isConnected = false
    }

    var baseURL: URL? {
        guard !host.isEmpty else { return nil }
        return URL(string: "https://\(host):\(port)")
    }

    var client: ServerClient? { baseURL.map { ServerClient(baseURL: $0, code: code, token: token.isEmpty ? nil : token, fingerprint: currentFingerprint) } }

    /// A long scrolling session can outlive a Mac restart. Renew an expired session once without
    /// dismissing the reader or changing its current page.
    func scrollingPageData(comicID: String, page: Int, width: Int) async throws -> Data {
        guard let activeClient = client else { throw ServerClient.ClientError.unauthorized }
        return try await activeClient.imageData(at: activeClient.pageURL(comicId: comicID, index: page, width: width))
    }

    func inspectCertificate() async {
        guard let baseURL else { return }
        do {
            certificateToVerify = try await PinnedSharingTransport.discoverCertificate(baseURL)
            certificateEndpoint = baseURL
        } catch { lastError = "Couldn't read this Mac's certificate." }
    }

    func confirmCertificate() async {
        guard let fingerprint = certificateToVerify, certificateEndpoint == baseURL, let baseURL else { return }
        do {
            try MobileSharingSecrets.write(fingerprint, key: "pin|" + baseURL.absoluteString)
            certificateToVerify = nil
            certificateEndpoint = nil
            await connect()
        } catch { lastError = "Couldn't save this Mac's certificate." }
    }


    /// Verify reachability, then authenticate. A saved session token is tried first; if the
    /// desktop restarted and discarded it, the code is exchanged for a fresh token automatically.
    func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        lastError = nil
        isConnected = false
        guard !host.isEmpty else { lastError = "Enter a server address."; return }
        guard !code.isEmpty || !token.isEmpty else { lastError = "Enter the pairing code."; return }
        guard let baseURL else { lastError = "Enter a server address."; return }

        guard let fingerprint = MobileSharingSecrets.read("pin|" + baseURL.absoluteString) else {
            do {
                certificateToVerify = try await PinnedSharingTransport.discoverCertificate(baseURL)
                certificateEndpoint = baseURL
                lastError = nil
            } catch { lastError = "Couldn't verify this Mac's certificate. Check its address and Sharing settings." }
            return
        }
        if currentFingerprint != fingerprint {
            if !currentFingerprint.isEmpty {
                currentFingerprint = ""
                token = ""
            }
            progressGeneration = UUID()
            progressTask?.cancel()
            progressTask = nil
        }
        currentFingerprint = fingerprint
        if let stored = MobileSharingSecrets.read("device|" + fingerprint), !stored.isEmpty { token = stored }
        migratePendingEndpoint()
        let probe = ServerClient(baseURL: baseURL, code: code, fingerprint: fingerprint)
        guard await probe.ping() != nil else {
            lastError = "Couldn't reach the server."
            return
        }

        if !token.isEmpty {
            let savedClient = ServerClient(baseURL: baseURL, code: code, token: token, fingerprint: fingerprint)
            do {
                _ = try await savedClient.library(dir: nil)
                save()
                isConnected = true
                retryPendingProgress()
                return
            } catch ServerClient.ClientError.unauthorized {
                token = ""
            } catch {
                // The server may have restarted or briefly failed. Re-pair below if possible.
            }
        }

        do {
            let response = try await probe.pair()
            token = response.token
            let authed = ServerClient(baseURL: baseURL, code: code, token: token, fingerprint: fingerprint)
            _ = try await authed.library(dir: nil)
            save()
            isConnected = true
            retryPendingProgress()
        } catch ServerClient.ClientError.unauthorized {
            token = ""
            lastError = "The pairing code is incorrect or expired. Get a new code in Sharing settings on your Mac."
        } catch {
            token = ""
            lastError = "Couldn't load the library."
        }
    }

    func rememberProgress(comicId: String, index: Int, count: Int) {
        guard count > 0 else { return }
        readingProgress[comicId] = Progress(index: ReadingPosition.clamped(index, count: count), count: count)
    }

    /// A deliberate refresh makes the Mac's latest state authoritative again.
    func acceptServerProgress(_ comics: [ComicSummary]) {
        var cached = readingProgress
        for comic in comics where pending(for: comic.id) == nil { cached[comic.id] = nil }
        readingProgress = cached
    }

    func withCurrentProgress(_ comic: ComicSummary) -> ComicSummary {
        let queued = pending(for: comic.id)
        guard let progress = queued.map({ Progress(index: $0.index, count: $0.count) }) ?? readingProgress[comic.id] else { return comic }
        return ComicSummary(id: comic.id, title: comic.title, isArchive: comic.isArchive,
                            pageCount: progress.count, progress: progress, opensCatalog: comic.opensCatalog)
    }

    private var serverIdentifier: String? {
        guard let url = baseURL else { return nil }
        return currentFingerprint.isEmpty ? url.absoluteString : "certificate:" + currentFingerprint
    }

    private func migratePendingEndpoint() {
        guard let endpoint = baseURL?.absoluteString, let identity = serverIdentifier, endpoint != identity else { return }
        for row in pendingProgress.values where row.server == endpoint {
            let migrated = PendingReadingProgress(server: identity, comicID: row.comicID, index: row.index,
                count: row.count, readingSeconds: row.readingSeconds, visitedPages: row.visitedPages,
                clientID: row.clientID, sequence: row.sequence)
            if (pendingProgress[migrated.key]?.sequence ?? 0) < row.sequence { pendingProgress[migrated.key] = migrated }
            pendingProgress[row.key] = nil
        }
        persistProgress()
    }

    private func pending(for comicID: String) -> PendingReadingProgress? {
        guard let server = serverIdentifier else { return nil }
        return pendingProgress[server + "|" + comicID]
    }

    func resumeIndex(comicID: String, fallback: Int) -> Int {
        pending(for: comicID)?.index ?? readingProgress[comicID]?.index ?? fallback
    }

    func queueProgress(comicID: String, index: Int, count: Int, seconds: Double, visited: Int) {
        guard let server = serverIdentifier, ReadingPosition.canSave(index: index, count: count, seconds: seconds) else { return }
        rememberProgress(comicId: comicID, index: index, count: count)
        progressSequence += 1
        let row = PendingReadingProgress(server: server, comicID: comicID, index: index, count: count,
            readingSeconds: seconds, visitedPages: visited, clientID: progressClientID, sequence: progressSequence)
        pendingProgress[row.key] = row
        defaults.set(progressSequence, forKey: "progress.sequence")
        persistProgress()
    }

    private func persistProgress() {
        if let data = try? JSONEncoder().encode(pendingProgress) {
            defaults.set(data, forKey: "progress.pending")
        }
    }

    /// Exactly one writer sends snapshots serially. Acknowledgements remove only the version
    /// actually sent, so edits made during a slow request stay pending.
    func retryPendingProgress() {
        guard progressTask == nil, client != nil else { return }
        guard let server = serverIdentifier else { return }
        guard pendingProgress.values.contains(where: { $0.server == server }) else { return }
        let generation = UUID()
        progressGeneration = generation
        // Never retain the connection over a network request or retry delay.
        let send = sendProgress
        let delay = progressRetryDelay
        progressTask = Task { [weak self] in
            defer { if self?.progressGeneration == generation { self?.progressTask = nil } }
            while !Task.isCancelled, self?.progressGeneration == generation,
                  self?.serverIdentifier == server {
                guard let row = self?.pendingProgress.values.filter({ $0.server == server }).min(by: { $0.sequence < $1.sequence }),
                      let client = self?.client else { return }
                do {
                    try await send(client, row)
                    guard !Task.isCancelled, let self, self.progressGeneration == generation,
                          self.serverIdentifier == server else { return }
                    if self.pendingProgress[row.key]?.sequence == row.sequence {
                        self.pendingProgress[row.key] = nil
                        self.persistProgress()
                    }
                    self.progressSyncError = nil
                } catch ServerClient.ClientError.unauthorized {
                    guard !Task.isCancelled, self?.progressGeneration == generation else { return }
                    self?.progressSyncError = "Reconnect to sync progress"
                    return
                } catch {
                    guard !Task.isCancelled, self?.progressGeneration == generation else { return }
                    self?.progressSyncError = "Progress waiting to sync"
                    do { try await Task.sleep(for: delay) } catch { return }
                }
            }
        }
    }

    func disconnect() {
        isConnected = false
        progressGeneration = UUID()
        progressTask?.cancel()
        progressTask = nil
    }
}
