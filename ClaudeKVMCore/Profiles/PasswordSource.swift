import Foundation

/// Where the password of a profile comes from. The service reads the
/// Keychain; the foreground test mode reads the file its profile names.
public protocol PasswordSource: Sendable {
    /// Nil when the profile has no password (a server without authentication).
    func password(for name: String, profile: Profile) throws -> String?
}

/// The password source of the foreground test mode: the first line of
/// `password_file`, which must be readable by its owner only.
public struct FilePasswordSource: PasswordSource {
    public init() {}

    public func password(for name: String, profile: Profile) throws -> String? {
        guard let path = profile.passwordFile else { return nil }
        let attributes: [FileAttributeKey: Any]
        let contents: String
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
            contents = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw ProfileError.unreadable(path: path, reason: error.localizedDescription)
        }
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        guard mode & 0o077 == 0 else {
            throw ProfileError.unreadable(path: path, reason: "readable by others; set its mode to 600")
        }
        let firstLine = contents.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
        guard let password = firstLine, !password.isEmpty else { throw ProfileError.noPassword(name) }
        return String(password)
    }
}
