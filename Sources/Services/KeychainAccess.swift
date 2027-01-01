import Foundation
import Security
import LocalAuthentication

/// Every credential store must share the lock around the process-wide interaction setting.
enum KeychainAccess {
    struct AccessFailure: Error { let status: OSStatus }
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
}
