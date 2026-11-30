import ClaudeKVMCore
import XCTest

final class RetryBackoffTests: XCTestCase {
    func testDelaysDoubleUpToTheMaximumAndStayThere() {
        var backoff = RetryBackoff()
        let delays = (0..<8).map { _ in backoff.next() }
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30, 30])
    }

    func testResetStartsOver() {
        var backoff = RetryBackoff()
        _ = backoff.next()
        _ = backoff.next()
        backoff.reset()
        XCTAssertEqual(backoff.next(), 1)
        XCTAssertEqual(backoff.attempt, 1)
    }

    func testItNeverGivesUpOrOverflows() {
        var backoff = RetryBackoff()
        var last: TimeInterval = 0
        for _ in 0..<5000 { last = backoff.next() }
        XCTAssertEqual(last, 30)
    }

    func testOddSettingsAreMadeSane() {
        var backoff = RetryBackoff(initial: 5, multiplier: 0.5, maximum: 1)
        XCTAssertEqual(backoff.next(), 5)
        XCTAssertEqual(backoff.next(), 5)
    }
}
