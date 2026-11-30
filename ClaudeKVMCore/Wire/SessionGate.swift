import Foundation

/// The order of a session: `hello`, then `attach`, then everything else.
/// It decides what a request is allowed to be; it does not carry it out.
public struct SessionGate: Equatable, Sendable {
    public static let protocolVersion = 2

    public enum Phase: Equatable, Sendable {
        case new
        case greeted
        case attached(profile: String)
    }

    public enum Admission: Equatable, Sendable {
        case hello
        case attach(profile: String)
        case detach
        case forward(ProtocolMethod)
    }

    public private(set) var phase: Phase = .new

    public init() {}

    public mutating func admit(_ request: WireRequest) -> Result<Admission, ProtocolError> {
        switch phase {
        case .new:
            return admitFirst(request)
        case .greeted:
            return admitGreeted(request)
        case .attached:
            return admitAttached(request)
        }
    }

    /// `attach` was admitted but the profile does not exist: back to `greeted`.
    public mutating func attachFailed() {
        if case .attached = phase { phase = .greeted }
    }

    private mutating func admitFirst(_ request: WireRequest) -> Result<Admission, ProtocolError> {
        guard request.method == ProtocolMethod.hello.rawValue else {
            return .failure(ProtocolError(.notAttached, "The first request of a session is hello."))
        }
        guard request.params["protocol"]?.intValue == Self.protocolVersion else {
            return .failure(ProtocolError(
                .protocolMismatch,
                "This service speaks protocol \(Self.protocolVersion).",
                data: ["protocol": .int(Self.protocolVersion)]
            ))
        }
        phase = .greeted
        return .success(.hello)
    }

    private mutating func admitGreeted(_ request: WireRequest) -> Result<Admission, ProtocolError> {
        guard let method = ProtocolMethod(rawValue: request.method) else { return unknown(request) }
        switch method {
        case .hello:
            return .failure(ProtocolError(.invalidRequest, "hello was already sent."))
        case .attach:
            guard let profile = request.params["profile"]?.stringValue, !profile.isEmpty else {
                return .failure(ProtocolError(.invalidParams, "attach names a profile.", data: ["param": "profile"]))
            }
            phase = .attached(profile: profile)
            return .success(.attach(profile: profile))
        default:
            return .failure(ProtocolError(.notAttached, "\(request.method) needs an attached profile."))
        }
    }

    private mutating func admitAttached(_ request: WireRequest) -> Result<Admission, ProtocolError> {
        guard let method = ProtocolMethod(rawValue: request.method) else { return unknown(request) }
        switch method {
        case .hello:
            return .failure(ProtocolError(.invalidRequest, "hello was already sent."))
        case .attach:
            return .failure(ProtocolError(.alreadyAttached, "A session attaches to one profile."))
        case .detach:
            phase = .greeted
            return .success(.detach)
        case .wait:
            return .failure(ProtocolError(.invalidParams, "wait is a step of a batch, not a request."))
        default:
            return .success(.forward(method))
        }
    }

    private func unknown(_ request: WireRequest) -> Result<Admission, ProtocolError> {
        .failure(ProtocolError(.unknownMethod, "Unknown method: \(request.method)"))
    }
}
