import ClaudeKVMCore
import XCTest

/// The service as the connection layer sees it: actions out, outcomes in.
final class ServiceConnectionTests: XCTestCase {
    private let target = "emre@192.168.64.7:5900"
    private var core = ServiceCore(version: "0") { throw ProfileError.notFound("") }

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ckvm-\(UUID().uuidString).json")
        var store = try ProfileStore(url: url)
        try store.add(Profile(host: "192.168.64.7", username: "emre", connectTimeout: 3), named: "dev-vm")
        core = ServiceCore(version: "2.0.0") { store }
    }

    private func send(
        _ session: ServiceCore.Session, _ method: String, _ params: [String: JSONValue] = [:]
    ) -> JSONValue {
        let line = JSONValue.object(["id": .int(1), "method": .string(method), "params": .object(params)]).line()
        let output = core.handle(line: line, from: session, now: 0)
        return output.lines.last.flatMap { JSONValue.parse($0.text) } ?? .null
    }

    private func attached() -> ServiceCore.Session {
        let session = core.sessionOpened()
        _ = send(session, "hello", ["protocol": .int(2)])
        _ = send(session, "attach", ["profile": "dev-vm"])
        return session
    }

    private func notes(_ output: ServiceCore.Output, to session: ServiceCore.Session) -> [JSONValue] {
        output.lines.filter { $0.session == session }.compactMap { JSONValue.parse($0.text) }
    }

    func testTheConnectionLayerLearnsTheProfileOfATarget() {
        _ = attached()
        XCTAssertEqual(core.profile(of: target)?.name, "dev-vm")
        XCTAssertEqual(core.profile(of: target)?.profile.connectTimeout, 3)
        XCTAssertNil(core.profile(of: "nobody:1"))
    }

    func testASuccessfulConnectionIsAnnouncedWithItsDisplay() {
        let session = attached()
        let output = core.connectSucceeded(target: target, width: 1869, height: 1168)
        let note = notes(output, to: session).first
        XCTAssertEqual(note?["method"], "state_changed")
        XCTAssertEqual(note?["params"]?["state"], "connected")
        XCTAssertEqual(note?["params"]?["display"]?["width"], .int(1869))
        let status = send(session, "status")["result"]
        XCTAssertEqual(status?["state"], "connected")
        XCTAssertEqual(status?["display"]?["height"], .int(1168))
    }

    func testAFailedAttemptSchedulesTheNextAndSaysWhy() {
        let session = attached()
        let output = core.connectFailed(target: target, .localNetworkDenied)
        XCTAssertEqual(output.actions, [.init(target: target, action: .scheduleRetry(after: 1))])
        let params = notes(output, to: session).first?["params"]
        XCTAssertEqual(params?["state"], "reconnecting")
        XCTAssertEqual(params?["reason"], "local_network_denied")
        XCTAssertEqual(params?["retry_in_ms"], .int(1000))
    }

    func testTheRetryTimerStartsTheNextAttempt() {
        let session = attached()
        _ = core.connectFailed(target: target, .unreachable)
        let output = core.retryTimerFired(target: target)
        XCTAssertEqual(output.actions, [.init(target: target, action: .connect)])
        // A retry is not a first connection: it is still "reconnecting".
        let params = notes(output, to: session).first?["params"]
        XCTAssertEqual(params?["state"], "reconnecting")
        XCTAssertEqual(params?["retry_in_ms"], .null)
    }

    func testARefusedPasswordStopsAndIsReported() {
        let session = attached()
        let output = core.connectFailed(target: target, .authentication)
        XCTAssertEqual(output.actions, [])
        XCTAssertEqual(notes(output, to: session).first?["params"]?["state"], "auth_failed")
        XCTAssertEqual(send(session, "screenshot")["error"]?["code"], "auth_failed")
        XCTAssertEqual(send(session, "status")["result"]?["reason"], "auth_failed")
    }

    func testReconnectLeavesAuthFailed() {
        let session = attached()
        _ = core.connectFailed(target: target, .authentication)
        let line = #"{"id":9,"method":"reconnect"}"#
        let output = core.handle(line: line, from: session, now: 0)
        XCTAssertEqual(output.actions, [.init(target: target, action: .connect)])
    }

    func testALostConnectionIsAnnouncedAndRetried() {
        let session = attached()
        _ = core.connectSucceeded(target: target, width: 1, height: 1)
        let output = core.connectionLost(target: target)
        XCTAssertEqual(output.actions, [.init(target: target, action: .scheduleRetry(after: 1))])
        XCTAssertEqual(notes(output, to: session).first?["params"]?["state"], "reconnecting")
        XCTAssertEqual(send(session, "status")["result"]?["retry_in_ms"], .int(1000))
        // The request itself starts an attempt; the outage is not over.
        let error = send(session, "screenshot")["error"]
        XCTAssertEqual(error?["code"], "not_connected")
        XCTAssertEqual(error?["data"]?["state"], "reconnecting")
        XCTAssertEqual(error?["data"]?["retry_in_ms"], .null)
    }

    func testARequestDuringAnOutageTriesAtOnce() {
        let session = attached()
        _ = core.connectSucceeded(target: target, width: 1, height: 1)
        _ = core.connectionLost(target: target)
        let line = #"{"id":9,"method":"screenshot"}"#
        let output = core.handle(line: line, from: session, now: 0)
        XCTAssertEqual(output.actions.map(\.action), [.cancelRetry, .connect])
    }

    func testEverySessionOfTheTargetIsTold() {
        let first = attached()
        let second = attached()
        let output = core.connectSucceeded(target: target, width: 1, height: 1)
        XCTAssertEqual(notes(output, to: first).count, 1)
        XCTAssertEqual(notes(output, to: second).count, 1)
    }

    func testANewDisplaySizeIsAnnouncedOnce() {
        let session = attached()
        _ = core.connectSucceeded(target: target, width: 1920, height: 1080)
        XCTAssertEqual(core.displayChanged(target: target, width: 1920, height: 1080).lines, [])
        let output = core.displayChanged(target: target, width: 2560, height: 1440)
        XCTAssertEqual(notes(output, to: session).first?["method"], "display_changed")
        XCTAssertEqual(notes(output, to: session).first?["params"]?["width"], .int(2560))
        XCTAssertEqual(send(session, "status")["result"]?["display"]?["width"], .int(2560))
    }

    func testTheIdleTimerClosesAndForgetsTheTarget() {
        let session = attached()
        _ = core.connectSucceeded(target: target, width: 1, height: 1)
        _ = core.sessionClosed(session, now: 0)
        XCTAssertEqual(core.targetNames, [target])
        let output = core.idleTimerFired(target: target)
        XCTAssertEqual(output.actions, [.init(target: target, action: .disconnect)])
        XCTAssertEqual(core.targetNames, [])
    }

    func testOutcomesOfAForgottenTargetAreIgnored() {
        XCTAssertEqual(core.connectSucceeded(target: "nobody:1", width: 1, height: 1), ServiceCore.Output())
        XCTAssertEqual(core.connectionLost(target: "nobody:1"), ServiceCore.Output())
        XCTAssertEqual(core.retryTimerFired(target: "nobody:1"), ServiceCore.Output())
    }

    func testAConnectedTargetHandsRequestsOverAsJobs() {
        let session = attached()
        _ = core.connectSucceeded(target: target, width: 1920, height: 1080)
        let line = #"{"id":7,"method":"screenshot","params":{"max_dimension":1280}}"#
        let output = core.handle(line: line, from: session, now: 0)
        XCTAssertEqual(output.lines, [])
        XCTAssertEqual(output.jobs.first?.target, target)
        XCTAssertEqual(output.jobs.first?.params["max_dimension"], .int(1280))
    }
}
