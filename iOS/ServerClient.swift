import Foundation
import Security
import CryptoKit
import SwiftUI
import UIKit

/// Talks to the desktop comic server's HTTP API. After pairing, JSON requests use the session
/// token as a header; image URLs carry the same token as a query param for direct `AsyncImage` use.
struct ServerClient: Sendable {
    let baseURL: URL
    let code: String
    let token: String?
    let fingerprint: String

    enum ClientError: LocalizedError {
        case badResponse, unauthorized, rateLimited, source(String)
        var errorDescription: String? {
            switch self {
            case .badResponse: return "Your Mac couldn't load this comic. Try again."
            case .unauthorized: return "Reconnect to your Mac to continue."
            case .rateLimited: return "Too many connection attempts. Wait a minute, then try again."
            case .source(let message): return message
            }
        }
    }

    init(baseURL: URL, code: String, token: String? = nil, fingerprint: String = "") {
        self.baseURL = baseURL
        self.code = code
        self.token = token
        self.fingerprint = fingerprint
    }

    /// Exchange the human pairing code for an ephemeral session token.
    func pair() async throws -> PairingResponse {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = "/api/pair"
        guard let url = comps.url else { throw ClientError.badResponse }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let name = await MainActor.run { UIDevice.current.name }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": name])

        let (data, response) = try await PinnedSharingTransport.shared.data(for: req, baseURL: baseURL, fingerprint: fingerprint)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw ClientError.unauthorized }
            if http.statusCode == 429 { throw ClientError.rateLimited }
            guard (200...299).contains(http.statusCode) else {
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let message = object["error"] as? String {
                    throw ClientError.source(message)
                }
                throw ClientError.badResponse
            }
        }
        return try JSONDecoder().decode(PairingResponse.self, from: data)
    }

    // MARK: JSON

    func ping() async -> AppInfo? {
        try? await get(AppInfo.self, path: "/api/ping", authed: false)
    }

    func library(dir: String?) async throws -> LibraryLevel {
        var items: [URLQueryItem] = []
        if let dir { items.append(URLQueryItem(name: "dir", value: dir)) }
        return try await get(LibraryLevel.self, path: "/api/library", query: items)
    }

    func pages(comicId: String) async throws -> PagesInfo {
        try await get(PagesInfo.self, path: "/api/comic/\(comicId)/pages")
    }

    func collections() async throws -> [ServerCollection] {
        try await get(CollectionsResponse.self, path: "/api/collections").collections
    }

    func postProgress(comicId: String, payload: PendingReadingProgress) async throws {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw ClientError.badResponse }
        comps.path = "/api/comic/\(comicId)/progress"
        guard let url = comps.url else { throw ClientError.badResponse }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token ?? code, forHTTPHeaderField: "X-Comic-Auth")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await PinnedSharingTransport.shared.data(for: req, baseURL: baseURL, fingerprint: fingerprint)
        guard let http = response as? HTTPURLResponse else { throw ClientError.badResponse }
        if http.statusCode == 401 { throw ClientError.unauthorized }
            if http.statusCode == 429 { throw ClientError.rateLimited }
        guard (200...299).contains(http.statusCode),
              let ack = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              ack["ok"] as? Bool == true else { throw ClientError.badResponse }
    }

    // MARK: Image URLs (consumed by AsyncImage)

    func pageURL(comicId: String, index: Int, width: Int) -> URL {
        imageURL(path: "/api/comic/\(comicId)/page/\(index)", extra: [URLQueryItem(name: "w", value: String(width))])
    }

    func thumbURL(comicId: String) -> URL {
        imageURL(path: "/api/comic/\(comicId)/thumb")
    }

    private func imageURL(path: String, extra: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = path
        comps.queryItems = extra
        return comps.url!
    }

    func imageData(at url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        guard let token else { throw ClientError.unauthorized }
        request.setValue(token, forHTTPHeaderField: "X-Comic-Auth")
        let (data, response) = try await PinnedSharingTransport.shared.data(for: request, baseURL: baseURL, fingerprint: fingerprint)
        guard let http = response as? HTTPURLResponse else { throw ClientError.badResponse }
        if http.statusCode == 401 { throw ClientError.unauthorized }
            if http.statusCode == 429 { throw ClientError.rateLimited }
        guard (200...299).contains(http.statusCode), data.count <= 32 * 1024 * 1024 else { throw ClientError.badResponse }
        return data
    }

    // MARK: Core GET

    private func get<T: Decodable>(_ type: T.Type, path: String,
                                   query: [URLQueryItem] = [], authed: Bool = true) async throws -> T {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw ClientError.badResponse }
        var req = URLRequest(url: url)
        if authed { req.setValue(token ?? code, forHTTPHeaderField: "X-Comic-Auth") }
        let (data, response) = try await PinnedSharingTransport.shared.data(for: req, baseURL: baseURL, fingerprint: fingerprint)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw ClientError.unauthorized }
            if http.statusCode == 429 { throw ClientError.rateLimited }
            guard (200...299).contains(http.statusCode) else {
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let message = object["error"] as? String {
                    throw ClientError.source(message)
                }
                throw ClientError.badResponse
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}


struct PendingReadingProgress: Codable, Equatable, Sendable {
    let server: String
    let comicID: String
    let index: Int
    let count: Int
    let readingSeconds: Double
    let visitedPages: Int
    let clientID: String
    let sequence: Int64
    var key: String { server + "|" + comicID }
}

/// Credentials and certificate pins never enter UserDefaults or image URLs.
enum MobileSharingSecrets {
    static func read(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ComicViewer.MobileSharing", kSecAttrAccount as String: key,
            kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ value: String, key: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ComicViewer.MobileSharing", kSecAttrAccount as String: key]
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ServerClient.ClientError.unauthorized }
        } else if status != errSecSuccess { throw ServerClient.ClientError.unauthorized }
    }
}

final class PinnedSharingTransport: @unchecked Sendable {
    static let shared = PinnedSharingTransport()
    private let lock = NSLock()
    private var sessions: [String: URLSession] = [:]

    func data(for request: URLRequest, baseURL: URL, fingerprint: String) async throws -> (Data, URLResponse) {
        guard request.url?.scheme == "https", request.url?.host == baseURL.host,
              request.url?.port == baseURL.port, !fingerprint.isEmpty else { throw ServerClient.ClientError.unauthorized }
        let session = session(for: baseURL, fingerprint: fingerprint)
        return try await session.data(for: request)
    }
    private func session(for baseURL: URL, fingerprint: String) -> URLSession {
        lock.lock(); defer { lock.unlock() }
        let key = baseURL.absoluteString + "|" + fingerprint
        if let session = sessions[key] { return session }
        if sessions.count >= 4, let old = sessions.keys.first {
            sessions.removeValue(forKey: old)?.finishTasksAndInvalidate()
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config, delegate: SharingTrustDelegate(expected: fingerprint), delegateQueue: nil)
        sessions[key] = session
        return session
    }

    /// This request sends no pairing code or credential. The challenge is deliberately cancelled
    /// after collecting the public certificate for comparison with the Mac's Settings.
    static func discoverCertificate(_ baseURL: URL) async throws -> String {
        let delegate = SharingTrustDelegate(expected: nil)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/ping"))
        request.timeoutInterval = 10
        do { _ = try await session.data(for: request) } catch { }
        guard let fingerprint = delegate.observed else { throw ServerClient.ClientError.badResponse }
        return fingerprint
    }
}

private final class SharingTrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let expected: String?
    private let lock = NSLock()
    private var found: String?
    var observed: String? { lock.lock(); defer { lock.unlock() }; return found }
    init(expected: String?) { self.expected = expected }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02X", $0) }.joined()
        lock.lock(); found = fingerprint; lock.unlock()
        guard let expected, fingerprint == expected else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Images use the same pinned TLS session and authentication header as JSON requests.
struct SharingImage<Content: View>: View {
    let url: URL?
    @ViewBuilder var content: (AsyncImagePhase) -> Content
    @Environment(ServerConnection.self) private var connection
    @State private var phase: AsyncImagePhase = .empty

    var body: some View {
        let client = connection.client
        content(phase)
            .task(id: (url?.absoluteString ?? "") + "|" + (client?.token ?? "") + "|" + (client?.fingerprint ?? "")) {
                phase = .empty
                guard let url, let client else { return }
                do {
                    let data = try await client.imageData(at: url)
                    try Task.checkCancellation()
                    guard let image = UIImage(data: data) else { throw ServerClient.ClientError.badResponse }
                    phase = .success(Image(uiImage: image))
                } catch {
                    guard !Task.isCancelled else { return }
                    phase = .failure(error)
                }
            }
    }
}
