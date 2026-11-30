import Foundation

/// The profiles file: every profile but its password. Written whole and
/// atomically, readable by its owner only.
public struct ProfileStore: Equatable, Sendable {
    public static let fileVersion = 1

    /// `~/Library/Application Support/claude-kvm`, where the service keeps its
    /// profiles and its socket.
    public static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/claude-kvm", isDirectory: true)
    }

    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        defaultDirectory(home: home).appendingPathComponent("profiles.json")
    }

    public let url: URL
    /// True only in the foreground test mode.
    public let allowsPasswordFile: Bool
    public private(set) var profiles: [String: Profile]

    private struct File: Codable {
        var version: Int
        var profiles: [String: Profile]
    }

    /// Opens the store at `url`; a file that does not exist yet is an empty store.
    public init(url: URL, allowsPasswordFile: Bool = false) throws {
        self.url = url
        self.allowsPasswordFile = allowsPasswordFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            profiles = [:]
            return
        }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        } catch {
            throw ProfileError.unreadable(path: url.path, reason: "not a profiles file (\(error.localizedDescription))")
        }
        guard file.version == Self.fileVersion else {
            throw ProfileError.unreadable(path: url.path, reason: "version \(file.version) is not supported")
        }
        profiles = file.profiles
        for name in names {
            if let problem = try problem(of: name) { throw problem }
        }
    }

    public var names: [String] {
        profiles.keys.sorted()
    }

    public func profile(named name: String) throws -> Profile {
        guard let profile = profiles[name] else { throw ProfileError.notFound(name) }
        return profile
    }

    public mutating func add(_ profile: Profile, named name: String) throws {
        guard profiles[name] == nil else { throw ProfileError.alreadyExists(name) }
        try put(profile, named: name)
    }

    /// Replaces an existing profile.
    public mutating func set(_ profile: Profile, named name: String) throws {
        guard profiles[name] != nil else { throw ProfileError.notFound(name) }
        try put(profile, named: name)
    }

    public mutating func remove(named name: String) throws {
        guard profiles.removeValue(forKey: name) != nil else { throw ProfileError.notFound(name) }
    }

    /// Writes the file with mode 0600, in a directory of mode 0700.
    public func save() throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(version: Self.fileVersion, profiles: profiles))
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private mutating func put(_ profile: Profile, named name: String) throws {
        let previous = profiles[name]
        profiles[name] = profile
        if let problem = try problem(of: name) {
            profiles[name] = previous
            throw problem
        }
    }

    private func problem(of name: String) throws -> ProfileError? {
        guard Profile.isValidName(name) else { return .invalidName(name) }
        let profile = try profile(named: name)
        if profile.passwordFile != nil, !allowsPasswordFile { return .passwordFileNotAllowed(name) }
        return profile.problem()
    }
}
