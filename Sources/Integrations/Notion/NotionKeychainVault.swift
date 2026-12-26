import Foundation
import Security
import LocalAuthentication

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

    static func authenticationContext(allowPrompt: Bool) -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = !allowPrompt
        return context
    }

    /// LAContext handles the data-protection backend. The existing saved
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
        query[kSecUseAuthenticationContext as String] = Self.authenticationContext(allowPrompt: allowPrompt)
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
