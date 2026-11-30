import Foundation

/// Why a connection attempt failed, in the terms protocol v2 reports it.
public enum ConnectFailure: Error, Equatable, Sendable {
    case authentication
    case localNetworkDenied
    case unreachable
    case timeout
    case lost
    case other(String)

    /// The stable error code of protocol v2.
    public var code: String {
        switch self {
        case .authentication: "auth_failed"
        case .localNetworkDenied: "local_network_denied"
        case .unreachable: "unreachable"
        case .timeout: "timeout"
        case .lost: "not_connected"
        case .other: "internal"
        }
    }

    /// What happened, in words, where the code alone says too little: the
    /// text of a failure that has no code of its own, such as a keychain that
    /// is locked. It never holds a secret; it is shown in status and the log.
    public var detail: String? {
        if case .other(let text) = self, !text.isEmpty { return text }
        return nil
    }

    /// A refused password is not tried again: repeating it can lock the account.
    public var isRetryable: Bool {
        self != .authentication
    }

    /// Reads the errno of a failed TCP connect. macOS refuses a process without
    /// the Local Network permission with "no route to host", exactly as if the
    /// target did not exist; for a target on the local network that permission
    /// is the likelier cause, so it is the one reported.
    public static func classify(errno code: Int32, host: String) -> ConnectFailure {
        switch code {
        case EHOSTUNREACH, ENETUNREACH:
            isLocalNetworkHost(host) ? .localNetworkDenied : .unreachable
        case ECONNREFUSED, EHOSTDOWN, ENETDOWN:
            .unreachable
        case ETIMEDOUT:
            .timeout
        default:
            .other(String(cString: strerror(code)))
        }
    }

    /// Whether `host` names something Local Network privacy covers: a private
    /// or link-local IPv4 address, or a Bonjour name.
    public static func isLocalNetworkHost(_ host: String) -> Bool {
        let name = host.lowercased()
        if name.hasSuffix(".local") || name.hasSuffix(".local.") { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let first = parts[0], let second = parts[1], parts[2] != nil, parts[3] != nil else {
            return false
        }
        switch (first, second) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }
}
