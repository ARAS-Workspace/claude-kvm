import ClaudeKVMCore
import XCTest

/// Requests that act on the target: checked, admitted, handed over, answered.
final class ServiceJobTests: XCTestCase {
    private let target = "192.168.64.7:5900"
    private var core = ServiceCore(version: "0") { throw ProfileError.notFound("") }

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7"), named: "dev-vm")
        core = ServiceCore(version: "2.0.0") { store }
    }

    private func send(
        _ session: ServiceCore.Session, _ method: String, _ params: [String: JSONValue] = [:],
        id: Int = 1, now: TimeInterval = 0
    ) -> ServiceCore.Output {
        let line = JSONValue.object(["id": .int(id), "method": .string(method), "params": .object(params)]).line()
        return core.handle(line: line, from: session, now: now)
    }

    private func messages(_ output: ServiceCore.Output, to session: ServiceCore.Session) -> [JSONValue] {
        output.lines.filter { $0.session == session }.compactMap { JSONValue.parse($0.text) }
    }

    private func connectedSession() -> ServiceCore.Session {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        _ = core.connectSucceeded(target: target, width: 1920, height: 1080)
        return session
    }

    func testAJobIsAnsweredWhenItFinishes() {
        let session = connectedSession()
        let output = send(session, "screenshot", id: 42)
        XCTAssertEqual(output.lines, [])
        let job = output.jobs[0]
        let done = core.jobFinished(job.id, .success(.object(["width": .int(1280)])), now: 1)
        let reply = messages(done, to: session).first
        XCTAssertEqual(reply?["id"], .int(42))
        XCTAssertEqual(reply?["result"]?["width"], .int(1280))
        XCTAssertEqual(core.jobFinished(job.id, .success(.null), now: 2), ServiceCore.Output())
    }

    func testAFailedJobIsAnsweredWithItsError() {
        let session = connectedSession()
        let job = send(session, "screenshot").jobs[0]
        let done = core.jobFinished(job.id, .failure(ProtocolError(.notConnected, "gone")), now: 1)
        XCTAssertEqual(messages(done, to: session).first?["error"]?["code"], "not_connected")
    }

    func testAnInvalidRequestIsRefusedBeforeItTakesControl() {
        let session = connectedSession()
        let missing = messages(send(session, "mouse_click"), to: session).first?["error"]
        XCTAssertEqual(missing?["code"], "invalid_params")
        let outside = messages(send(session, "mouse_click", ["x": .int(5000), "y": .int(5)]), to: session).first
        XCTAssertEqual(outside?["error"]?["code"], "out_of_bounds")
        XCTAssertEqual(outside?["error"]?["data"]?["width"], .int(1920))
        let status = messages(send(session, "status"), to: session).first?["result"]
        XCTAssertEqual(status?["controller"], "none")
    }

    func testAJobCarriesTheTimingOfTheTarget() {
        let session = connectedSession()
        _ = send(session, "configure", ["click_hold_ms": .int(120)])
        XCTAssertEqual(send(session, "mouse_click", ["x": .int(1), "y": .int(1)]).jobs[0].timing.clickHoldUs, 120_000)
    }

    func testAGestureInProgressKeepsControlPastTheIdleTime() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "key_type", ["text": "long"], now: 0)
        let denied = messages(send(second, "key_tap", ["key": "a"], now: 100), to: second).first?["error"]
        XCTAssertEqual(denied?["code"], "not_controller")
    }

    func testTakeControlWaitsForTheGestureToEnd() {
        let first = connectedSession()
        let second = connectedSession()
        let job = send(first, "key_type", ["text": "long"], now: 0).jobs[0]
        XCTAssertEqual(send(second, "take_control", id: 9, now: 1).lines, [])
        let done = core.jobFinished(job.id, .success(.object([:])), now: 3)
        let granted = messages(done, to: second).first { $0["id"] == .int(9) }
        XCTAssertEqual(granted?["result"]?["controller"], "self")
        let told = messages(done, to: first).first { $0["method"] == "control_changed" }
        XCTAssertEqual(told?["params"]?["controller"], "other")
        let denied = messages(send(first, "key_tap", ["key": "a"], now: 4), to: first).first?["error"]
        XCTAssertEqual(denied?["code"], "not_controller")
    }

    func testADeniedSessionLearnsWhetherAGestureIsRunning() {
        let first = connectedSession()
        let second = connectedSession()
        let job = send(first, "key_type", ["text": "long"], now: 0).jobs[0]
        let during = messages(send(second, "key_tap", ["key": "a"], now: 5), to: second).first?["error"]
        XCTAssertEqual(during?["data"]?["busy"], .bool(true))
        _ = core.jobFinished(job.id, .success(.object([:])), now: 6)
        let after = messages(send(second, "key_tap", ["key": "a"], now: 7), to: second).first?["error"]
        XCTAssertEqual(after?["data"]?["busy"], .bool(false))
        XCTAssertEqual(after?["data"]?["idle_ms"], .int(1000))
    }

    func testAWaitingTakeControlAsksForItsTimer() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "key_type", ["text": "long"], now: 0)
        let output = send(second, "take_control", now: 1)
        XCTAssertEqual(output.takeovers.map(\.target), [target])
        XCTAssertEqual(output.takeovers.map(\.after), [10])
        XCTAssertEqual(output.lines, [], "the answer comes when control moves")
    }

    func testAfterTenSecondsControlMovesAndTheGestureIsCut() {
        let first = connectedSession()
        let second = connectedSession()
        let gesture = send(first, "key_type", ["text": "very long"], now: 0).jobs[0]
        _ = send(second, "take_control", id: 9, now: 1)
        XCTAssertEqual(core.takeoverTimerFired(target: target, now: 5), ServiceCore.Output(), "not yet")
        let forced = core.takeoverTimerFired(target: target, now: 11)
        XCTAssertEqual(forced.cancels, [gesture.id])
        XCTAssertEqual(messages(forced, to: second).first { $0["id"] == .int(9) }?["result"]?["controller"], "self")
        XCTAssertEqual(messages(forced, to: first).first?["params"]?["controller"], "other")
        let stopped = ProtocolError(.notController, "stopped", data: ["interrupted": .bool(true)])
        let done = core.jobFinished(gesture.id, .failure(stopped), now: 11.2)
        XCTAssertEqual(messages(done, to: first).first?["error"]?["data"]?["interrupted"], .bool(true))
        let status = messages(send(second, "status", now: 12), to: second).first?["result"]
        XCTAssertEqual(status?["controller"], "self", "the cut gesture's end does not move control back")
    }

    func testATimerThatFiresAfterTheGestureEndedDoesNothing() {
        let first = connectedSession()
        let second = connectedSession()
        let gesture = send(first, "key_type", ["text": "short"], now: 0).jobs[0]
        _ = send(second, "take_control", now: 1)
        _ = core.jobFinished(gesture.id, .success(.object([:])), now: 2)
        XCTAssertEqual(core.takeoverTimerFired(target: target, now: 11), ServiceCore.Output())
        XCTAssertEqual(core.takeoverTimerFired(target: "nobody:1", now: 11), ServiceCore.Output())
    }

    func testStatusShowsNobodyOnceControlRanOut() {
        let first = connectedSession()
        let gesture = send(first, "key_tap", ["key": "a"], now: 0).jobs[0]
        _ = core.jobFinished(gesture.id, .success(.object([:])), now: 1)
        XCTAssertEqual(messages(send(first, "status", now: 20), to: first).first?["result"]?["controller"], "self")
        XCTAssertEqual(messages(send(first, "status", now: 31), to: first).first?["result"]?["controller"], "none")
    }

    func testAWaitingTakerThatLeavesIsNotAnswered() {
        let first = connectedSession()
        let second = connectedSession()
        let job = send(first, "key_type", ["text": "long"], now: 0).jobs[0]
        _ = send(second, "take_control", now: 1)
        _ = core.sessionClosed(second, now: 2)
        let done = core.jobFinished(job.id, .success(.object([:])), now: 3)
        XCTAssertEqual(messages(done, to: second), [])
        XCTAssertEqual(messages(send(first, "status"), to: first).first?["result"]?["controller"], "self")
    }

    func testAControllerThatLeavesMidGestureHandsOverToTheWaitingTaker() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "key_type", ["text": "long"], now: 0)
        _ = send(second, "take_control", id: 9, now: 1)
        let output = core.sessionClosed(first, now: 2)
        XCTAssertEqual(messages(output, to: second).first { $0["id"] == .int(9) }?["result"]?["controller"], "self")
    }

    func testAJobOfASessionThatLeftIsNotAnswered() {
        let session = connectedSession()
        let job = send(session, "screenshot").jobs[0]
        _ = core.sessionClosed(session, now: 1)
        XCTAssertEqual(core.jobFinished(job.id, .success(.object([:])), now: 2).lines, [])
    }

    func testConfigureChangesTheTimingForEverySessionAndTellsThem() {
        let first = connectedSession()
        let second = connectedSession()
        let output = send(first, "configure", ["click_hold_ms": .int(80), "drag_min_steps": .int(20)])
        let result = messages(output, to: first).first?["result"]
        XCTAssertEqual(result?["changed"], .array(["click_hold_ms", "drag_min_steps"]))
        XCTAssertEqual(result?["timing"]?["click_hold_ms"], .int(80))
        let note = messages(output, to: second).first { $0["method"] == "timing_changed" }
        XCTAssertEqual(note?["params"]?["timing"]?["drag_min_steps"], .int(20))
        let seen = messages(send(second, "get_timing"), to: second).first?["result"]?["timing"]
        XCTAssertEqual(seen?["click_hold_ms"], .int(80))
    }

    func testConfigureIsTheControllersToCall() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "configure", ["click_hold_ms": .int(80)], now: 1)
        let denied = messages(send(second, "configure", ["click_hold_ms": .int(10)], now: 2), to: second).first
        XCTAssertEqual(denied?["error"]?["code"], "not_controller")
    }

    func testConfigureWorksWhileTheTargetIsDown() {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        let result = messages(send(session, "configure", ["reset": .bool(true)]), to: session).first?["result"]
        XCTAssertEqual(result?["changed"], .array(["reset"]))
    }

    func testConfigureRefusesWhatItDoesNotKnowOrCannotSet() {
        let session = connectedSession()
        for params: [String: JSONValue] in [[:], ["max_dimension": .int(800)], ["click_hold_ms": .int(-1)],
                                            ["click_hold_ms": "fast"], ["click_hold_ms": .int(999_999)]] {
            let error = messages(send(session, "configure", params), to: session).first?["error"]
            XCTAssertEqual(error?["code"], "invalid_params", "\(params)")
        }
    }

    func testEverySettingSaysWhatItDoes() {
        for setting in TimingSettings.settings {
            XCTAssertNotEqual(setting.summary, setting.name, setting.name)
            XCTAssertGreaterThan(setting.summary.count, 15, setting.name)
        }
        XCTAssertEqual(Set(TimingSettings.summaries.keys), Set(TimingSettings.settings.map(\.name)))
    }

    func testTheProfileSetsHowLongControlLasts() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7", controlIdle: 120), named: "dev-vm")
        core = ServiceCore(version: "2.0.0") { store }
        let first = connectedSession()
        let second = connectedSession()
        let gesture = send(first, "key_tap", ["key": "a"], now: 0).jobs[0]
        _ = core.jobFinished(gesture.id, .success(.object([:])), now: 1)
        let denied = messages(send(second, "key_tap", ["key": "a"], now: 100), to: second).first?["error"]
        XCTAssertEqual(denied?["code"], "not_controller", "thirty seconds have passed, the profile's 120 have not")
        XCTAssertEqual(send(second, "key_tap", ["key": "a"], now: 122).jobs.count, 1)
        let status = messages(send(first, "status", now: 123), to: first).first?["result"]
        XCTAssertEqual(status?["control_idle"], .int(120))
    }

    func testResetReturnsToTheDefaults() {
        let session = connectedSession()
        _ = send(session, "configure", ["click_hold_ms": .int(500)])
        _ = send(session, "configure", ["reset": .bool(true)])
        let timing = messages(send(session, "get_timing"), to: session).first?["result"]?["timing"]
        XCTAssertEqual(timing?["click_hold_ms"], .int(50))
        XCTAssertEqual(timing?["cursor_crop_radius"], .int(150))
    }
}
