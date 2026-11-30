import ClaudeKVMCore
import XCTest

/// Tool calls: scaling, the queue, control, and what errors say.
final class MCPSessionToolTests: MCPSessionTestCase {
    // MARK: - Scaling

    func testAScreenshotAsksForTheSessionsSize() {
        ready()
        let request = toService(call("vnc_command", ["action": "screenshot"])).first
        XCTAssertEqual(request?["method"], "screenshot")
        XCTAssertEqual(request?["params"]?["max_dimension"], .int(1280))
        let reply = toClient(answer(request, ["image": "QUJD", "width": .int(1280), "height": .int(800)])).first
        let content = reply?["result"]?["content"]?.arrayValue ?? []
        XCTAssertEqual(content.first?["type"], "image")
        XCTAssertEqual(content.first?["data"], "QUJD")
        XCTAssertEqual(content.first?["mimeType"], "image/png")
        XCTAssertEqual(content.last?["text"], "display: 1280×800")
    }

    func testAClickIsSentInNativePixels() {
        ready()
        let params: JSONValue = ["action": "mouse_click", "x": .int(640), "y": .int(400), "button": "right"]
        let request = toService(call("vnc_command", params)).first
        XCTAssertEqual(request?["method"], "mouse_click")
        XCTAssertEqual(request?["params"]?["x"], .int(1280))
        XCTAssertEqual(request?["params"]?["y"], .int(800))
        XCTAssertEqual(request?["params"]?["button"], "right")
        XCTAssertEqual(text(toClient(answer(request, [:])).first), "OK")
    }

    func testAPointOutsideTheViewNeverReachesTheService() {
        ready()
        let effects = call("vnc_command", ["action": "mouse_click", "x": .int(1280), "y": .int(10)])
        XCTAssertEqual(toService(effects), [])
        XCTAssertTrue(text(toClient(effects).first).contains("outside the 1280×800 display"))
        let missing = call("vnc_command", ["action": "mouse_click", "x": .int(5)])
        XCTAssertTrue(text(toClient(missing).first).contains("x and y are required"))
    }

    func testADragAndANudgeAreScaledToo() {
        ready()
        let drag: JSONValue = ["action": "mouse_drag", "x": .int(10), "y": .int(10), "toX": .int(100), "toY": .int(50)]
        let dragged = toService(call("vnc_command", drag)).first?["params"]
        XCTAssertEqual(dragged?["toX"], .int(200))
        XCTAssertEqual(dragged?["toY"], .int(100))
        let nudge = toService(call("vnc_command", ["action": "nudge", "dx": .int(-5), "dy": .int(3)])).first
        XCTAssertEqual(nudge?["params"]?["dx"], .int(-10))
        XCTAssertEqual(nudge?["params"]?["dy"], .int(6))
        XCTAssertEqual(text(toClient(answer(nudge, ["x": .int(1270), "y": .int(806)])).first), "OK\ncursor: (635, 403)")
    }

    func testTextBoxesComeBackInTheView() {
        ready()
        let request = toService(call("vnc_command", ["action": "detect_elements"])).first
        let element: JSONValue = [
            "text": "Tamam", "x": .int(200), "y": .int(100), "w": .int(80), "h": .int(40), "confidence": .double(1)
        ]
        let found = JSONValue.parse(text(toClient(answer(request, ["elements": .array([element])])).first))
        XCTAssertEqual(found?.arrayValue?.first?["x"], .int(100))
        XCTAssertEqual(found?.arrayValue?.first?["w"], .int(40))
        XCTAssertEqual(found?.arrayValue?.first?["text"], "Tamam")
    }

    func testMaxDimensionIsThisSessionsAndNeverReachesTheService() {
        ready()
        let request = toService(call("configure", ["max_dimension": .int(800)])).first
        XCTAssertEqual(request?["method"], "get_timing")
        let effects = answer(request, ["timing": ["click_hold_ms": .int(50)]])
        XCTAssertTrue(text(toClient(effects).first).contains("Changed: max_dimension"))
        XCTAssertTrue(text(toClient(effects).first).contains("display: 800×500"))
        XCTAssertEqual(toClient(effects).last?["method"], "notifications/tools/list_changed")
        XCTAssertEqual(session.view?.scaled, DisplaySize(width: 800, height: 500))
        let click = toService(call("vnc_command", ["action": "mouse_click", "x": .int(400), "y": .int(250)])).first
        XCTAssertEqual(click?["params"]?["x"], .int(1280))
        XCTAssertTrue(text(toClient(call("configure", ["max_dimension": .int(10)])).first).contains("320 to 8192"))
    }

    func testTimingGoesToTheService() {
        ready()
        let request = toService(call("configure", ["click_hold_ms": .int(80), "max_dimension": .int(1000)])).first
        XCTAssertEqual(request?["method"], "configure")
        XCTAssertEqual(request?["params"], ["click_hold_ms": .int(80)])
    }

    func testANewDisplaySizeChangesTheViewAndTellsTheClient() {
        ready()
        let note: JSONValue = ["method": "display_changed", "params": ["width": .int(1920), "height": .int(1080)]]
        let effects = session.service(line: note.line())
        XCTAssertEqual(toClient(effects).first?["method"], "notifications/tools/list_changed")
        XCTAssertEqual(session.view?.scaled, DisplaySize(width: 1280, height: 720))
        let tools = toClient(client("tools/list")).first?["result"]?["tools"]?.arrayValue
        XCTAssertEqual(tools?.first?["description"]?.stringValue?.contains("Display: 1280×720px."), true)
    }

    // MARK: - Queue, control, errors

    func testAQueueBecomesOneBatchAndReportsEachStep() {
        ready()
        let actions: JSONValue = .array([
            ["action": "mouse_click", "x": .int(10), "y": .int(20)],
            ["action": "key_type", "text": "merhaba"], ["action": "wait"]
        ])
        let request = toService(call("action_queue", ["actions": actions])).first
        XCTAssertEqual(request?["method"], "batch")
        let steps = request?["params"]?["steps"]?.arrayValue
        XCTAssertEqual(steps?.map { $0["method"] }, ["mouse_click", "key_type", "wait"])
        XCTAssertEqual(steps?.first?["params"]?["x"], .int(20))
        XCTAssertEqual(steps?.last?["params"]?["ms"], .int(500))
        let failed: JSONValue = [
            "error": ["code": "not_connected", "message": "lost", "data": ["state": "reconnecting"]]
        ]
        let reply = toClient(answer(request, ["steps": .array([["result": [:]], failed])])).first
        XCTAssertEqual(reply?["result"]?["isError"], .bool(true))
        XCTAssertTrue(text(reply).hasPrefix("1. mouse_click: OK\n2. key_type: Error:"))
        XCTAssertTrue(text(reply).hasSuffix("Stopped: 1 action(s) not run."))
    }

    func testWhatTheTargetDidInsteadIsPassedOn() {
        ready()
        let note: JSONValue = ["note": "typed: this target does not accept a pasted clipboard"]
        let single = toService(call("vnc_command", ["action": "paste", "text": "merhaba"])).first
        let reply = text(toClient(answer(single, note)).first)
        XCTAssertEqual(reply, "OK (typed: this target does not accept a pasted clipboard)")
        let actions: JSONValue = .array([["action": "paste", "text": "a"], ["action": "diff_check"]])
        let queue = toService(call("action_queue", ["actions": actions])).first
        let steps: JSONValue = .array([["result": note], ["result": ["changed": .bool(true)]]])
        let lines = text(toClient(answer(queue, ["steps": steps])).first)
        XCTAssertTrue(lines.hasPrefix("1. paste: OK (typed:"))
        XCTAssertTrue(lines.hasSuffix("2. diff_check: changeDetected: true"))
    }

    func testAQueueWithABadActionIsRefusedWholeAndNamesIt() {
        ready()
        let actions: JSONValue = .array([
            ["action": "mouse_click", "x": .int(10), "y": .int(20)],
            ["action": "mouse_click", "x": .int(9999), "y": .int(1)]
        ])
        let effects = call("action_queue", ["actions": actions])
        XCTAssertEqual(toService(effects), [])
        XCTAssertTrue(text(toClient(effects).first).hasPrefix("Action 2 (mouse_click):"))
        let screenshot = call("action_queue", ["actions": .array([["action": "screenshot"]])])
        XCTAssertTrue(text(toClient(screenshot).first).contains("not an action of action_queue"))
    }

    func testBeingDeniedControlSaysHowToTakeIt() {
        ready()
        let request = toService(call("vnc_command", ["action": "key_tap", "key": "a"])).first
        let reply = toClient(refuse(request, "not_controller", ["idle_ms": .int(4200)])).first
        XCTAssertEqual(reply?["result"]?["isError"], .bool(true))
        XCTAssertTrue(text(reply).contains("4 s ago"))
        XCTAssertTrue(text(reply).contains("take_control"))
    }

    func testADenialDuringAGestureSaysSo() {
        ready()
        let request = toService(call("vnc_command", ["action": "key_tap", "key": "a"])).first
        let data: JSONValue = ["idle_ms": .int(77_000), "busy": .bool(true)]
        let reply = text(toClient(refuse(request, "not_controller", data)).first)
        XCTAssertTrue(reply.contains("in the middle of a gesture"))
        XCTAssertFalse(reply.contains("77 s ago"))
    }

    func testAGestureThatWasCutIsTold() {
        ready()
        let request = toService(call("vnc_command", ["action": "key_type", "text": "long"])).first
        let error: JSONValue = [
            "code": "not_controller", "message": "Another session took control before this finished; it was stopped.",
            "data": ["interrupted": .bool(true)]
        ]
        let answer: JSONValue = ["id": request?["id"] ?? .null, "error": error]
        let reply = toClient(session.service(line: answer.line()))
        XCTAssertTrue(text(reply.first).contains("it was stopped"))
        XCTAssertFalse(text(reply.first).contains("take_control"))
    }

    func testARefusedPasswordSaysHowToCorrectIt() {
        ready()
        let request = toService(call("vnc_command", ["action": "screenshot"])).first
        XCTAssertTrue(text(toClient(refuse(request, "auth_failed")).first).contains("profile set dev-vm --password"))
    }

    func testStatusExplainsWhyTheTargetIsDown() {
        var status = connected
        if case .object(var members) = status {
            members["state"] = "reconnecting"
            members["display"] = .null
            members["reason"] = "local_network_denied"
            members["retry_in_ms"] = .int(4000)
            members["controller"] = "other"
            status = .object(members)
        }
        let request = toService(attach(after: call("status"), status: status)).first
        let message = text(toClient(answer(request, status)).first)
        XCTAssertTrue(message.contains("state: reconnecting"))
        XCTAssertTrue(message.contains("Local Network"))
        XCTAssertTrue(message.contains("next attempt in: 4 s"))
        XCTAssertTrue(message.contains("another session"))
        XCTAssertFalse(message.contains("display:"))
    }

    func testStateChangesAreFollowed() {
        ready()
        let lost: JSONValue = [
            "method": "state_changed", "params": ["state": "reconnecting", "reason": "not_connected"]
        ]
        _ = session.service(line: lost.line())
        let request = toService(call("status")).first
        var status = connected
        if case .object(var members) = status {
            members["state"] = "reconnecting"
            members["display"] = .null
            status = .object(members)
        }
        let message = text(toClient(answer(request, status)).first)
        XCTAssertTrue(message.contains("state: reconnecting"))
        XCTAssertTrue(message.contains("display: 1280×800"), "the view is kept through an outage")
        XCTAssertTrue(message.contains("next attempt: under way"), "no delay is given while an attempt runs")
    }

    func testANudgeTooLargeToScaleIsRefusedBeforeItIsScaled() {
        ready()
        for (dx, dy) in [(Int.max, 0), (0, Int.min + 1), (1281, 0)] {
            let effects = call("vnc_command", ["action": "nudge", "dx": .int(dx), "dy": .int(dy)])
            XCTAssertEqual(toService(effects).count, 0)
            XCTAssertTrue(text(toClient(effects).first).contains("from -1280 to 1280"))
        }
    }

    func testStatusSaysInWordsWhatHasNoCode() {
        var status = connected
        if case .object(var members) = status {
            members["state"] = "reconnecting"
            members["reason"] = "internal"
            members["reason_detail"] = "The password of profile 'dev-vm' could not be used: the keychain is locked."
            status = .object(members)
        }
        let request = toService(attach(after: call("status"), status: status)).first
        let message = text(toClient(answer(request, status)).first)
        XCTAssertTrue(message.contains("reason: The password of profile 'dev-vm' could not be used"))
        XCTAssertFalse(message.contains("reason: internal"))
    }
}
