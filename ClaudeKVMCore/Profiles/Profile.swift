import Foundation

/// A named target: where to connect and how. The password is not part of it;
/// the service keeps it in a file of its own, named after the profile.
public struct Profile: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int
    public var username: String?
    /// The longest side of a screenshot a session gets unless it asks otherwise.
    public var maxDimension: Int
    /// Seconds the connection stays open after its last session left; 0 closes at once.
    public var idleTimeout: Int
    /// Seconds one connection attempt may take.
    public var connectTimeout: Int
    public var bitsPerSample: Int
    /// Seconds a session keeps control of the target without sending input.
    public var controlIdle: Int
    /// A file holding the password, for the foreground test mode only. The
    /// launchd service refuses a profile that carries one.
    public var passwordFile: String?

    public init(
        host: String,
        port: Int = 5900,
        username: String? = nil,
        maxDimension: Int = 1280,
        idleTimeout: Int = 60,
        connectTimeout: Int = 10,
        bitsPerSample: Int = 8,
        controlIdle: Int = 30,
        passwordFile: String? = nil
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.maxDimension = maxDimension
        self.idleTimeout = idleTimeout
        self.connectTimeout = connectTimeout
        self.bitsPerSample = bitsPerSample
        self.controlIdle = controlIdle
        self.passwordFile = passwordFile
    }

    enum CodingKeys: String, CodingKey {
        case host, port, username
        case maxDimension = "max_dimension"
        case idleTimeout = "idle_timeout"
        case connectTimeout = "connect_timeout"
        case bitsPerSample = "bits_per_sample"
        case controlIdle = "control_idle"
        case passwordFile = "password_file"
    }

    /// A file written by hand may leave out everything but the host.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Profile(host: "")
        host = try container.decode(String.self, forKey: .host)
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? defaults.port
        username = try container.decodeIfPresent(String.self, forKey: .username)
        maxDimension = try container.decodeIfPresent(Int.self, forKey: .maxDimension) ?? defaults.maxDimension
        idleTimeout = try container.decodeIfPresent(Int.self, forKey: .idleTimeout) ?? defaults.idleTimeout
        connectTimeout = try container.decodeIfPresent(Int.self, forKey: .connectTimeout) ?? defaults.connectTimeout
        bitsPerSample = try container.decodeIfPresent(Int.self, forKey: .bitsPerSample) ?? defaults.bitsPerSample
        controlIdle = try container.decodeIfPresent(Int.self, forKey: .controlIdle) ?? defaults.controlIdle
        passwordFile = try container.decodeIfPresent(String.self, forKey: .passwordFile)
    }

    /// The identity of the connection: sessions that name the same target share it.
    public var target: String {
        let user = username.map { "\($0)@" } ?? ""
        return "\(user)\(host):\(port)"
    }

    /// The first thing wrong with the profile, or nil.
    public func problem() -> ProfileError? {
        if host.isEmpty || host.contains(where: \.isWhitespace) {
            return .invalid(field: "host", reason: "a hostname or an address, without spaces")
        }
        if let username, username.isEmpty {
            return .invalid(field: "username", reason: "not empty when given")
        }
        for limit in Self.limits where !limit.range.contains(self[keyPath: limit.value]) {
            return .invalid(field: limit.field, reason: "from \(limit.range.lowerBound) to \(limit.range.upperBound)")
        }
        return Self.depths.contains(bitsPerSample) ? nil : .invalid(field: "bits_per_sample", reason: "5 or 8")
    }

    private struct Limit {
        let field: String
        let value: KeyPath<Profile, Int>
        let range: ClosedRange<Int>
    }

    private static let depths: Set<Int> = [5, 8]
    private static let limits = [
        Limit(field: "port", value: \.port, range: 1...65535),
        Limit(field: "max_dimension", value: \.maxDimension, range: 320...8192),
        Limit(field: "idle_timeout", value: \.idleTimeout, range: 0...86_400),
        Limit(field: "connect_timeout", value: \.connectTimeout, range: 1...120),
        Limit(field: "control_idle", value: \.controlIdle, range: 5...3600)
    ]

    /// Whether `name` can name a profile: it is also the name of the file that
    /// holds its password, and a value of CLAUDE_KVM_PROFILE.
    public static func isValidName(_ name: String) -> Bool {
        let punctuation = "._-".unicodeScalars
        let plain = name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || punctuation.contains(scalar))
        }
        return (1...64).contains(name.count) && plain && !name.hasPrefix(".") && !name.hasPrefix("-")
    }
}

public enum ProfileError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidName(String)
    case invalid(field: String, reason: String)
    case notFound(String)
    case alreadyExists(String)
    case passwordFileNotAllowed(String)
    case unreadable(path: String, reason: String)
    case noPassword(String)
    case keychain(profile: String, reason: String)

    public var description: String {
        switch self {
        case .invalidName(let name):
            "'\(name)' is not a profile name: 1 to 64 letters, digits, '.', '_' or '-', not starting with '.' or '-'."
        case .invalid(let field, let reason):
            "\(field) must be \(reason)."
        case .notFound(let name):
            "There is no profile named '\(name)'."
        case .alreadyExists(let name):
            "A profile named '\(name)' already exists."
        case .passwordFileNotAllowed(let name):
            "Profile '\(name)' carries password_file, which only the foreground test mode accepts."
        case .unreadable(let path, let reason):
            "\(path): \(reason)"
        case .noPassword(let name):
            "There is no password stored for profile '\(name)'."
        case .keychain(let profile, let reason):
            "The password of profile '\(profile)' could not be used: \(reason)."
        }
    }
}
