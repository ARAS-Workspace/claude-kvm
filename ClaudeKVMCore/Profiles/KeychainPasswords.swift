import Foundation
import Security

/// The passwords of the user's profiles, in the login keychain: one generic
/// password per profile, under the service `claude-kvm` and the profile's
/// name as its account. The keychain lets the program that stored an item read
/// it back without asking, and that program is known by its code signature: a
/// later version signed the same way reads it too, another program does not.
public struct KeychainPasswords: PasswordStore, Equatable {
    public static let defaultService = "claude-kvm"

    public let service: String

    public init(service: String = KeychainPasswords.defaultService) {
        self.service = service
    }

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    public func password(for name: String, profile: Profile) throws -> String? {
        var query = query(name)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.failure(status, reading: name) }
        guard let data = found as? Data, let password = String(data: data, encoding: .utf8), !password.isEmpty else {
            throw ProfileError.noPassword(name)
        }
        return password
    }

    /// Whether a password is stored. Asks for the item's attributes only, so
    /// the keychain never has to ask the user.
    public func hasPassword(for name: String) -> Bool {
        var query = query(name)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        // Anything but "not found" means an item is there, even when it cannot
        // be read now: a locked keychain must not look like no password.
        return SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound
    }

    public func set(_ password: String, for name: String) throws {
        guard Profile.isValidName(name) else { throw ProfileError.invalidName(name) }
        guard !password.isEmpty, !password.contains(where: \.isNewline) else {
            throw ProfileError.invalid(field: "password", reason: "one line and not empty")
        }
        // Deleted and added rather than updated: the new item is this
        // program's own, whatever stored the one before it.
        try remove(for: name)
        var item = query(name)
        item[kSecValueData] = Data(password.utf8)
        item[kSecAttrLabel] = "Claude KVM: \(name)"
        item[kSecAttrDescription] = "VNC password"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.failure(status, reading: name) }
    }

    public func remove(for name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status, reading: name) }
    }

    /// The keychain's refusal, in words someone can act on.
    static func failure(_ status: OSStatus, reading name: String) -> ProfileError {
        let reason: String
        switch status {
        case errSecInteractionNotAllowed:
            reason = "the keychain is locked or cannot ask here; unlock the login keychain"
        case errSecUserCanceled, errSecAuthFailed:
            reason = "access to the password was not allowed"
        case errSecNoDefaultKeychain, errSecNotAvailable:
            reason = "there is no login keychain to use"
        default:
            reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
        }
        return .keychain(profile: name, reason: reason)
    }
}
