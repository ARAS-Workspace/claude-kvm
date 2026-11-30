import Foundation

/// What the connection layer reports back: the outcome of the actions the
/// service asked for, and the timers it asked to be woken by.
extension ServiceCore {
    /// The profile a target was opened with, for the layer that connects to it.
    public func profile(of target: String) -> (name: String, profile: Profile)? {
        targets[target].map { ($0.profileName, $0.profile) }
    }

    public mutating func connectSucceeded(target: String, width: Int, height: Int) -> Output {
        step(target) { $0.connectSucceeded(width: width, height: height) }
    }

    public mutating func connectFailed(target: String, _ failure: ConnectFailure) -> Output {
        step(target) { $0.connectFailed(failure) }
    }

    public mutating func connectionLost(target: String) -> Output {
        step(target) { $0.connectionLost() }
    }

    public mutating func retryTimerFired(target: String) -> Output {
        step(target) { $0.retryTimerFired() }
    }

    public mutating func idleTimerFired(target: String) -> Output {
        step(target) { $0.idleTimerFired() }
    }

    /// The target's display changed size while connected.
    public mutating func displayChanged(target: String, width: Int, height: Int) -> Output {
        var output = Output()
        guard var state = targets[target], case .connected(let oldWidth, let oldHeight) = state.machine.state,
              oldWidth != width || oldHeight != height else { return output }
        state.machine.displayChanged(width: width, height: height)
        targets[target] = state
        let params: JSONValue = .object(["width": .int(width), "height": .int(height)])
        for session in state.sessions.sorted() {
            output.reply(session, Wire.notification("display_changed", params))
        }
        return output
    }

    /// Feeds one event to the target's machine, passes its actions on, and
    /// tells the attached sessions when the state they see has changed.
    private mutating func step(
        _ target: String, _ event: (inout ConnectionMachine) -> [ConnectionMachine.Action]
    ) -> Output {
        var output = Output()
        guard var state = targets[target] else { return output }
        let before = state.machine
        let actions = event(&state.machine)
        output.actions = actions.map { TargetAction(target: target, action: $0) }
        targets[target] = state.machine.state == .closed && state.sessions.isEmpty ? nil : state
        let changed = before.stateName != state.machine.stateName || before.retryDelay != state.machine.retryDelay
        if changed {
            let params = stateParams(state.machine)
            for session in state.sessions.sorted() {
                output.reply(session, Wire.notification("state_changed", params))
            }
        }
        return output
    }

    private func stateParams(_ machine: ConnectionMachine) -> JSONValue {
        var params: [String: JSONValue] = [
            "state": .string(machine.stateName),
            "retry_in_ms": machine.retryDelay.map { .int(Int($0 * 1000)) } ?? .null,
            "reason": machine.lastFailure.map { .string($0.code) } ?? .null,
            "reason_detail": machine.lastFailure?.detail.map(JSONValue.string) ?? .null
        ]
        if case .connected(let width, let height) = machine.state {
            params["display"] = .object(["width": .int(width), "height": .int(height)])
        }
        return .object(params)
    }
}
