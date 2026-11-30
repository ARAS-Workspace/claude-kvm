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

    /// One request that acts on a target, checked and admitted, with the
    /// timing it is to run under.
    public struct Job: Equatable, Sendable {
        public let id: UInt64
        public let target: String
        public let method: ProtocolMethod
        public let params: JSONValue
        public let timing: InputTiming
    }

    /// A `take_control` is waiting for a gesture to end, and not for ever.
    public struct Takeover: Equatable, Sendable {
        public let target: String
        public let after: TimeInterval
    }

    struct PendingJob {
        let session: Session
        let request: JSONValue
        let target: String
        let isInput: Bool
    }

    /// A `take_control` that waits for the controller's gesture to end.
    struct WaitingTake: Equatable {
        let session: Session
        let request: JSONValue
    }

    public struct Output: Equatable, Sendable {
        public var lines: [Line] = []
        public var actions: [TargetAction] = []
        /// Sessions whose connection must be closed after their lines are written.
        public var closes: [Session] = []
        /// Requests to carry out on a target; each is answered by `jobFinished`.
        public var jobs: [Job] = []
        /// Call `takeoverTimerFired` for the target after this long.
        public var takeovers: [Takeover] = []
        /// Jobs to stop at their next step: control was taken from their session.
        public var cancels: [UInt64] = []

        public init() {}

        mutating func reply(_ session: Session, _ text: String) {
            lines.append(Line(session: session, text: text))
        }
    }

    /// One request on its way through: who sent it, what, and when.
    struct Call {
        let request: WireRequest
        let session: Session
        let now: TimeInterval
    }

    struct SessionState {
        var gate = SessionGate()
        var target: String?
    }

    struct TargetState {
        var profileName: String
        var profile: Profile
        var machine: ConnectionMachine
        var arbiter: ControlArbiter
        var sessions: Set<Session> = []
        var timing = TimingSettings()
        var waitingTake: WaitingTake?
    }

    public let version: String
    private let loadProfiles: () throws -> ProfileStore
    private var nextSession: Session = 1
    var sessions: [Session: SessionState] = [:]
    var targets: [String: TargetState] = [:]
    var pendingJobs: [UInt64: PendingJob] = [:]
    var nextJob: UInt64 = 1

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
            attach(session, to: profile, request: request, now: now, into: &output)
        case .success(.detach):
            leaveTarget(session, now: now, into: &output)
            output.reply(session, Wire.result(id: request.id))
        case .success(.forward(let method)):
            forward(method, Call(request: request, session: session, now: now), into: &output)
        }
    }

    // MARK: - Attach and detach

    private mutating func attach(
        _ session: Session, to name: String, request: WireRequest, now: TimeInterval, into output: inout Output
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
            machine: ConnectionMachine(idleTimeout: TimeInterval(profile.idleTimeout)),
            arbiter: ControlArbiter(idleRelease: TimeInterval(profile.controlIdle))
        )
        if state.profile != profile {
            // The profile was edited while its target is open: what can change
            // without a new connection changes now, the rest at the next connect.
            state.profileName = name
            state.profile = profile
            state.machine.idleTimeout = TimeInterval(profile.idleTimeout)
            state.arbiter.idleRelease = TimeInterval(profile.controlIdle)
        }
        state.sessions.insert(session)
        let actions = state.machine.sessionAttached()
        targets[target] = state
        sessions[session]?.target = target
        output.actions += actions.map { TargetAction(target: target, action: $0) }
        output.reply(session, Wire.result(id: request.id, status(of: target, for: session, now: now)))
    }

    private mutating func leaveTarget(_ session: Session, now: TimeInterval, into output: inout Output) {
        guard let target = sessions[session]?.target, var state = targets[target] else { return }
        sessions[session]?.target = nil
        state.sessions.remove(session)
        let hadControl = state.arbiter.controller == session
        if state.waitingTake?.session == session { state.waitingTake = nil }
        let taker = state.arbiter.sessionClosed(session, now: now)
        if let taker { grant(&state, to: taker, into: &output) }
        let actions = state.machine.sessionDetached()
        // Input the session left running would go on with nobody to answer to.
        output.cancels += pendingJobs.filter { $0.value.session == session && $0.value.isInput }.map(\.key).sorted()
        targets[target] = state.machine.state == .closed && state.sessions.isEmpty ? nil : state
        output.actions += actions.map { TargetAction(target: target, action: $0) }
        if hadControl || taker != nil { announceControl(of: target, except: session, into: &output) }
    }

    // MARK: - What sessions are told

    func status(of target: String, for session: Session, now: TimeInterval) -> JSONValue {
        guard let state = targets[target] else { return .null }
        var display = JSONValue.null
        if case .connected(let width, let height) = state.machine.state {
            display = .object(["width": .int(width), "height": .int(height)])
        }
        return .object([
            "profile": .string(state.profileName),
            "target": .string(target),
            "state": .string(state.machine.stateName),
            "display": display,
            "controller": .string(state.arbiter.role(of: session, now: now).rawValue),
            "sessions": .int(state.sessions.count),
            "max_dimension": .int(state.profile.maxDimension),
            "control_idle": .int(state.profile.controlIdle),
            "retry_in_ms": state.machine.retryDelay.map { .int(Int($0 * 1000)) } ?? .null,
            "reason": state.machine.lastFailure.map { .string($0.code) } ?? .null,
            "reason_detail": state.machine.lastFailure?.detail.map(JSONValue.string) ?? .null
        ])
    }

    func notConnected(_ target: String) -> ProtocolError {
        guard let machine = targets[target]?.machine else { return ProtocolError(.notConnected, "Not connected.") }
        if machine.state == .authFailed {
            return ProtocolError(.authFailed, "The target refused the password of this profile.")
        }
        return ProtocolError(
            .notConnected, "The target is not connected (\(machine.stateName)).",
            data: [
                "state": .string(machine.stateName),
                "retry_in_ms": machine.retryDelay.map { .int(Int($0 * 1000)) } ?? .null
            ]
        )
    }

    func announceControl(of target: String, except session: Session, into output: inout Output) {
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
