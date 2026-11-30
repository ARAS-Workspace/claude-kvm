import Foundation

/// The life of one connection to one target, as a pure state machine: events
/// go in, the actions its owner must carry out come back. It opens no socket
/// and starts no timer, so every rule of it can be tested without a server.
///
/// The rules: retries never give up but only run while a session is attached;
/// a refused password is not retried; a request during an outage tries at once;
/// a connection nobody is attached to closes after `idleTimeout`.
public struct ConnectionMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Nothing has been attempted, or the connection was closed for idleness.
        case closed
        case connecting
        case connected(width: Int, height: Int)
        case reconnecting
        case authFailed

        /// The state name of protocol v2 for a first connection; a closed
        /// connection is not reported. `ConnectionMachine.stateName` is the
        /// name that knows whether an attempt follows an outage.
        public var name: String {
            switch self {
            case .closed, .connecting: "connecting"
            case .connected: "connected"
            case .reconnecting: "reconnecting"
            case .authFailed: "auth_failed"
            }
        }
    }

    public enum Action: Equatable, Sendable {
        case connect
        case disconnect
        case scheduleRetry(after: TimeInterval)
        case cancelRetry
        case scheduleIdleClose(after: TimeInterval)
        case cancelIdleClose
    }

    /// Can change while the target is open; the next idle close uses the new value.
    public var idleTimeout: TimeInterval {
        didSet { idleTimeout = max(0, idleTimeout) }
    }
    public private(set) var state: State = .closed
    public private(set) var sessions = 0
    public private(set) var lastFailure: ConnectFailure?
    /// The delay of the retry that is scheduled now, if one is.
    public private(set) var retryDelay: TimeInterval?
    private var backoff: RetryBackoff
    private var idleCloseScheduled = false
    /// An attempt has failed or the connection was lost, and none has
    /// succeeded since: the attempts that run now are retries.
    private var retrying = false

    /// The state name of protocol v2. An attempt that follows an outage is
    /// still `reconnecting`: `connecting` is the first connection only.
    public var stateName: String {
        state == .connecting && retrying ? State.reconnecting.name : state.name
    }

    public init(idleTimeout: TimeInterval = 60, backoff: RetryBackoff = RetryBackoff()) {
        self.idleTimeout = max(0, idleTimeout)
        self.backoff = backoff
    }

    // MARK: - Sessions

    public mutating func sessionAttached() -> [Action] {
        sessions += 1
        var actions = cancelIdleClose()
        switch state {
        case .closed:
            backoff.reset()
            lastFailure = nil
            retrying = false
            actions += startAttempt()
        case .reconnecting where retryDelay == nil:
            // Retries were paused while nobody was attached.
            actions += startAttempt()
        default:
            break
        }
        return actions
    }

    public mutating func sessionDetached() -> [Action] {
        guard sessions > 0 else { return [] }
        sessions -= 1
        guard sessions == 0 else { return [] }
        var actions = cancelRetry()
        if idleTimeout == 0 {
            actions += close()
        } else {
            idleCloseScheduled = true
            actions.append(.scheduleIdleClose(after: idleTimeout))
        }
        return actions
    }

    // MARK: - Connection events

    public mutating func connectSucceeded(width: Int, height: Int) -> [Action] {
        guard state == .connecting else { return [] }
        state = .connected(width: width, height: height)
        lastFailure = nil
        retrying = false
        backoff.reset()
        return []
    }

    public mutating func connectFailed(_ failure: ConnectFailure) -> [Action] {
        guard state == .connecting else { return [] }
        lastFailure = failure
        guard failure.isRetryable else {
            state = .authFailed
            retrying = false
            return []
        }
        state = .reconnecting
        retrying = true
        return scheduleRetry()
    }

    public mutating func connectionLost() -> [Action] {
        guard case .connected = state else { return [] }
        lastFailure = .lost
        state = .reconnecting
        retrying = true
        return scheduleRetry()
    }

    /// The display changed size while connected.
    public mutating func displayChanged(width: Int, height: Int) {
        guard case .connected = state else { return }
        state = .connected(width: width, height: height)
    }

    // MARK: - Timers

    public mutating func retryTimerFired() -> [Action] {
        guard state == .reconnecting, retryDelay != nil else { return [] }
        retryDelay = nil
        return sessions > 0 ? startAttempt() : []
    }

    public mutating func idleTimerFired() -> [Action] {
        guard idleCloseScheduled else { return [] }
        idleCloseScheduled = false
        return sessions == 0 ? cancelRetry() + close() : []
    }

    // MARK: - Requests

    /// A request arrived while the target is not connected: try now instead of
    /// waiting out the backoff. The backoff keeps its place.
    public mutating func requestArrived() -> [Action] {
        guard state == .reconnecting else { return [] }
        return cancelRetry() + startAttempt()
    }

    /// An explicit `reconnect`: the way out of `authFailed`, and a fresh start
    /// for the backoff.
    public mutating func reconnectRequested() -> [Action] {
        switch state {
        case .authFailed, .reconnecting:
            backoff.reset()
            return cancelRetry() + startAttempt()
        case .closed, .connecting, .connected:
            return []
        }
    }

    // MARK: - Steps

    private mutating func startAttempt() -> [Action] {
        state = .connecting
        return [.connect]
    }

    private mutating func scheduleRetry() -> [Action] {
        guard sessions > 0 else { return [] }
        let delay = backoff.next()
        retryDelay = delay
        return [.scheduleRetry(after: delay)]
    }

    private mutating func cancelRetry() -> [Action] {
        guard retryDelay != nil else { return [] }
        retryDelay = nil
        return [.cancelRetry]
    }

    private mutating func cancelIdleClose() -> [Action] {
        guard idleCloseScheduled else { return [] }
        idleCloseScheduled = false
        return [.cancelIdleClose]
    }

    private mutating func close() -> [Action] {
        guard state != .closed else { return [] }
        state = .closed
        retrying = false
        return [.disconnect]
    }
}
