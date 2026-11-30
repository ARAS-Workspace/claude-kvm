import ClaudeKVMCore
import Foundation
import Security

/// The password source of the service: a generic password in the user's
/// Keychain, service `claude-kvm`, account = the profile's name.
struct KeychainPasswordSource: PasswordSource {
    static let service = "claude-kvm"

    func password(for name: String, profile: Profile) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let password = String(bytes: data, encoding: .utf8) else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            throw ProfileError.unreadable(path: "Keychain item \(Self.service)/\(name)", reason: reason)
        }
        return password
    }
}
