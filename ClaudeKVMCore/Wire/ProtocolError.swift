import Foundation

/// An error of protocol v2: a stable code, a message for people, and data a
/// client can act on.
public struct ProtocolError: Error, Equatable, Sendable {
    public enum Code: String, CaseIterable, Sendable {
        case protocolMismatch = "protocol_mismatch"
        case invalidRequest = "invalid_request"
        case notAttached = "not_attached"
        case alreadyAttached = "already_attached"
        case unknownMethod = "unknown_method"
        case invalidParams = "invalid_params"
        case unknownProfile = "unknown_profile"
        case notConnected = "not_connected"
        case authFailed = "auth_failed"
        case localNetworkDenied = "local_network_denied"
        case unreachable
        case timeout
        case notController = "not_controller"
        case controlTimeout = "control_timeout"
        case outOfBounds = "out_of_bounds"
        case `internal`
    }

    public let code: Code
    public let message: String
    public let data: [String: JSONValue]

    public init(_ code: Code, _ message: String, data: [String: JSONValue] = [:]) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var json: JSONValue {
        var members: [String: JSONValue] = ["code": .string(code.rawValue), "message": .string(message)]
        if !data.isEmpty { members["data"] = .object(data) }
        return .object(members)
    }
}
