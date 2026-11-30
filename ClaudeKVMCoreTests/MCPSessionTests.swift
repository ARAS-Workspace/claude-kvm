import ClaudeKVMCore
import XCTest

/// The session's own life: MCP itself, and reaching the service.
final class MCPSessionTests: MCPSessionTestCase {
    // MARK: - MCP

    func testInitializeNeedsNoService() {
        let reply = toClient(client("initialize", ["protocolVersion": "2025-06-18"])).first?["result"]
        XCTAssertEqual(reply?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(reply?["serverInfo"]?["name"], "claude-kvm")
        XCTAssertEqual(reply?["capabilities"]?["tools"]?["listChanged"], .bool(true))
    }

    func testTheToolsAreListedBeforeTheTargetIsKnown() {
        let tools = toClient(client("tools/list")).first?["result"]?["tools"]?.arrayValue ?? []
        XCTAssertEqual(
            tools.compactMap { $0["name"]?.stringValue },
            ["vnc_command", "action_queue", "status", "reconnect", "take_control", "configure"]
        )
        XCTAssertEqual(tools.first?["description"]?.stringValue?.contains("known once the target is connected"), true)
        XCTAssertNil(tools.first { $0["name"] == "task_complete" })
    }

    func testNotificationsAndUnknownMethods() {
        XCTAssertEqual(client("notifications/cancelled", id: nil), [])
        XCTAssertEqual(toClient(client("resources/list")).first?["error"]?["code"], .int(-32601))
        XCTAssertEqual(toClient(session.client(line: "{nope")).first?["error"]?["code"], .int(-32700))
        XCTAssertEqual(toClient(call("task_complete")).first?["error"]?["code"], .int(-32602))
    }

    // MARK: - Reaching the service

    func testTheSessionAttachesAsSoonAsTheClientIsReady() {
        XCTAssertEqual(client("initialize", ["protocolVersion": "2025-06-18"]).count, 1)
        let effects = attach(after: client("notifications/initialized", id: nil))
        XCTAssertEqual(toClient(effects).first?["method"], "notifications/tools/list_changed")
        XCTAssertEqual(toService(effects), [])
        XCTAssertEqual(session.view?.scaled, DisplaySize(width: 1280, height: 800))
        XCTAssertEqual(toService(call("status")).first?["method"], "status", "no second connect")
        XCTAssertEqual(client("notifications/initialized", id: nil), [])
    }

    func testAnAbsentServiceAtStartupIsNotAnErrorUntilAToolIsCalled() {
        XCTAssertEqual(client("notifications/initialized", id: nil), [.connect])
        XCTAssertEqual(session.serviceUnavailable(), [.retry(after: 1)], "nothing is told to the client")
        XCTAssertEqual(call("status"), [.connect])
        XCTAssertTrue(text(toClient(session.serviceUnavailable()).first).contains("claude-kvm-daemon serve"))
    }

    func testASessionKeepsLookingForTheServiceWithLongerPauses() {
        XCTAssertEqual(client("notifications/initialized", id: nil), [.connect])
        var delays: [TimeInterval] = []
        for _ in 0..<7 {
            guard case .retry(let delay)? = session.serviceUnavailable().last else { return XCTFail("no retry") }
            delays.append(delay)
            XCTAssertEqual(session.retryTimerFired(), [.connect])
        }
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30])
    }

    func testALostServiceIsFoundAgainWithoutAToolCall() {
        ready()
        let effects = session.serviceClosed()
        XCTAssertEqual(effects.last, .retry(after: 1))
        XCTAssertEqual(session.retryTimerFired(), [.connect])
        let hello = toService(session.serviceConnected()).first
        let attach = toService(answer(hello, [:])).first
        XCTAssertEqual(attach?["method"], "attach")
        _ = answer(attach, connected)
        XCTAssertEqual(toService(call("status")).first?["method"], "status", "attached again, no connect needed")
        guard case .retry(let next)? = session.serviceClosed().last else { return XCTFail("no retry") }
        XCTAssertEqual(next, 1, "the pauses start over once attached")
    }

    func testATimerThatFiresAfterTheSessionReconnectedDoesNothing() {
        ready()
        _ = session.serviceClosed()
        XCTAssertEqual(call("status"), [.connect])
        XCTAssertEqual(session.retryTimerFired(), [])
    }

    func testOnlyOneRetryIsPendingAtATime() {
        ready()
        XCTAssertEqual(session.serviceClosed().last, .retry(after: 1))
        XCTAssertEqual(session.serviceUnavailable(), [])
    }

    func testACallThatArrivesWhileTheStartupAttachRunsWaitsForIt() {
        XCTAssertEqual(client("notifications/initialized", id: nil), [.connect])
        XCTAssertEqual(call("status", id: 4), [])
        let hello = toService(session.serviceConnected()).first
        let attach = toService(answer(hello, [:])).first
        XCTAssertEqual(toService(answer(attach, connected)).first?["method"], "status")
    }

    func testTheFirstToolCallConnectsAndIsAnsweredAfterAttach() {
        let effects = attach(after: call("status", id: 7))
        let request = toService(effects).first
        XCTAssertEqual(request?["method"], "status")
        let reply = toClient(answer(request, connected)).first
        XCTAssertEqual(reply?["id"], .int(7))
        XCTAssertTrue(text(reply).contains("state: connected"))
        XCTAssertTrue(text(reply).contains("display: 1280×800 (native 2560×1600)"))
    }

    func testCallsThatArriveWhileConnectingWaitTheirTurn() {
        let first = call("status", id: 1)
        XCTAssertEqual(call("take_control", id: 2), [])
        let sent = toService(attach(after: first))
        XCTAssertEqual(sent.map { $0["method"] }, ["status", "take_control"])
    }

    func testAServiceThatIsNotRunningIsExplained() {
        XCTAssertEqual(call("status"), [.connect])
        let reply = toClient(session.serviceUnavailable()).first
        XCTAssertEqual(reply?["result"]?["isError"], .bool(true))
        XCTAssertTrue(text(reply).contains("claude-kvm-daemon serve"))
        XCTAssertEqual(call("status"), [.connect])
    }

    func testAMissingProfileNamesTheCommandThatCreatesIt() {
        XCTAssertEqual(call("status"), [.connect])
        let hello = toService(session.serviceConnected()).first
        let attach = toService(answer(hello, [:])).first
        let reply = toClient(refuse(attach, "unknown_profile")).first
        XCTAssertTrue(text(reply).contains("claude-kvm-daemon profile add dev-vm"))
        let again = toService(call("status")).first
        XCTAssertEqual(again?["method"], "attach")
    }

    func testASessionThatNamesNoProfileNeverReachesTheService() {
        session = MCPSession(version: "2.0.0", environment: [:])
        _ = session.client(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertEqual(session.client(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), [])
        let effects = call("status")
        XCTAssertEqual(toService(effects).count, 0)
        XCTAssertFalse(effects.contains(.connect))
        let reply = toClient(effects).first
        XCTAssertEqual(reply?["result"]?["isError"], .bool(true))
        XCTAssertTrue(text(reply).contains("names no profile"))
    }

    func testLegacyVariablesAreTurnedIntoTheCommand() {
        session = MCPSession(version: "2.0.0", environment: ["VNC_HOST": "192.168.64.7", "VNC_PASSWORD": "hunter2"])
        let message = text(toClient(call("status")).first)
        XCTAssertTrue(message.contains("profile add <name> --host 192.168.64.7"))
        XCTAssertTrue(message.contains("set CLAUDE_KVM_PROFILE=<name>"))
        XCTAssertFalse(message.contains("hunter2"))
    }

    func testALostServiceFailsWhatWasInFlightAndTheNextCallReconnects() {
        ready()
        _ = call("vnc_command", ["action": "screenshot"], id: 5)
        let reply = toClient(session.serviceClosed()).first
        XCTAssertEqual(reply?["id"], .int(5))
        XCTAssertEqual(reply?["result"]?["isError"], .bool(true))
        XCTAssertEqual(call("status"), [.connect])
    }
}
