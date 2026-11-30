import ClaudeKVMCore
import XCTest

final class FrameSettleTests: XCTestCase {
    private let settle = FrameSettle()

    func testWithoutInputThereIsNothingToWaitFor() {
        XCTAssertFalse(settle.shouldWait(now: 10, lastInput: nil, lastUpdate: 9.99))
    }

    func testOldInputNeedsNoWaiting() {
        XCTAssertFalse(settle.shouldWait(now: 10, lastInput: 8, lastUpdate: 9.99))
    }

    func testTheTargetGetsTimeToReact() {
        XCTAssertTrue(settle.shouldWait(now: 10.05, lastInput: 10, lastUpdate: nil))
        XCTAssertTrue(settle.shouldWait(now: 10.14, lastInput: 10, lastUpdate: 9))
    }

    func testAScreenThatDoesNotChangeIsReadAfterTheReactionTime() {
        XCTAssertFalse(settle.shouldWait(now: 10.16, lastInput: 10, lastUpdate: nil))
        XCTAssertFalse(settle.shouldWait(now: 10.16, lastInput: 10, lastUpdate: 9.9))
    }

    func testAScreenThatIsStillChangingIsWaitedFor() {
        XCTAssertTrue(settle.shouldWait(now: 10.30, lastInput: 10, lastUpdate: 10.25))
        XCTAssertFalse(settle.shouldWait(now: 10.40, lastInput: 10, lastUpdate: 10.25))
    }

    func testAnAnimationCannotHoldTheReaderForever() {
        XCTAssertTrue(settle.shouldWait(now: 11.19, lastInput: 10, lastUpdate: 11.18))
        XCTAssertFalse(settle.shouldWait(now: 11.21, lastInput: 10, lastUpdate: 11.20))
    }

    func testAClockThatWentBackwardsDoesNotWait() {
        XCTAssertFalse(settle.shouldWait(now: 5, lastInput: 10, lastUpdate: nil))
    }
}
