import ClaudeKVMCore
import XCTest

final class ServiceCoreTests: XCTestCase {
    private let devVM = "emre@192.168.64.7:5900"
    private var core = ServiceCore(version: "0") { throw ProfileError.notFound("") }

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7", username: "emre"), named: "dev-vm")
        try store.add(Profile(host: "192.168.64.7", username: "emre", maxDimension: 800), named: "dev-vm-small")
        try store.add(Profile(host: "10.0.0.12", idleTimeout: 0), named: "ci-mac")
        core = ServiceCore(version: "2.0.0") { store }
    }

    private func send(
        _ session: ServiceCore.Session, _ method: String, _ params: [String: JSONValue] = [:], now: TimeInterval = 0
    ) -> ServiceCore.Output {
        let line = JSONValue.object(["id": .int(1), "method": .string(method), "params": .object(params)]).line()
        return core.handle(line: line, from: session, now: now)
    }

    private func reply(_ output: ServiceCore.Output, to session: ServiceCore.Session) -> JSONValue {
        let line = output.lines.last { $0.session == session && JSONValue.parse($0.text)?["id"] != nil }
        return line.flatMap { JSONValue.parse($0.text) } ?? .null
    }

    private func notifications(_ output: ServiceCore.Output, to session: ServiceCore.Session) -> [JSONValue] {
        output.lines.filter { $0.session == session }.compactMap { JSONValue.parse($0.text) }.filter { $0["id"] == nil }
    }

    /// The target is up, with a 1920×1080 display.
    private func connect() {
        _ = core.connectSucceeded(target: devVM, width: 1920, height: 1080)
    }

    /// The executor reports every job so far as done.
    private func finishJobs(_ output: ServiceCore.Output, now: TimeInterval) {
        for job in output.jobs { _ = core.jobFinished(job.id, .success(.object([:])), now: now) }
    }

    private func attached(_ profile: String = "dev-vm") -> ServiceCore.Session {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": .string(profile)])
        return session
    }

    func testHelloAnswersWithProtocolAndVersion() {
        let session = core.sessionOpened()
        let result = reply(send(session, "hello", ["protocol": .int(2)]), to: session)["result"]
        XCTAssertEqual(result?["protocol"], .int(2))
        XCTAssertEqual(result?["version"], "2.0.0")
    }

    func testAnotherProtocolIsAnsweredAndTheSessionClosed() {
        let session = core.sessionOpened()
        let output = send(session, "hello", ["protocol": .int(1)])
        XCTAssertEqual(reply(output, to: session)["error"]?["code"], "protocol_mismatch")
        XCTAssertEqual(output.closes, [session])
    }

    func testAttachAnswersAtOnceWithTheStatusAndStartsTheConnection() {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        let output = send(session, "attach", ["profile": "dev-vm"])
        let status = reply(output, to: session)["result"]
        XCTAssertEqual(status?["profile"], "dev-vm")
        XCTAssertEqual(status?["target"], "emre@192.168.64.7:5900")
        XCTAssertEqual(status?["state"], "connecting")
        XCTAssertEqual(status?["display"], .null)
        XCTAssertEqual(status?["controller"], "none")
        XCTAssertEqual(status?["sessions"], .int(1))
        XCTAssertEqual(output.actions, [.init(target: devVM, action: .connect)])
    }

    func testAnUnknownProfileIsNamedAndTheSessionMayTryAnother() {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        let error = reply(send(session, "attach", ["profile": "nope"]), to: session)["error"]
        XCTAssertEqual(error?["code"], "unknown_profile")
        XCTAssertEqual(error?["data"]?["profile"], "nope")
        XCTAssertNotNil(reply(send(session, "attach", ["profile": "dev-vm"]), to: session)["result"])
    }

    func testTwoSessionsOnOneTargetShareTheConnection() {
        _ = attached()
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        let output = send(session, "attach", ["profile": "dev-vm"])
        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(reply(output, to: session)["result"]?["sessions"], .int(2))
        XCTAssertEqual(core.targetNames, ["emre@192.168.64.7:5900"])
    }

    func testTwoProfilesOfOneTargetShareItToo() {
        _ = attached("dev-vm")
        _ = attached("dev-vm-small")
        XCTAssertEqual(core.targetNames, ["emre@192.168.64.7:5900"])
    }

    func testDifferentTargetsAreSeparate() {
        _ = attached("dev-vm")
        _ = attached("ci-mac")
        XCTAssertEqual(core.targetNames, ["10.0.0.12:5900", "emre@192.168.64.7:5900"])
    }

    func testRequestsThatActOnTheTargetAnswerNotConnected() {
        let session = attached()
        let error = reply(send(session, "screenshot"), to: session)["error"]
        XCTAssertEqual(error?["code"], "not_connected")
        XCTAssertEqual(error?["data"]?["state"], "connecting")
    }

    func testInputToATargetThatIsDownDoesNotTakeControl() {
        let first = attached()
        let output = send(first, "key_tap", ["key": "a"])
        XCTAssertEqual(reply(output, to: first)["error"]?["code"], "not_connected")
        XCTAssertEqual(reply(send(first, "status"), to: first)["result"]?["controller"], "none")
    }

    func testTheFirstSessionToSendInputControlsTheTarget() {
        let first = attached()
        let second = attached()
        connect()
        let output = send(first, "mouse_click", ["x": .int(5), "y": .int(5)], now: 1)
        XCTAssertEqual(output.jobs.map(\.method), [.mouseClick])
        XCTAssertEqual(notifications(output, to: second).first?["params"]?["controller"], "other")
        XCTAssertEqual(reply(send(first, "status"), to: first)["result"]?["controller"], "self")
        let denied = reply(send(second, "key_tap", ["key": "a"], now: 3), to: second)["error"]
        XCTAssertEqual(denied?["code"], "not_controller")
        XCTAssertEqual(denied?["data"]?["idle_ms"], .int(2000))
    }

    func testReadingNeverTakesControl() {
        let first = attached()
        connect()
        XCTAssertEqual(send(first, "screenshot").jobs.count, 1)
        _ = send(first, "status")
        XCTAssertEqual(reply(send(first, "status"), to: first)["result"]?["controller"], "none")
    }

    func testTakeControlMovesItAndTellsTheOthers() {
        let first = attached()
        let second = attached()
        connect()
        finishJobs(send(first, "key_tap", ["key": "a"], now: 1), now: 1.5)
        let output = send(second, "take_control", now: 2)
        XCTAssertEqual(reply(output, to: second)["result"]?["controller"], "self")
        XCTAssertEqual(notifications(output, to: first).first?["method"], "control_changed")
        XCTAssertEqual(notifications(output, to: first).first?["params"]?["controller"], "other")
        let denied = reply(send(first, "key_tap", ["key": "a"], now: 3), to: first)["error"]
        XCTAssertEqual(denied?["code"], "not_controller")
    }

    func testReleaseControlFreesTheTarget() {
        let first = attached()
        let second = attached()
        connect()
        finishJobs(send(first, "key_tap", ["key": "a"], now: 1), now: 1.5)
        let output = send(first, "release_control", now: 2)
        XCTAssertEqual(reply(output, to: first)["result"]?["controller"], "none")
        XCTAssertEqual(notifications(output, to: second).first?["params"]?["controller"], "none")
    }

    func testAControllerThatLeavesFreesTheTargetForTheOthers() {
        let first = attached()
        let second = attached()
        connect()
        finishJobs(send(first, "key_tap", ["key": "a"], now: 1), now: 1.5)
        let output = core.sessionClosed(first, now: 2)
        XCTAssertEqual(notifications(output, to: second).first?["params"]?["controller"], "none")
        XCTAssertEqual(reply(send(second, "status"), to: second)["result"]?["sessions"], .int(1))
        XCTAssertEqual(core.sessionCount, 1)
    }

    func testTheLastSessionLeavingStartsTheIdleTimer() {
        let session = attached()
        let output = send(session, "detach")
        XCTAssertEqual(reply(output, to: session)["result"], .object([:]))
        XCTAssertEqual(output.actions, [.init(target: devVM, action: .scheduleIdleClose(after: 60))])
        XCTAssertEqual(core.targetNames, ["emre@192.168.64.7:5900"])
    }

    func testATargetWithNoIdleTimeIsForgottenAtOnce() {
        let session = attached("ci-mac")
        let output = core.sessionClosed(session, now: 1)
        XCTAssertEqual(output.actions, [.init(target: "10.0.0.12:5900", action: .disconnect)])
        XCTAssertEqual(core.targetNames, [])
    }

    func testAReattachWithinTheIdleTimeCancelsTheClose() {
        let session = attached()
        _ = send(session, "detach")
        let output = send(session, "attach", ["profile": "dev-vm"])
        XCTAssertEqual(output.actions, [.init(target: devVM, action: .cancelIdleClose)])
    }

    func testGarbageIsAnsweredAndTheSessionGoesOn() {
        let session = attached()
        let output = core.handle(line: "not json", from: session, now: 0)
        XCTAssertEqual(JSONValue.parse(output.lines[0].text)?["error"]?["code"], "invalid_request")
        XCTAssertNotNil(reply(send(session, "status"), to: session)["result"])
    }

    func testAProfileAddedWhileTheServiceRunsIsFound() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        core = ServiceCore(version: "2.0.0") { try ProfileStore(url: url) }
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        let missing = reply(send(session, "attach", ["profile": "late"]), to: session)["error"]
        XCTAssertEqual(missing?["code"], "unknown_profile")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "10.1.1.1"), named: "late")
        try store.save()
        let found = reply(send(session, "attach", ["profile": "late"]), to: session)["result"]
        XCTAssertEqual(found?["target"], "10.1.1.1:5900")
    }

    func testLinesFromAClosedSessionAreIgnored() {
        let session = attached()
        _ = core.sessionClosed(session, now: 0)
        XCTAssertEqual(send(session, "status"), ServiceCore.Output())
    }
}
