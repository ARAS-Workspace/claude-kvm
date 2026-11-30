import Foundation

/// The service as a pure function of its inputs: lines from sessions go in;
/// lines to sessions, connection actions for the targets and sessions to
/// close come out. It owns no socket, no timer and no VNC connection.
public struct ServiceCore {
    public typealias Session = UInt64

    public struct Line: Equatable, Sendable {
        public let session: Session
        public let text: String
    }

    /// Something the owner must do to the connection of `target`.
    public struct TargetAction: Equatable, Sendable {
        public let target: String
        public let action: ConnectionMachine.Action

        public init(target: String, action: ConnectionMachine.Action) {
            self.target = target
            self.action = action
        }
    }

    public struct Output: Equatable, Sendable {
        public var lines: [Line] = []
        public var actions: [TargetAction] = []
        /// Sessions whose connection must be closed after their lines are written.
        public var closes: [Session] = []

        public init() {}

        mutating func reply(_ session: Session, _ text: String) {
            lines.append(Line(session: session, text: text))
        }
    }

    /// One request on its way through: who sent it, what, and when.
    private struct Call {
        let request: WireRequest
        let session: Session
        let now: TimeInterval
    }

    private struct SessionState {
        var gate = SessionGate()
        var target: String?
    }

    struct TargetState {
        let profileName: String
        let profile: Profile
        var machine: ConnectionMachine
        var arbiter = ControlArbiter()
        var sessions: Set<Session> = []
    }

    public let version: String
    private let loadProfiles: () throws -> ProfileStore
    private var nextSession: Session = 1
    private var sessions: [Session: SessionState] = [:]
    var targets: [String: TargetState] = [:]

    /// `loadProfiles` is called on every attach, so a profile added while the
    /// service runs is found without restarting it.
    public init(version: String, loadProfiles: @escaping () throws -> ProfileStore) {
        self.version = version
        self.loadProfiles = loadProfiles
    }

    public var sessionCount: Int { sessions.count }
    public var targetNames: [String] { targets.keys.sorted() }

    // MARK: - Sessions

    public mutating func sessionOpened() -> Session {
        defer { nextSession += 1 }
        sessions[nextSession] = SessionState()
        return nextSession
    }

    /// The session's socket closed, with or without a `detach`.
    public mutating func sessionClosed(_ session: Session, now: TimeInterval) -> Output {
        var output = Output()
        leaveTarget(session, now: now, into: &output)
        sessions[session] = nil
        return output
    }

    public mutating func handle(line: String, from session: Session, now: TimeInterval) -> Output {
        var output = Output()
        guard sessions[session] != nil else { return output }
        switch Wire.parse(line) {
        case .failure(let rejection):
            output.reply(session, Wire.failure(id: rejection.id, rejection.error))
        case .success(let request):
            dispatch(request, from: session, now: now, into: &output)
        }
        return output
    }

    private mutating func dispatch(
        _ request: WireRequest, from session: Session, now: TimeInterval, into output: inout Output
    ) {
        guard var state = sessions[session] else { return }
        let admission = state.gate.admit(request)
        sessions[session] = state
        switch admission {
        case .failure(let error):
            output.reply(session, Wire.failure(id: request.id, error))
            if error.code == .protocolMismatch { output.closes.append(session) }
        case .success(.hello):
            let greeting = ["protocol": JSONValue.int(SessionGate.protocolVersion), "version": .string(version)]
            output.reply(session, Wire.result(id: request.id, .object(greeting)))
        case .success(.attach(let profile)):
            attach(session, to: profile, request: request, into: &output)
        case .success(.detach):
            leaveTarget(session, now: now, into: &output)
            output.reply(session, Wire.result(id: request.id))
        case .success(.forward(let method)):
            forward(method, Call(request: request, session: session, now: now), into: &output)
        }
    }

    // MARK: - Attach and detach

    private mutating func attach(
        _ session: Session, to name: String, request: WireRequest, into output: inout Output
    ) {
        let profile: Profile
        do {
            profile = try loadProfiles().profile(named: name)
        } catch {
            sessions[session]?.gate.attachFailed()
            output.reply(session, Wire.failure(id: request.id, Self.profileError(error, name: name)))
            return
        }
        let target = profile.target
        var state = targets[target] ?? TargetState(
            profileName: name,
            profile: profile,
            machine: ConnectionMachine(idleTimeout: TimeInterval(profile.idleTimeout))
        )
        state.sessions.insert(session)
        let actions = state.machine.sessionAttached()
        targets[target] = state
        sessions[session]?.target = target
        output.actions += actions.map { TargetAction(target: target, action: $0) }
        output.reply(session, Wire.result(id: request.id, status(of: target, for: session)))
    }

    private mutating func leaveTarget(_ session: Session, now: TimeInterval, into output: inout Output) {
        guard let target = sessions[session]?.target, var state = targets[target] else { return }
        sessions[session]?.target = nil
        state.sessions.remove(session)
        let hadControl = state.arbiter.controller == session
        let taker = state.arbiter.sessionClosed(session, now: now)
        let actions = state.machine.sessionDetached()
        targets[target] = state.machine.state == .closed && state.sessions.isEmpty ? nil : state
        output.actions += actions.map { TargetAction(target: target, action: $0) }
        if hadControl || taker != nil { announceControl(of: target, except: session, into: &output) }
    }

    // MARK: - Requests of an attached session

    private mutating func forward(_ method: ProtocolMethod, _ call: Call, into output: inout Output) {
        let (request, session) = (call.request, call.session)
        guard let target = sessions[session]?.target, targets[target] != nil else { return }
        switch method {
        case .status:
            output.reply(session, Wire.result(id: request.id, status(of: target, for: session)))
        case .reconnect:
            run(targets[target]?.machine.reconnectRequested() ?? [], on: target, into: &output)
            output.reply(session, Wire.result(id: request.id, status(of: target, for: session)))
        case .takeControl, .releaseControl:
            control(method, call, on: target, into: &output)
        default:
            unavailable(method, call, on: target, into: &output)
        }
    }

    private mutating func control(
        _ method: ProtocolMethod, _ call: Call, on target: String, into output: inout Output
    ) {
        let (request, session, now) = (call.request, call.session, call.now)
        guard var state = targets[target] else { return }
        let before = state.arbiter.controller
        var failure: ProtocolError?
        if method == .takeControl {
            if case .pending = state.arbiter.takeControl(by: session, now: now) {
                failure = ProtocolError(.controlTimeout, "The controller is in the middle of a gesture; try again.")
            }
        } else {
            _ = state.arbiter.release(by: session, now: now)
        }
        targets[target] = state
        if let failure {
            output.reply(session, Wire.failure(id: request.id, failure))
        } else {
            let role = state.arbiter.role(of: session).rawValue
            output.reply(session, Wire.result(id: request.id, .object(["controller": .string(role)])))
        }
        if state.arbiter.controller != before { announceControl(of: target, except: session, into: &output) }
    }

    /// Everything that acts on the target itself. The handlers that carry these
    /// out are not written yet: a connected target answers `internal`, any other
    /// `not_connected` - in both cases after the control rule has been applied.
    private mutating func unavailable(
        _ method: ProtocolMethod, _ call: Call, on target: String, into output: inout Output
    ) {
        let (request, session, now) = (call.request, call.session, call.now)
        guard var state = targets[target] else { return }
        if method.kind == .input {
            let before = state.arbiter.controller
            if case .denied(let idle) = state.arbiter.beginInput(from: session, now: now) {
                let error = ProtocolError(
                    .notController, "Another session controls this target.",
                    data: ["idle_ms": .int(Int(idle * 1000))]
                )
                output.reply(session, Wire.failure(id: request.id, error))
                return
            }
            _ = state.arbiter.endInput(from: session, now: now)
            targets[target] = state
            if state.arbiter.controller != before { announceControl(of: target, except: session, into: &output) }
        }
        if case .connected? = targets[target]?.machine.state {
            let message = "This build does not carry out \(method.rawValue) yet."
            output.reply(session, Wire.failure(id: request.id, ProtocolError(.internal, message)))
            return
        }
        run(targets[target]?.machine.requestArrived() ?? [], on: target, into: &output)
        output.reply(session, Wire.failure(id: request.id, notConnected(target)))
    }

    private mutating func run(_ actions: [ConnectionMachine.Action], on target: String, into output: inout Output) {
        output.actions += actions.map { TargetAction(target: target, action: $0) }
    }

    // MARK: - What sessions are told

    private func status(of target: String, for session: Session) -> JSONValue {
        guard let state = targets[target] else { return .null }
        var display = JSONValue.null
        if case .connected(let width, let height) = state.machine.state {
            display = .object(["width": .int(width), "height": .int(height)])
        }
        return .object([
            "profile": .string(state.profileName),
            "target": .string(target),
            "state": .string(state.machine.state.name),
            "display": display,
            "controller": .string(state.arbiter.role(of: session).rawValue),
            "sessions": .int(state.sessions.count),
            "retry_in_ms": state.machine.retryDelay.map { .int(Int($0 * 1000)) } ?? .null,
            "reason": state.machine.lastFailure.map { .string($0.code) } ?? .null
        ])
    }

    private func notConnected(_ target: String) -> ProtocolError {
        guard let machine = targets[target]?.machine else { return ProtocolError(.notConnected, "Not connected.") }
        if machine.state == .authFailed {
            return ProtocolError(.authFailed, "The target refused the password of this profile.")
        }
        return ProtocolError(
            .notConnected, "The target is not connected (\(machine.state.name)).",
            data: [
                "state": .string(machine.state.name),
                "retry_in_ms": machine.retryDelay.map { .int(Int($0 * 1000)) } ?? .null
            ]
        )
    }

    private func announceControl(of target: String, except session: Session, into output: inout Output) {
        guard let state = targets[target] else { return }
        for other in state.sessions.sorted() where other != session {
            let role = state.arbiter.role(of: other).rawValue
            output.reply(other, Wire.notification("control_changed", .object(["controller": .string(role)])))
        }
    }

    private static func profileError(_ error: Error, name: String) -> ProtocolError {
        if case .notFound? = error as? ProfileError {
            let message = "There is no profile named '\(name)'."
            return ProtocolError(.unknownProfile, message, data: ["profile": .string(name)])
        }
        return ProtocolError(.internal, "\(error)")
    }
}
