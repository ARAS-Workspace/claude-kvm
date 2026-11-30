import Foundation

/// Who may send input to one target. Any session may read; one session at a
/// time, the controller, may act. Time is passed in, so the rules are tested
/// without waiting.
///
/// The rules: with no controller, the first session to send input becomes it;
/// control is released when the controller's session closes or when it sends
/// no input for `idleRelease` (reading does not count); `take_control` moves
/// control when the gesture in progress ends, and forces it after `takeoverWait`.
public struct ControlArbiter: Equatable, Sendable {
    public typealias Session = UInt64

    public enum InputDecision: Equatable, Sendable {
        case allowed(becameController: Bool)
        /// Another session holds control; `idle` is the time since its last input.
        case denied(idle: TimeInterval)
    }

    public enum TakeDecision: Equatable, Sendable {
        case granted
        case alreadyController
        /// A gesture is in progress; control moves when it ends, or at `deadline`.
        case pending(deadline: TimeInterval)
    }

    public enum Role: String, Equatable, Sendable {
        case controller = "self"
        case other
        case none
    }

    /// Can change while the target is open: a profile that was edited applies from the next attach.
    public var idleRelease: TimeInterval
    public let takeoverWait: TimeInterval
    public private(set) var controller: Session?
    public private(set) var pendingTaker: Session?
    private var takeoverDeadline: TimeInterval = 0
    private var lastInput: TimeInterval = 0
    /// How many of the controller's inputs (requests or batches) are running.
    /// A session may send several at once; the gesture is over when the last
    /// of them has finished, not the first.
    public private(set) var inputsRunning = 0
    /// True while any input of the controller is running.
    public var gestureInProgress: Bool { inputsRunning > 0 }

    public init(idleRelease: TimeInterval = 30, takeoverWait: TimeInterval = 10) {
        self.idleRelease = idleRelease
        self.takeoverWait = takeoverWait
    }

    public func role(of session: Session) -> Role {
        guard let controller else { return .none }
        return controller == session ? .controller : .other
    }

    /// The role as it is at `now`: a controller whose time has run out holds
    /// nothing any more, even before the next input makes that official.
    public func role(of session: Session, now: TimeInterval) -> Role {
        if controller != nil, !gestureInProgress, now - lastInput >= idleRelease { return .none }
        return role(of: session)
    }

    /// Releases a controller that has been silent for `idleRelease`.
    /// Returns true when control was released by this call.
    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        guard controller != nil, !gestureInProgress, now - lastInput >= idleRelease else { return false }
        controller = nil
        return true
    }

    // MARK: - Input

    /// Call before a session's input (one request or one batch) runs.
    public mutating func beginInput(from session: Session, now: TimeInterval) -> InputDecision {
        expire(now: now)
        guard let controller else {
            self.controller = session
            lastInput = now
            inputsRunning = 1
            return .allowed(becameController: true)
        }
        guard controller == session else { return .denied(idle: now - lastInput) }
        lastInput = now
        inputsRunning += 1
        return .allowed(becameController: false)
    }

    /// Call when that input has finished. Returns the session control moved to,
    /// when a `take_control` was waiting for the gesture to end.
    public mutating func endInput(from session: Session, now: TimeInterval) -> Session? {
        guard controller == session else { return nil }
        inputsRunning = max(0, inputsRunning - 1)
        lastInput = now
        // Control moves only when nothing of the controller's is left running.
        return inputsRunning == 0 ? handOver(now: now) : nil
    }

    // MARK: - Control

    public mutating func takeControl(by session: Session, now: TimeInterval) -> TakeDecision {
        expire(now: now)
        if controller == session { return .alreadyController }
        guard controller != nil, gestureInProgress else {
            controller = session
            pendingTaker = nil
            lastInput = now
            return .granted
        }
        pendingTaker = session
        takeoverDeadline = now + takeoverWait
        return .pending(deadline: takeoverDeadline)
    }

    /// Forces a waiting `take_control` once its deadline has passed. The owner
    /// must then cut the running batch at its next step and release held keys.
    /// Returns the session control moved to.
    public mutating func forceTakeover(now: TimeInterval) -> Session? {
        guard pendingTaker != nil, now >= takeoverDeadline else { return nil }
        inputsRunning = 0
        return handOver(now: now)
    }

    /// An explicit `release_control`. Returns false when `session` did not hold it.
    public mutating func release(by session: Session, now: TimeInterval) -> Bool {
        guard controller == session else { return false }
        inputsRunning = 0
        controller = nil
        _ = handOver(now: now)
        return true
    }

    /// A session's socket closed. Returns the session control moved to, if any.
    public mutating func sessionClosed(_ session: Session, now: TimeInterval) -> Session? {
        if pendingTaker == session { pendingTaker = nil }
        guard controller == session else { return nil }
        inputsRunning = 0
        controller = nil
        return handOver(now: now)
    }

    private mutating func handOver(now: TimeInterval) -> Session? {
        guard let taker = pendingTaker else { return nil }
        pendingTaker = nil
        controller = taker
        lastInput = now
        return taker
    }
}
