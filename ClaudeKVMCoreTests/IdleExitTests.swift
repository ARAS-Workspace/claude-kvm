@testable import ClaudeKVMCore
import XCTest

final class IdleExitTests: XCTestCase {
    func testABusyServiceNeverExits() {
        var idle = IdleExit(after: 10)
        XCTAssertFalse(idle.check(busy: true, now: 0))
        XCTAssertFalse(idle.check(busy: true, now: 1000))
        XCTAssertNil(idle.remaining(now: 1000))
    }

    func testAnIdleServiceExitsAfterTheWait() {
        var idle = IdleExit(after: 10)
        XCTAssertFalse(idle.check(busy: false, now: 100))
        XCTAssertEqual(idle.remaining(now: 104), 6)
        XCTAssertFalse(idle.check(busy: false, now: 109.9))
        XCTAssertTrue(idle.check(busy: false, now: 110))
    }

    func testWorkStartsTheWaitAgain() {
        var idle = IdleExit(after: 10)
        _ = idle.check(busy: false, now: 0)
        XCTAssertFalse(idle.check(busy: true, now: 9))
        XCTAssertFalse(idle.check(busy: false, now: 12))
        XCTAssertFalse(idle.check(busy: false, now: 21))
        XCTAssertTrue(idle.check(busy: false, now: 22))
    }

    func testNoWaitMeansAtOnce() {
        var idle = IdleExit(after: 0)
        XCTAssertTrue(idle.check(busy: false, now: 5))
        XCTAssertEqual(IdleExit(after: -3).after, 0)
    }
}
