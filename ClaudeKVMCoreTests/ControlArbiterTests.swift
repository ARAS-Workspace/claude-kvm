import ClaudeKVMCore
import XCTest

final class ControlArbiterTests: XCTestCase {
    private let first: ControlArbiter.Session = 1
    private let second: ControlArbiter.Session = 2
    private let third: ControlArbiter.Session = 3

    func testTheFirstSessionToSendInputBecomesTheController() {
        var arbiter = ControlArbiter()
        XCTAssertEqual(arbiter.role(of: first), .none)
        XCTAssertEqual(arbiter.beginInput(from: first, now: 0), .allowed(becameController: true))
        XCTAssertNil(arbiter.endInput(from: first, now: 0.1))
        XCTAssertEqual(arbiter.role(of: first), .controller)
        XCTAssertEqual(arbiter.role(of: second), .other)
        XCTAssertEqual(arbiter.beginInput(from: first, now: 1), .allowed(becameController: false))
    }

    func testAnotherSessionsInputIsDeniedWithTheControllersIdleTime() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertEqual(arbiter.beginInput(from: second, now: 5), .denied(idle: 4))
        XCTAssertEqual(arbiter.controller, first)
    }

    func testControlIsReleasedAfterThirtySecondsWithoutInput() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertEqual(arbiter.beginInput(from: second, now: 30.9), .denied(idle: 29.9))
        XCTAssertEqual(arbiter.beginInput(from: second, now: 31), .allowed(becameController: true))
        XCTAssertEqual(arbiter.role(of: first), .other)
    }

    func testALongGestureIsNotCutByTheIdleRule() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertFalse(arbiter.expire(now: 120))
        XCTAssertEqual(arbiter.beginInput(from: second, now: 120), .denied(idle: 120))
        _ = arbiter.endInput(from: first, now: 121)
        XCTAssertEqual(arbiter.beginInput(from: second, now: 122), .denied(idle: 1))
    }

    func testTakeControlBetweenGesturesIsImmediate() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertEqual(arbiter.takeControl(by: second, now: 2), .granted)
        XCTAssertEqual(arbiter.beginInput(from: first, now: 3), .denied(idle: 1))
        XCTAssertEqual(arbiter.takeControl(by: second, now: 4), .alreadyController)
    }

    func testTakeControlWithNoControllerIsGranted() {
        var arbiter = ControlArbiter()
        XCTAssertEqual(arbiter.takeControl(by: second, now: 0), .granted)
        XCTAssertEqual(arbiter.role(of: second), .controller)
    }

    func testTakeControlDuringAGestureWaitsForItToEnd() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertEqual(arbiter.takeControl(by: second, now: 1), .pending(deadline: 11))
        XCTAssertEqual(arbiter.controller, first)
        XCTAssertNil(arbiter.forceTakeover(now: 5))
        XCTAssertEqual(arbiter.endInput(from: first, now: 6), second)
        XCTAssertEqual(arbiter.controller, second)
        XCTAssertEqual(arbiter.beginInput(from: first, now: 7), .denied(idle: 1))
    }

    func testAGestureThatOutlastsTheWaitIsCutAtTheDeadline() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.takeControl(by: second, now: 1)
        XCTAssertEqual(arbiter.forceTakeover(now: 11), second)
        XCTAssertEqual(arbiter.controller, second)
        XCTAssertNil(arbiter.endInput(from: first, now: 12))
        XCTAssertEqual(arbiter.beginInput(from: second, now: 12), .allowed(becameController: false))
    }

    func testTheLatestTakerWins() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.takeControl(by: second, now: 1)
        _ = arbiter.takeControl(by: third, now: 2)
        XCTAssertEqual(arbiter.endInput(from: first, now: 3), third)
    }

    func testClosingTheControllersSessionReleasesControlAtOnce() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertNil(arbiter.sessionClosed(first, now: 1))
        XCTAssertNil(arbiter.controller)
        XCTAssertEqual(arbiter.beginInput(from: second, now: 1), .allowed(becameController: true))
    }

    func testClosingTheControllersSessionHandsOverToAWaitingTaker() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.takeControl(by: second, now: 1)
        XCTAssertEqual(arbiter.sessionClosed(first, now: 2), second)
        XCTAssertEqual(arbiter.controller, second)
    }

    func testAWaitingTakerThatLeavesIsForgotten() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.takeControl(by: second, now: 1)
        XCTAssertNil(arbiter.sessionClosed(second, now: 2))
        XCTAssertNil(arbiter.endInput(from: first, now: 3))
        XCTAssertNil(arbiter.forceTakeover(now: 60))
        XCTAssertEqual(arbiter.controller, first)
    }

    func testAnOnlookerLeavingChangesNothing() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertNil(arbiter.sessionClosed(second, now: 1))
        XCTAssertEqual(arbiter.controller, first)
    }

    func testReleaseControlIsOnlyTheControllersToGive() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertFalse(arbiter.release(by: second, now: 2))
        XCTAssertTrue(arbiter.release(by: first, now: 2))
        XCTAssertEqual(arbiter.role(of: first), .none)
        XCTAssertEqual(arbiter.beginInput(from: second, now: 2), .allowed(becameController: true))
    }

    func testReadingDoesNotExtendControl() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertEqual(arbiter.role(of: first), .controller)
        XCTAssertEqual(arbiter.role(of: first), .controller)
        XCTAssertTrue(arbiter.expire(now: 31))
        XCTAssertEqual(arbiter.role(of: first), .none)
    }

    func testTheRoleAtAGivenTimeKnowsThatControlRanOut() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.endInput(from: first, now: 1)
        XCTAssertEqual(arbiter.role(of: first, now: 30), .controller)
        XCTAssertEqual(arbiter.role(of: first, now: 31), .none)
        XCTAssertEqual(arbiter.role(of: second, now: 31), .none)
        XCTAssertEqual(arbiter.role(of: first), .controller, "nothing has made it official yet")
    }

    func testAGestureInProgressKeepsTheRolePastTheIdleTime() {
        var arbiter = ControlArbiter()
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertTrue(arbiter.gestureInProgress)
        XCTAssertEqual(arbiter.role(of: first, now: 500), .controller)
        XCTAssertEqual(arbiter.role(of: second, now: 500), .other)
        _ = arbiter.endInput(from: first, now: 501)
        XCTAssertFalse(arbiter.gestureInProgress)
    }

    func testRolesAreSpelledAsTheProtocolSpellsThem() {
        XCTAssertEqual(ControlArbiter.Role.controller.rawValue, "self")
        XCTAssertEqual(ControlArbiter.Role.other.rawValue, "other")
        XCTAssertEqual(ControlArbiter.Role.none.rawValue, "none")
    }

    func testAGestureOfSeveralInputsEndsWithTheLastOfThem() {
        var arbiter = ControlArbiter()
        let (first, second): (ControlArbiter.Session, ControlArbiter.Session) = (1, 2)
        _ = arbiter.beginInput(from: first, now: 0)
        _ = arbiter.beginInput(from: first, now: 0)
        XCTAssertEqual(arbiter.inputsRunning, 2)
        guard case .pending = arbiter.takeControl(by: second, now: 1) else { return XCTFail("it must wait") }

        XCTAssertNil(arbiter.endInput(from: first, now: 2), "one input is still running")
        XCTAssertTrue(arbiter.gestureInProgress)
        XCTAssertEqual(arbiter.controller, first)

        XCTAssertEqual(arbiter.endInput(from: first, now: 3), second)
        XCTAssertFalse(arbiter.gestureInProgress)
        XCTAssertNil(arbiter.endInput(from: first, now: 4), "an input that ends after control moved changes nothing")
        XCTAssertEqual(arbiter.inputsRunning, 0)
    }
}
