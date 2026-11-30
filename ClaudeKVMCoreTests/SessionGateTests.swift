import ClaudeKVMCore
import XCTest

final class SessionGateTests: XCTestCase {
    private func request(_ method: String, _ params: [String: JSONValue] = [:]) -> WireRequest {
        WireRequest(id: .int(1), method: method, params: .object(params))
    }

    private func code(_ result: Result<SessionGate.Admission, ProtocolError>) -> ProtocolError.Code? {
        if case .failure(let error) = result { return error.code }
        return nil
    }

    private func attached() -> SessionGate {
        var gate = SessionGate()
        _ = gate.admit(request("hello", ["protocol": .int(2)]))
        _ = gate.admit(request("attach", ["profile": "dev-vm"]))
        return gate
    }

    func testTheHappyPath() throws {
        var gate = SessionGate()
        XCTAssertEqual(try gate.admit(request("hello", ["protocol": .int(2)])).get(), .hello)
        XCTAssertEqual(gate.phase, .greeted)
        XCTAssertEqual(try gate.admit(request("attach", ["profile": "dev-vm"])).get(), .attach(profile: "dev-vm"))
        XCTAssertEqual(gate.phase, .attached(profile: "dev-vm"))
        XCTAssertEqual(try gate.admit(request("screenshot")).get(), .forward(.screenshot))
        XCTAssertEqual(try gate.admit(request("detach")).get(), .detach)
        XCTAssertEqual(gate.phase, .greeted)
    }

    func testTheFirstRequestMustBeHello() {
        var gate = SessionGate()
        XCTAssertEqual(code(gate.admit(request("attach", ["profile": "dev-vm"]))), .notAttached)
        XCTAssertEqual(code(gate.admit(request("nonsense"))), .notAttached)
        XCTAssertEqual(gate.phase, .new)
    }

    func testAnotherProtocolIsAMismatchThatNamesOurs() {
        var gate = SessionGate()
        for params in [["protocol": JSONValue.int(1)], ["protocol": .int(3)], [:], ["protocol": "2"]] {
            guard case .failure(let error) = gate.admit(request("hello", params)) else { return XCTFail("admitted") }
            XCTAssertEqual(error.code, .protocolMismatch)
            XCTAssertEqual(error.data["protocol"], .int(2))
        }
        XCTAssertEqual(gate.phase, .new)
    }

    func testNothingWorksBeforeAttach() {
        var gate = SessionGate()
        _ = gate.admit(request("hello", ["protocol": .int(2)]))
        XCTAssertEqual(code(gate.admit(request("screenshot"))), .notAttached)
        XCTAssertEqual(code(gate.admit(request("detach"))), .notAttached)
        XCTAssertEqual(code(gate.admit(request("status"))), .notAttached)
    }

    func testAttachNeedsAProfileName() {
        var gate = SessionGate()
        _ = gate.admit(request("hello", ["protocol": .int(2)]))
        XCTAssertEqual(code(gate.admit(request("attach"))), .invalidParams)
        XCTAssertEqual(code(gate.admit(request("attach", ["profile": ""]))), .invalidParams)
        XCTAssertEqual(code(gate.admit(request("attach", ["profile": .int(1)]))), .invalidParams)
        XCTAssertEqual(gate.phase, .greeted)
    }

    func testASessionAttachesToOneProfile() {
        var gate = attached()
        XCTAssertEqual(code(gate.admit(request("attach", ["profile": "other"]))), .alreadyAttached)
        XCTAssertEqual(gate.phase, .attached(profile: "dev-vm"))
    }

    func testAnUnknownProfileSendsTheSessionBackToGreeted() throws {
        var gate = attached()
        gate.attachFailed()
        XCTAssertEqual(gate.phase, .greeted)
        XCTAssertEqual(try gate.admit(request("attach", ["profile": "real"])).get(), .attach(profile: "real"))
    }

    func testASessionMayAttachAgainAfterDetach() throws {
        var gate = attached()
        _ = gate.admit(request("detach"))
        XCTAssertEqual(try gate.admit(request("attach", ["profile": "ci-mac"])).get(), .attach(profile: "ci-mac"))
    }

    func testHelloTwiceIsRefused() {
        var gate = attached()
        XCTAssertEqual(code(gate.admit(request("hello", ["protocol": .int(2)]))), .invalidRequest)
    }

    func testUnknownMethodsAreNamed() {
        var gate = attached()
        guard case .failure(let error) = gate.admit(request("shutdown")) else { return XCTFail("admitted") }
        XCTAssertEqual(error.code, .unknownMethod)
        XCTAssertTrue(error.message.contains("shutdown"))
    }

    func testWaitIsOnlyAStepOfABatch() {
        var gate = attached()
        XCTAssertEqual(code(gate.admit(request("wait", ["ms": .int(10)]))), .invalidParams)
    }

    func testEveryOtherMethodIsForwardedOnceAttached() throws {
        var gate = attached()
        let lifecycle: Set<ProtocolMethod> = [.hello, .attach, .detach, .wait]
        for method in ProtocolMethod.allCases where !lifecycle.contains(method) {
            XCTAssertEqual(try gate.admit(request(method.rawValue)).get(), .forward(method))
        }
    }

    func testMethodKindsFollowTheControlRule() {
        let inputs: Set<ProtocolMethod> = [
            .hover, .nudge, .scroll, .paste, .configure, .batch, .mouseMove, .mouseClick,
            .mouseDoubleClick, .mouseDrag, .keyTap, .keyCombo, .keyType
        ]
        for method in ProtocolMethod.allCases {
            XCTAssertEqual(method.kind == .input, inputs.contains(method), method.rawValue)
        }
        XCTAssertEqual(ProtocolMethod.takeControl.kind, .control)
        XCTAssertEqual(ProtocolMethod.screenshot.kind, .read)
        XCTAssertEqual(ProtocolMethod.setBaseline.kind, .read)
    }

    func testOnlyMethodsThatTouchTheTargetNeedItConnected() {
        for method in [ProtocolMethod.status, .reconnect, .getTiming, .configure, .takeControl, .releaseControl] {
            XCTAssertFalse(method.needsConnection, method.rawValue)
        }
        for method in [ProtocolMethod.screenshot, .mouseClick, .keyType, .detectElements, .batch, .diffCheck] {
            XCTAssertTrue(method.needsConnection, method.rawValue)
        }
    }

    func testV1MethodsThatWereRetiredAreGone() {
        for name in ["shutdown", "health", "task_complete", "task_failed"] {
            XCTAssertNil(ProtocolMethod(rawValue: name), name)
        }
    }
}
