import ClaudeKVMCore
import XCTest

/// What the review before 2.0.0 found in the service, each as the scenario it
/// was found in.
final class ServiceReviewTests: XCTestCase {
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

    private func steps(_ methods: [(String, [String: JSONValue])]) -> [String: JSONValue] {
        ["steps": .array(methods.map { ["method": .string($0.0), "params": .object($0.1)] })]
    }

    // MARK: - Several inputs of one session

    func testControlMovesOnlyWhenTheLastOfSeveralInputsHasFinished() {
        let first = connectedSession()
        let second = connectedSession()
        let typing = send(first, "key_type", ["text": "a long text"], id: 1).jobs[0]
        let click = send(first, "mouse_click", ["x": .int(5), "y": .int(5)], id: 2).jobs[0]

        let asked = send(second, "take_control", id: 7, now: 1)
        XCTAssertEqual(messages(asked, to: second).count, 0, "it waits for the gesture")

        let afterOne = core.jobFinished(click.id, .success(.object([:])), now: 2)
        XCTAssertEqual(
            messages(afterOne, to: second).filter { $0["id"] == .int(7) }.count, 0,
            "one of two inputs finishing is not the end of the gesture"
        )
        let denied = messages(send(second, "key_tap", ["key": "a"], id: 8, now: 3), to: second).first?["error"]
        XCTAssertEqual(denied?["code"], "not_controller")

        let afterBoth = core.jobFinished(typing.id, .success(.object([:])), now: 4)
        let granted = messages(afterBoth, to: second).first { $0["id"] == .int(7) }
        XCTAssertEqual(granted?["result"]?["controller"], "self")
    }

    // MARK: - Queues that only wait and look

    func testAQueueThatOnlyWaitsNeedsNoControl() {
        let controller = connectedSession()
        let observer = connectedSession()
        let held = send(controller, "key_type", ["text": "x"]).jobs[0]

        let waiting = send(observer, "batch", steps([("wait", ["ms": .int(10)])]), id: 3, now: 1)
        XCTAssertEqual(waiting.jobs.count, 1, "an observer may wait while another session controls")
        XCTAssertEqual(messages(waiting, to: observer).count, 0)

        let looking = send(observer, "batch", steps([("set_baseline", [:]), ("diff_check", [:])]), id: 4, now: 1)
        XCTAssertEqual(looking.jobs.count, 1)
        _ = core.jobFinished(held.id, .success(.object([:])), now: 2)
    }

    func testWaitingDoesNotMakeASessionTheController() {
        let first = connectedSession()
        let second = connectedSession()
        let waiting = send(first, "batch", steps([("wait", ["ms": .int(10)])]), now: 0).jobs[0]
        _ = core.jobFinished(waiting.id, .success(.object([:])), now: 1)
        XCTAssertEqual(messages(send(first, "status", now: 1), to: first).first?["result"]?["controller"], "none")
        XCTAssertEqual(send(second, "key_tap", ["key": "a"], now: 2).jobs.count, 1, "the other session is not shut out")
    }

    func testAQueueWithInputStillNeedsControl() {
        let controller = connectedSession()
        let observer = connectedSession()
        _ = send(controller, "key_type", ["text": "x"])
        let mixed = steps([("wait", ["ms": .int(10)]), ("key_tap", ["key": "a"])])
        let refused = messages(send(observer, "batch", mixed, now: 1), to: observer).first?["error"]
        XCTAssertEqual(refused?["code"], "not_controller")
    }

    // MARK: - What a queue may hold

    func testAQueueIsRefusedWholeWhenAStepIsNotAnAction() {
        let session = connectedSession()
        for stranger in ["status", "reconnect", "get_timing", "configure", "batch", "take_control", "attach"] {
            let queue = steps([("mouse_click", ["x": .int(1), "y": .int(1)]), (stranger, [:])])
            let output = send(session, "batch", queue)
            XCTAssertEqual(output.jobs.count, 0, "\(stranger) must not reach the target as a step")
            XCTAssertEqual(messages(output, to: session).first?["error"]?["code"], "invalid_params", stranger)
        }
        XCTAssertEqual(
            messages(send(session, "status"), to: session).first?["result"]?["controller"], "none",
            "a refused queue takes no control"
        )
    }

    // MARK: - Nudge

    func testANudgeLongerThanTheDisplayIsRefused() {
        let session = connectedSession()
        XCTAssertEqual(send(session, "nudge", ["dx": .int(1920), "dy": .int(-1920)]).jobs.count, 1)
        for (dx, dy) in [(1921, 0), (0, -1921), (3_000_000_000, 0), (0, Int.min + 1)] {
            let output = send(session, "nudge", ["dx": .int(dx), "dy": .int(dy)])
            XCTAssertEqual(output.jobs.count, 0, "dx \(dx), dy \(dy)")
            XCTAssertEqual(messages(output, to: session).first?["error"]?["code"], "out_of_bounds")
        }
    }

    // MARK: - Control

    func testAnInvalidConfigureTakesNoControl() {
        let session = connectedSession()
        let refused = messages(send(session, "configure", ["click_hold_ms": .int(99_999)]), to: session).first
        XCTAssertEqual(refused?["error"]?["code"], "invalid_params")
        XCTAssertEqual(messages(send(session, "status"), to: session).first?["result"]?["controller"], "none")
    }

    func testReleasingControlAnswersTheSessionThatWaitedForIt() {
        let first = connectedSession()
        let second = connectedSession()
        _ = send(first, "key_type", ["text": "a long text"])
        XCTAssertEqual(messages(send(second, "take_control", id: 7, now: 1), to: second).count, 0)

        let released = send(first, "release_control", id: 9, now: 2)
        let granted = messages(released, to: second).first { $0["id"] == .int(7) }
        XCTAssertEqual(granted?["result"]?["controller"], "self", "the waiting take_control is answered")
    }

    // MARK: - Why a target is not connected

    func testAFailureWithoutACodeOfItsOwnSaysWhatHappened() {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        let wording = "The password of profile 'dev-vm' could not be used: the keychain is locked."
        let failed = core.connectFailed(target: target, .other(wording))
        let note = messages(failed, to: session).first?["params"]
        XCTAssertEqual(note?["reason"], "internal")
        XCTAssertEqual(note?["reason_detail"]?.stringValue, wording)
        let status = messages(send(session, "status"), to: session).first?["result"]
        XCTAssertEqual(status?["reason_detail"]?.stringValue, wording)
    }

    func testAFailureWithACodeCarriesNoWordingOfItsOwn() {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        let note = messages(core.connectFailed(target: target, .timeout), to: session).first?["params"]
        XCTAssertEqual(note?["reason"], "timeout")
        XCTAssertEqual(note?["reason_detail"], .null)
        XCTAssertNil(ConnectFailure.timeout.detail)
        XCTAssertNil(ConnectFailure.other("").detail)
    }
}
