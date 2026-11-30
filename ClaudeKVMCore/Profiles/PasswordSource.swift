import Foundation

/// Where the password of a profile comes from.
public protocol PasswordSource: Sendable {
    /// Nil when the profile has no password (a server without authentication).
    func password(for name: String, profile: Profile) throws -> String?
}

/// A place passwords are kept in: read, and also stored and forgotten.
public protocol PasswordStore: PasswordSource {
    func hasPassword(for name: String) -> Bool
    /// Stores `password` for the profile `name`, replacing the one it had.
    func set(_ password: String, for name: String) throws
    /// Forgets the password of `name`; nothing happens when it had none.
    func remove(for name: String) throws
}

/// A password kept in a file: its first line, and only if nobody but the
/// owner can read the file.
public struct FilePasswordSource: PasswordSource {
    public init() {}

    public func password(for name: String, profile: Profile) throws -> String? {
        guard let path = profile.passwordFile else { return nil }
        return try Self.read(path, name: name)
    }

    static func read(_ path: String, name: String) throws -> String {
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

/// The passwords of the foreground test mode: one file per profile, named
/// after it, in a directory beside the profiles file the mode was given.
/// Files have mode 0600, the directory 0700. The user's own profiles keep
/// their passwords in the keychain instead; see `KeychainPasswords`.
public struct PasswordDirectory: PasswordStore, Equatable {
    public let directory: URL
    /// True only in the foreground test mode, where a profile may name a
    /// `password_file` of its own instead.
    public let allowsPasswordFile: Bool

    public init(directory: URL, allowsPasswordFile: Bool = false) {
        self.directory = directory
        self.allowsPasswordFile = allowsPasswordFile
    }

    /// The password directory that belongs to a profiles file.
    public static func beside(profiles url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("passwords", isDirectory: true)
    }

    public func password(for name: String, profile: Profile) throws -> String? {
        if allowsPasswordFile, let path = profile.passwordFile {
            return try FilePasswordSource.read(path, name: name)
        }
        guard hasPassword(for: name) else { return nil }
        return try FilePasswordSource.read(file(for: name).path, name: name)
    }

    public func hasPassword(for name: String) -> Bool {
        Profile.isValidName(name) && FileManager.default.fileExists(atPath: file(for: name).path)
    }

    /// Stores `password` for the profile `name`, replacing the one it had.
    public func set(_ password: String, for name: String) throws {
        guard Profile.isValidName(name) else { throw ProfileError.invalidName(name) }
        guard !password.isEmpty, !password.contains(where: \.isNewline) else {
            throw ProfileError.invalid(field: "password", reason: "one line and not empty")
        }
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        // Written under another name with its final mode, then moved into
        // place: the password is never in a file others could open.
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString)")
        guard manager.createFile(
            atPath: temporary.path, contents: Data((password + "\n").utf8), attributes: [.posixPermissions: 0o600]
        ) else {
            throw ProfileError.unreadable(path: temporary.path, reason: "could not be written")
        }
        guard rename(temporary.path, file(for: name).path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? manager.removeItem(at: temporary)
            throw ProfileError.unreadable(path: file(for: name).path, reason: reason)
        }
    }

    /// Forgets the password of `name`; nothing happens when it had none.
    public func remove(for name: String) throws {
        guard hasPassword(for: name) else { return }
        try FileManager.default.removeItem(at: file(for: name))
    }

    private func file(for name: String) -> URL {
        directory.appendingPathComponent(name)
    }
}
