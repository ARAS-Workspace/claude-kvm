import ClaudeKVMCore
import XCTest

final class LivenessMonitorTests: XCTestCase {
    func testATargetThatKeepsTalkingIsNeverProbed() {
        var monitor = LivenessMonitor(now: 0)
        for second in stride(from: 1.0, through: 60, by: 1) {
            monitor.heard(now: second)
            XCTAssertEqual(monitor.check(now: second + 0.5), .alive)
        }
    }

    func testSilenceIsAnsweredWithOneProbe() {
        var monitor = LivenessMonitor(now: 0)
        XCTAssertEqual(monitor.check(now: 4.9), .alive)
        XCTAssertEqual(monitor.check(now: 5), .probe)
        XCTAssertEqual(monitor.check(now: 6), .alive, "the probe is not repeated while it is outstanding")
    }

    func testNothingElseIsAskedWhileTheProbeIsOutstanding() {
        var monitor = LivenessMonitor(now: 0)
        XCTAssertFalse(monitor.isAwaitingAnswer)
        _ = monitor.check(now: 5)
        XCTAssertTrue(monitor.isAwaitingAnswer)
        _ = monitor.check(now: 6)
        XCTAssertTrue(monitor.isAwaitingAnswer, "until the target says something")
        monitor.heard(now: 6.1)
        XCTAssertFalse(monitor.isAwaitingAnswer)
    }

    func testAnAnsweredProbeClearsTheSilence() {
        var monitor = LivenessMonitor(now: 0)
        _ = monitor.check(now: 5)
        monitor.heard(now: 5.1)
        XCTAssertEqual(monitor.check(now: 10), .alive)
        XCTAssertEqual(monitor.check(now: 10.1), .probe)
    }

    func testAProbeThatGoesUnansweredMeansTheTargetIsLost() {
        var monitor = LivenessMonitor(now: 0)
        _ = monitor.check(now: 5)
        XCTAssertEqual(monitor.check(now: 12.9), .alive)
        XCTAssertEqual(monitor.check(now: 13), .lost)
        XCTAssertEqual(monitor.check(now: 20), .lost)
    }

    func testAStillScreenOnALiveTargetIsNeverLost() {
        var monitor = LivenessMonitor(now: 0)
        var now = 0.0
        for _ in 0..<1000 {
            now += 0.05
            if monitor.check(now: now) == .probe { monitor.heard(now: now + 0.02) }
            XCTAssertNotEqual(monitor.check(now: now), .lost)
        }
    }

    func testTheTimesCanBeSet() {
        var monitor = LivenessMonitor(now: 0, interval: 1, patience: 2)
        XCTAssertEqual(monitor.check(now: 1), .probe)
        XCTAssertEqual(monitor.check(now: 3), .lost)
    }
}
