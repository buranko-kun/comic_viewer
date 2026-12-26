import Foundation
import SwiftUI
import Swifter
import Security
import Network
import CryptoKit

/// Both protocols use the same live catalog and the same rules for resolving a book.
@MainActor
final class SharingLibrary {
    let library: @MainActor () -> LibraryModel
    let collections: @MainActor () -> [Collection]
    let flush: @MainActor (String) -> Void
    let online: OnlineServerLibrary

    init(library: @escaping @MainActor () -> LibraryModel,
         collections: @escaping @MainActor () -> [Collection],
         flush: @escaping @MainActor (String) -> Void) {
        self.library = library
        self.collections = collections
        self.flush = flush
        online = OnlineServerLibrary(collections: collections)
    }

    func comic(at path: String) -> Comic? {
        library().comics.first { $0.url.path == path }
    }
}

/// An opt-in LAN HTTP server that shares the local library with other devices (phase 1 of an
/// iPhone companion). Reuses the app's data + image pipeline; access is gated by a pairing code
/// and the service is advertised over Bonjour so clients can discover it. Toggle from Settings.
@MainActor
@Observable
final class ComicServer {
    static let shared = ComicServer()

    nonisolated static let appName = "Comic Viewer"
    nonisolated static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    private(set) var isRunning = false
    private(set) var port = 0
    private(set) var isStarting = false
    private(set) var lastError: String?
    private(set) var certificateFingerprint = ""
    private var tlsProxy: SharingTLSProxy?
    private var startGeneration = UUID()
    private let secrets: SharingSecrets
    private let listeningPort: UInt16
    private var pairingExpiresAt = Date().addingTimeInterval(300)
    private var opdsCredential = ""
    private var certificateData: Data?
    private(set) var addresses: [String] = []     // LAN IPv4 addresses, for display
    private(set) var pairingCode: String

    /// Session credentials issued after pairing. Storage is thread-safe because HTTP middleware
    /// executes off the main actor.
    private let authStore: ComicServerAuth
    private let pairingAttempts = PairingAttemptLimiter()
    private var server: HttpServer?
    private var net: NetService?

    private static let enabledKey = "ComicServer.enabled"
    private static let codeKey = "ComicServer.code"

    private let sharing: SharingLibrary

    init(secrets: SharingSecrets = .shared, listeningPort: UInt16 = 8080, sharing: SharingLibrary? = nil) {
        self.sharing = sharing ?? AppDependencies.sharingLibrary()
        self.secrets = secrets
        self.listeningPort = listeningPort
        authStore = ComicServerAuth(secrets: secrets)
        pairingCode = Self.makePairingCode()
        // Codes are transient. Previously saved codes stop authorizing requests.
        UserDefaults.standard.removeObject(forKey: Self.codeKey)
    }

    var pairedDevices: [ComicServerAuth.Device] { _ = deviceRevision; return authStore.devices }
    private var deviceRevision = 0
    func revokeDevice(_ id: String) {
        do { try authStore.revoke(id); deviceRevision += 1 }
        catch { lastError = error.localizedDescription }
    }

    /// Exchange the human pairing code for a random session token.
    func issueSessionToken(for code: String, name: String = "Device", now: Date = Date()) -> String? {
        guard now < pairingExpiresAt, code == pairingCode else { return nil }
        do {
            let token = try authStore.issueToken(name: String(name.prefix(80)))
            deviceRevision += 1
            return token
        } catch { lastError = error.localizedDescription; return nil }
    }

    func newPairingCode() {
        let previous = pairingCode
        repeat { pairingCode = Self.makePairingCode() } while pairingCode == previous
        pairingExpiresAt = Date().addingTimeInterval(300)
    }

    /// Generate a new pairing code and invalidate all currently paired devices.
    func regeneratePairingCode() {
        newPairingCode()
        do { try authStore.invalidateAll(); deviceRevision += 1 }
        catch { lastError = error.localizedDescription }
        if isRunning {
            stop()
            start()
        }
    }

    private static func makePairingCode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    /// Whether sharing is on. Setting it persists the choice and starts/stops the server. (The
    /// lifecycle `stop()` on quit does not change this, so sharing resumes next launch.)
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if newValue { start() } else { stop() }
        }
    }

    /// Called at launch to resume the server if the user left it on.
    func startIfEnabled() { if UserDefaults.standard.bool(forKey: Self.enabledKey) { start() } }

    /// The primary connection URL for display (first LAN address).
    var primaryURL: String? { addresses.first.map { "https://\($0):\(port)" } }

    func start() {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        if Date() >= pairingExpiresAt { newPairingCode() }
        lastError = nil
        let generation = UUID()
        startGeneration = generation
        Task {
            do {
                try authStore.load()
                if let saved = try secrets.read("opds") { opdsCredential = String(decoding: saved, as: UTF8.self) }
                else {
                    opdsCredential = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                    try secrets.write(Data(opdsCredential.utf8), key: "opds")
                }
                let secrets = self.secrets
                let addresses = Self.localIPv4Addresses()
                let identity = try await Task.detached { try SharingTLSProxy.identity(secrets: secrets, addresses: addresses) }.value
                guard startGeneration == generation, isStarting else { return }
                try startHTTP(identity: identity, generation: generation)
            } catch {
                guard startGeneration == generation else { return }
                stop()
                lastError = error.localizedDescription
            }
        }
    }

    private func startHTTP(identity: (SecIdentity, String), generation: UUID) throws {
        let s = HttpServer()
        let code = opdsCredential
        let authStore = self.authStore
        let pairingAttempts = self.pairingAttempts

        // The companion uses persistent device credentials over pinned TLS.
        // OPDS has a separate credential limited to its read-only routes.
        s.middleware.append { req in
            let p = req.path
            if p == "/api/pair" {
                guard pairingAttempts.allow() else {
                    return .raw(429, "Too Many Requests", ["Retry-After": "60", "Content-Length": "0"], nil)
                }
                return nil
            }
            if p == "/api/ping" { return nil }
            if !p.hasPrefix("/api") && !p.hasPrefix("/opds") { return nil }
            let header = req.headers["x-comic-auth"]
            let query = req.queryParams.first { $0.0 == "code" }?.1
            let basic = Self.basicAuthPassword(req.headers["authorization"])
            let isOPDS = p == "/opds" || p.hasPrefix("/opds/")
            let ok = isOPDS ? (query == code || basic == code)
                : authStore.contains(header)
            if ok { return nil }
            guard pairingAttempts.allow() else {
                return .raw(429, "Too Many Requests", ["Retry-After": "60", "Content-Length": "0"], nil)
            }
            return .raw(401, "Unauthorized",
                        ["WWW-Authenticate": "Basic realm=\"Comic Viewer\"", "Content-Length": "0"], nil)
        }
        ComicServerAPI.register(on: s, sharing: sharing) { [weak self] code, name in self?.issueSessionToken(for: code, name: name) }
        OPDSServer.register(on: s, code: code, sharing: sharing)

        s.listenAddressIPv4 = "127.0.0.1"
        try s.start(0, forceIPv4: true)
        let backend = try s.port()
        server = s
        try startProxy(identity: identity, backend: UInt16(backend), candidate: listeningPort, generation: generation)
    }

    private func startProxy(identity: (SecIdentity, String), backend: UInt16, candidate: UInt16, generation: UUID) throws {
        let proxy = try SharingTLSProxy(identity: identity.0, backendPort: backend, port: candidate, fingerprint: identity.1)
        tlsProxy = proxy
        certificateFingerprint = identity.1
        var certificate: SecCertificate?
        if SecIdentityCopyCertificate(identity.0, &certificate) == errSecSuccess, let certificate {
            certificateData = SecCertificateCopyData(certificate) as Data
        }
        proxy.start(ready: { [weak self] port in
            Task { @MainActor in
                guard let self, self.startGeneration == generation else { return }
                self.port = Int(port)
                self.addresses = Self.localIPv4Addresses()
                self.isRunning = true
                self.isStarting = false
                self.publishBonjour(port: Int(port))
                if !NotionTracker.isTestHost {
                    let library = self.sharing.library()
                    if !library.hasScanned && !library.isScanning { library.rescan() }
                }
            }
        }, failed: { [weak self] error in
            Task { @MainActor in
                guard let self, self.startGeneration == generation else { return }
                self.tlsProxy?.stop()
                if candidate >= 8080 && candidate < 8090, case .posix(.EADDRINUSE) = error {
                    do {
                        try self.startProxy(identity: identity, backend: backend, candidate: candidate + 1, generation: generation)
                        return
                    } catch { self.lastError = error.localizedDescription }
                }
                self.stop()
                self.lastError = error.localizedDescription
            }
        })
    }

    func exportCertificate() {
        guard let certificateData else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ComicViewer-Sharing.cer"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try certificateData.write(to: url, options: .atomic) }
        catch { lastError = error.localizedDescription }
    }

    var opdsPassword: String { opdsCredential }

    func stop() {
        startGeneration = UUID()
        isStarting = false
        tlsProxy?.stop(); tlsProxy = nil
        server?.stop(); server = nil
        net?.stop(); net = nil
        sharing.online.clear()
        PageIndex.shared.clear()
        CBZBuilder.shared.clear()
        isRunning = false
        addresses = []
        port = 0
    }

    /// The password from an HTTP `Authorization: Basic <base64(user:pass)>` header, else nil.
    nonisolated static func basicAuthPassword(_ header: String?) -> String? {
        guard let header, header.lowercased().hasPrefix("basic ") else { return nil }
        let b64 = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard let data = Data(base64Encoded: b64), let creds = String(data: data, encoding: .utf8),
              let colon = creds.firstIndex(of: ":") else { return nil }
        return String(creds[creds.index(after: colon)...])
    }

    // MARK: - Bonjour

    private func publishBonjour(port: Int) {
        let name = Host.current().localizedName ?? Self.appName
        let ns = NetService(domain: "local.", type: "_comicviewer._tcp.", name: name, port: Int32(port))
        ns.publish()
        net = ns
    }

    // MARK: - Network interfaces

    /// The Mac's non-loopback IPv4 addresses on Wi-Fi/Ethernet (`enX`), for the connection URL.
    static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                  (flags & IFF_LOOPBACK) == 0,
                  ptr.pointee.ifa_addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ptr.pointee.ifa_addr, socklen_t(ptr.pointee.ifa_addr.pointee.sa_len),
                           &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result
    }

    /// Thread-safe in-memory session tokens. Tokens are intentionally ephemeral: stopping the LAN
/// server, regenerating the pairing code, or quitting the app invalidates every paired device.
final class ComicServerAuth {
    struct Device: Codable, Identifiable {
        let id: String
        let token: String
        let pairedAt: Date
        var name: String? = nil
    }
    private let lock = NSLock()
    private let secrets: SharingSecrets
    private var rows: [Device] = []
    private var loaded = false
    init(secrets: SharingSecrets) { self.secrets = secrets }
    var devices: [Device] { lock.lock(); defer { lock.unlock() }; return rows }
    func load() throws {
        lock.lock(); defer { lock.unlock() }
        if loaded { return }
        if let data = try secrets.read("devices") { rows = try JSONDecoder().decode([Device].self, from: data) }
        loaded = true
    }
    func issueToken(name: String = "Device") throws -> String {
        try load()
        lock.lock(); defer { lock.unlock() }
        guard rows.count < 32 else { throw SharingFailure.keychain(errSecQuotaExceeded) }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let next = rows + [Device(id: UUID().uuidString, token: token, pairedAt: Date(), name: name)]
        try secrets.write(JSONEncoder().encode(next), key: "devices")
        rows = next
        return token
    }
    func contains(_ token: String?) -> Bool {
        guard let token else { return false }
        lock.lock(); defer { lock.unlock() }
        return rows.contains { $0.token == token }
    }
    func revoke(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        let next = rows.filter { $0.id != id }
        try secrets.write(JSONEncoder().encode(next), key: "devices")
        rows = next
    }
    func invalidateAll() throws {
        try load()
        lock.lock(); defer { lock.unlock() }
        try secrets.write(JSONEncoder().encode([Device]()), key: "devices")
        rows = []
    }
}

}


/// Global rolling window also bounds attempts distributed across multiple client addresses.
/// Monotonic time prevents clock adjustments from shortening the window.
final class PairingAttemptLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [TimeInterval] = []

    func allow(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        attempts.removeAll { now - $0 >= 60 }
        guard attempts.count < 10 else { return false }
        attempts.append(now)
        return true
    }
}

/// Sharing secrets use a separate Keychain service from metadata integrations.
final class SharingSecrets: @unchecked Sendable {
    static let shared = SharingSecrets()
    private let lock = NSLock()
    private var memory: [String: Data]?
    init(persistent: Bool = true) { memory = persistent ? nil : [:] }
    func read(_ key: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        if let memory { return memory[key] }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ComicViewer.Sharing.v1",
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: NotionKeychainVault.authenticationContext(allowPrompt: false)
        ]
        var result: CFTypeRef?
        let status = try NotionKeychainVault.withInteractionPolicy(allowPrompt: false) { SecItemCopyMatching(query as CFDictionary, &result) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SharingFailure.keychain(status) }
        return data
    }
    func write(_ data: Data, key: String) throws {
        lock.lock(); defer { lock.unlock() }
        if memory != nil { memory![key] = data; return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ComicViewer.Sharing.v1", kSecAttrAccount as String: key
        ]
        let status = try NotionKeychainVault.withInteractionPolicy(allowPrompt: false) { SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary) }
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = try NotionKeychainVault.withInteractionPolicy(allowPrompt: false) { SecItemAdd(item as CFDictionary, nil) }
            guard added == errSecSuccess else { throw SharingFailure.keychain(added) }
        } else if status != errSecSuccess { throw SharingFailure.keychain(status) }
    }
}

enum SharingFailure: LocalizedError {
    case keychain(OSStatus), certificate, listener
    var errorDescription: String? {
        switch self {
        case .keychain: return "Sharing couldn't access its Keychain credentials. Unlock your login Keychain and retry."
        case .certificate: return "Sharing couldn't prepare its TLS certificate."
        case .listener: return "Sharing couldn't open a listening port."
        }
    }
}

/// TLS terminates at Network.framework. The existing HTTP handlers listen only on loopback.
/// Reads wait for each forwarded write, bounding buffered data per connection.
final class SharingTLSProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ComicViewer.sharing-tls")
    private let listener: NWListener
    private final class PipePair {
        let incoming: NWConnection
        let backend: NWConnection
        var finished = 0
        var lastActivity = ProcessInfo.processInfo.systemUptime
        init(_ incoming: NWConnection, _ backend: NWConnection) { self.incoming = incoming; self.backend = backend }
    }
    private var connections: [UUID: PipePair] = [:]
    private let backendPort: UInt16
    let fingerprint: String

    init(identity: SecIdentity, backendPort: UInt16, port: UInt16, fingerprint: String) throws {
        self.backendPort = backendPort
        self.fingerprint = fingerprint
        let tls = NWProtocolTLS.Options()
        guard let identity = sec_identity_create(identity) else { throw SharingFailure.certificate }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        listener = try NWListener(using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()), on: NWEndpoint.Port(rawValue: port)!)
    }
    func start(ready: @escaping @Sendable (UInt16) -> Void, failed: @escaping @Sendable (NWError) -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let port = self?.listener.port?.rawValue { ready(port) }
            case .failed(let error): failed(error)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] incoming in self?.accept(incoming) }
        listener.start(queue: queue)
    }
    private func accept(_ incoming: NWConnection) {
        guard connections.count < 64 else { incoming.cancel(); return }
        let id = UUID()
        let backend = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: backendPort)!, using: .tcp)
        connections[id] = PipePair(incoming, backend)
        let state: (NWConnection.State) -> Void = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close(id)
            default: break
            }
        }
        incoming.stateUpdateHandler = state
        backend.stateUpdateHandler = state
        incoming.start(queue: queue)
        backend.start(queue: queue)
        forward(incoming, to: backend, id: id)
        forward(backend, to: incoming, id: id)
        expireIdle(id)
    }
    private func forward(_ source: NWConnection, to destination: NWConnection, id: UUID) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, let pair = self.connections[id] else { return }
            pair.lastActivity = ProcessInfo.processInfo.systemUptime
            guard error == nil else { self.close(id); return }
            destination.send(content: data, contentContext: complete ? .finalMessage : .defaultMessage,
                             isComplete: true, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil { self.close(id) }
                else if !complete { self.forward(source, to: destination, id: id) }
                else if let pair = self.connections[id] {
                    pair.finished += 1
                    if source === pair.backend || pair.finished == 2 { self.close(id) }
                }
            })
        }
    }
    private func expireIdle(_ id: UUID) {
        queue.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, let pair = self.connections[id] else { return }
            if ProcessInfo.processInfo.systemUptime - pair.lastActivity >= 60 { self.close(id) }
            else { self.expireIdle(id) }
        }
    }
    private func close(_ id: UUID) {
        guard let pair = connections.removeValue(forKey: id) else { return }
        pair.incoming.stateUpdateHandler = nil
        pair.backend.stateUpdateHandler = nil
        pair.incoming.cancel(); pair.backend.cancel()
    }
    func stop() {
        listener.cancel()
        queue.async { [self] in for id in Array(connections.keys) { close(id) } }
    }

    static func identity(secrets: SharingSecrets, addresses: [String] = []) throws -> (SecIdentity, String) {
        let payload: Data
        if let saved = try secrets.read("tls-identity.v2") { payload = saved }
        else {
            let dir = try TemporaryWorkStore.shared.makeURL(directory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let key = dir.appendingPathComponent("key.pem")
            let cert = dir.appendingPathComponent("cert.pem")
            let p12 = dir.appendingPathComponent("identity.p12")
            let config = dir.appendingPathComponent("openssl.cnf")
            let hostname = ProcessInfo.processInfo.hostName
            var names = ["DNS:localhost", "IP:127.0.0.1"]
            if !hostname.isEmpty, hostname.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) {
                names.append("DNS:" + hostname)
            }
            names += addresses.filter { $0.allSatisfy { $0.isNumber || $0 == "." } }.map { "IP:" + $0 }
            let settings = "[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=Comic Viewer Local Sharing\n[v3]\nsubjectAltName=" + names.joined(separator: ",") + "\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n"
            try Data(settings.utf8).write(to: config, options: .atomic)
            func run(_ arguments: [String]) throws {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
                p.arguments = arguments
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw SharingFailure.certificate }
            }
            try run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key.path,
                     "-out", cert.path, "-days", "3650", "-config", config.path, "-extensions", "v3"])
            try run(["pkcs12", "-export", "-inkey", key.path, "-in", cert.path, "-out", p12.path, "-passout", "pass:ComicViewer.LocalTLS"])
            payload = try Data(contentsOf: p12)
            try secrets.write(payload, key: "tls-identity.v2")
        }
        var options: [String: Any] = [kSecImportExportPassphrase as String: "ComicViewer.LocalTLS"]
        if #available(macOS 15, *) { options[kSecImportToMemoryOnly as String] = true }
        var imported: CFArray?
        guard SecPKCS12Import(payload as CFData, options as CFDictionary, &imported) == errSecSuccess,
              let rows = imported as? [[String: Any]],
              let item = rows.first?[kSecImportItemIdentity as String] else { throw SharingFailure.certificate }
        let identity = item as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { throw SharingFailure.certificate }
        let bytes = SecCertificateCopyData(certificate) as Data
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02X", $0) }.joined()
        return (identity, fingerprint)
    }
}
