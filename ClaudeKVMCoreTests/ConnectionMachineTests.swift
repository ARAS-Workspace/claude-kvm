import ClaudeKVMCore
import XCTest

final class ConnectionMachineTests: XCTestCase {
    private typealias Action = ConnectionMachine.Action

    /// A machine with one session attached and the connection up.
    private func connected() -> ConnectionMachine {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        _ = machine.connectSucceeded(width: 1920, height: 1080)
        return machine
    }

    func testTheFirstSessionOpensTheConnection() {
        var machine = ConnectionMachine()
        XCTAssertEqual(machine.state, .closed)
        XCTAssertEqual(machine.sessionAttached(), [.connect])
        XCTAssertEqual(machine.state, .connecting)
        XCTAssertEqual(machine.connectSucceeded(width: 1920, height: 1080), [])
        XCTAssertEqual(machine.state, .connected(width: 1920, height: 1080))
    }

    func testASecondSessionSharesTheConnection() {
        var machine = connected()
        XCTAssertEqual(machine.sessionAttached(), [])
        XCTAssertEqual(machine.sessions, 2)
    }

    func testAttachDoesNotWaitForATargetThatIsDown() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        XCTAssertEqual(machine.connectFailed(.unreachable), [.scheduleRetry(after: 1)])
        XCTAssertEqual(machine.state, .reconnecting)
        XCTAssertEqual(machine.lastFailure, .unreachable)
    }

    func testRetriesBackOffAndNeverGiveUp() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        var delays: [TimeInterval] = []
        for _ in 0..<40 {
            guard case .scheduleRetry(let delay)? = machine.connectFailed(.unreachable).first else {
                return XCTFail("a failed attempt must schedule the next one")
            }
            delays.append(delay)
            XCTAssertEqual(machine.retryTimerFired(), [.connect])
        }
        XCTAssertEqual(Array(delays.prefix(6)), [1, 2, 4, 8, 16, 30])
        XCTAssertEqual(delays.last, 30)
    }

    func testSuccessResetsTheBackoff() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        _ = machine.connectFailed(.unreachable)
        _ = machine.retryTimerFired()
        _ = machine.connectFailed(.unreachable)
        _ = machine.retryTimerFired()
        _ = machine.connectSucceeded(width: 1, height: 1)
        XCTAssertNil(machine.lastFailure)
        XCTAssertEqual(machine.connectionLost(), [.scheduleRetry(after: 1)])
        XCTAssertEqual(machine.lastFailure, .lost)
    }

    func testARefusedPasswordIsNotRetried() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        XCTAssertEqual(machine.connectFailed(.authentication), [])
        XCTAssertEqual(machine.state, .authFailed)
        XCTAssertEqual(machine.retryTimerFired(), [])
        XCTAssertEqual(machine.requestArrived(), [])
        XCTAssertEqual(machine.sessionAttached(), [])
    }

    func testReconnectIsTheWayOutOfAuthFailed() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        _ = machine.connectFailed(.authentication)
        XCTAssertEqual(machine.reconnectRequested(), [.connect])
        XCTAssertEqual(machine.state, .connecting)
    }

    func testARequestDuringAnOutageTriesAtOnceAndKeepsTheBackoff() {
        var machine = connected()
        XCTAssertEqual(machine.connectionLost(), [.scheduleRetry(after: 1)])
        XCTAssertEqual(machine.requestArrived(), [.cancelRetry, .connect])
        XCTAssertEqual(machine.connectFailed(.unreachable), [.scheduleRetry(after: 2)])
    }

    func testReconnectDuringAnOutageRestartsTheBackoff() {
        var machine = connected()
        _ = machine.connectionLost()
        _ = machine.retryTimerFired()
        _ = machine.connectFailed(.unreachable)
        XCTAssertEqual(machine.reconnectRequested(), [.cancelRetry, .connect])
        XCTAssertEqual(machine.connectFailed(.unreachable), [.scheduleRetry(after: 1)])
    }

    func testRequestsAndReconnectDoNothingWhileConnected() {
        var machine = connected()
        XCTAssertEqual(machine.requestArrived(), [])
        XCTAssertEqual(machine.reconnectRequested(), [])
    }

    func testTheLastSessionLeavingStartsTheIdleTimer() {
        var machine = connected()
        XCTAssertEqual(machine.sessionDetached(), [.scheduleIdleClose(after: 60)])
        XCTAssertEqual(machine.state, .connected(width: 1920, height: 1080))
        XCTAssertEqual(machine.idleTimerFired(), [.disconnect])
        XCTAssertEqual(machine.state, .closed)
    }

    func testAReloadWithinTheIdleTimeKeepsTheConnection() {
        var machine = connected()
        _ = machine.sessionDetached()
        XCTAssertEqual(machine.sessionAttached(), [.cancelIdleClose])
        XCTAssertEqual(machine.state, .connected(width: 1920, height: 1080))
        XCTAssertEqual(machine.idleTimerFired(), [])
    }

    func testOneOfTwoSessionsLeavingChangesNothing() {
        var machine = connected()
        _ = machine.sessionAttached()
        XCTAssertEqual(machine.sessionDetached(), [])
    }

    func testAnIdleTimeoutOfZeroClosesAtOnce() {
        var machine = ConnectionMachine(idleTimeout: 0)
        _ = machine.sessionAttached()
        _ = machine.connectSucceeded(width: 1, height: 1)
        XCTAssertEqual(machine.sessionDetached(), [.disconnect])
        XCTAssertEqual(machine.state, .closed)
    }

    func testRetriesPauseWhileNobodyIsAttachedAndResumeOnAttach() {
        var machine = connected()
        _ = machine.connectionLost()
        XCTAssertEqual(machine.sessionDetached(), [.cancelRetry, .scheduleIdleClose(after: 60)])
        XCTAssertEqual(machine.retryTimerFired(), [])
        XCTAssertEqual(machine.sessionAttached(), [.cancelIdleClose, .connect])
    }

    func testALossWithNobodyAttachedSchedulesNothing() {
        var machine = connected()
        _ = machine.sessionDetached()
        XCTAssertEqual(machine.connectionLost(), [])
        XCTAssertEqual(machine.idleTimerFired(), [.disconnect])
    }

    func testAClosedConnectionOpensAgainFreshForTheNextSession() {
        var machine = connected()
        _ = machine.sessionDetached()
        _ = machine.idleTimerFired()
        XCTAssertEqual(machine.sessionAttached(), [.connect])
        XCTAssertEqual(machine.connectFailed(.timeout), [.scheduleRetry(after: 1)])
    }

    func testLateEventsOfAnOldAttemptAreIgnored() {
        var machine = connected()
        XCTAssertEqual(machine.connectFailed(.unreachable), [])
        XCTAssertEqual(machine.connectSucceeded(width: 5, height: 5), [])
        XCTAssertEqual(machine.state, .connected(width: 1920, height: 1080))
        var closed = ConnectionMachine()
        XCTAssertEqual(closed.connectionLost(), [])
        XCTAssertEqual(closed.sessionDetached(), [])
    }

    func testTheDisplayCanChangeSizeWhileConnected() {
        var machine = connected()
        machine.displayChanged(width: 2560, height: 1440)
        XCTAssertEqual(machine.state, .connected(width: 2560, height: 1440))
    }

    func testStateNamesAreTheOnesOfTheProtocol() {
        XCTAssertEqual(ConnectionMachine.State.connecting.name, "connecting")
        XCTAssertEqual(ConnectionMachine.State.connected(width: 1, height: 1).name, "connected")
        XCTAssertEqual(ConnectionMachine.State.reconnecting.name, "reconnecting")
        XCTAssertEqual(ConnectionMachine.State.authFailed.name, "auth_failed")
    }

    func testAnAttemptAfterAnOutageIsStillReconnecting() {
        var machine = ConnectionMachine()
        _ = machine.sessionAttached()
        XCTAssertEqual(machine.stateName, "connecting")
        _ = machine.connectFailed(.timeout)
        XCTAssertEqual(machine.stateName, "reconnecting")
        _ = machine.retryTimerFired()
        XCTAssertEqual(machine.state, .connecting)
        XCTAssertEqual(machine.stateName, "reconnecting")
        _ = machine.connectSucceeded(width: 1, height: 1)
        XCTAssertEqual(machine.stateName, "connected")
        _ = machine.connectionLost()
        _ = machine.requestArrived()
        XCTAssertEqual(machine.stateName, "reconnecting")
    }

    func testAFreshStartIsConnectingAgain() {
        var machine = ConnectionMachine(idleTimeout: 0)
        _ = machine.sessionAttached()
        _ = machine.connectFailed(.timeout)
        _ = machine.sessionDetached()
        _ = machine.sessionAttached()
        XCTAssertEqual(machine.stateName, "connecting")

        var refused = ConnectionMachine()
        _ = refused.sessionAttached()
        _ = refused.connectFailed(.timeout)
        _ = refused.retryTimerFired()
        _ = refused.connectFailed(.authentication)
        _ = refused.reconnectRequested()
        XCTAssertEqual(refused.stateName, "connecting")
    }
}
