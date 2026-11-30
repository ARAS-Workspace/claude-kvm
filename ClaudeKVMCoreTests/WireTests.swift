import ClaudeKVMCore
import XCTest

final class WireTests: XCTestCase {
    private func request(_ line: String) throws -> WireRequest {
        try Wire.parse(line).get()
    }

    private func rejection(_ line: String) -> WireRejection? {
        if case .failure(let rejection) = Wire.parse(line) { return rejection }
        return nil
    }

    func testARequestWithParams() throws {
        let parsed = try request(#"{"id":1,"method":"mouse_click","params":{"x":640,"y":480}}"#)
        XCTAssertEqual(parsed.id, .int(1))
        XCTAssertEqual(parsed.method, "mouse_click")
        XCTAssertEqual(parsed.params["x"]?.intValue, 640)
    }

    func testParamsDefaultToAnEmptyObject() throws {
        XCTAssertEqual(try request(#"{"id":"a","method":"status"}"#).params, .object([:]))
    }

    func testTheIdMayBeAString() throws {
        XCTAssertEqual(try request(#"{"id":"abc","method":"status"}"#).id, .string("abc"))
    }

    func testGarbageIsAnInvalidRequestWithNoId() {
        for line in ["not json", "[1,2]", "42", ""] {
            XCTAssertEqual(rejection(line)?.error.code, .invalidRequest, line)
            XCTAssertEqual(rejection(line)?.id, .null, line)
        }
    }

    func testARequestWithoutAnIdIsRejected() {
        XCTAssertEqual(rejection(#"{"method":"status"}"#)?.error.code, .invalidRequest)
        XCTAssertEqual(rejection(#"{"id":true,"method":"status"}"#)?.error.code, .invalidRequest)
    }

    func testARejectionKeepsTheIdItCanAnswerTo() {
        XCTAssertEqual(rejection(#"{"id":7}"#)?.id, .int(7))
        XCTAssertEqual(rejection(#"{"id":7,"method":"x","params":[1]}"#)?.id, .int(7))
    }

    func testRepliesAreSingleLinesThatParseBack() throws {
        let lines = [
            Wire.result(id: .int(1), .object(["image": "a/b\nc"])),
            Wire.failure(id: "x", ProtocolError(.notController, "Busy.", data: ["idle_ms": .int(4200)])),
            Wire.notification("state_changed", .object(["state": "connected"]))
        ]
        for line in lines {
            XCTAssertFalse(line.contains("\n"))
            XCTAssertNotNil(JSONValue.parse(line))
        }
        XCTAssertEqual(lines[0], #"{"id":1,"result":{"image":"a/b\nc"}}"#)
    }

    func testAFailureCarriesCodeMessageAndData() throws {
        let line = Wire.failure(id: .int(3), ProtocolError(.notController, "Busy.", data: ["idle_ms": .int(4200)]))
        let error = try XCTUnwrap(JSONValue.parse(line)?["error"])
        XCTAssertEqual(error["code"], "not_controller")
        XCTAssertEqual(error["message"], "Busy.")
        XCTAssertEqual(error["data"]?["idle_ms"], .int(4200))
    }

    func testAnErrorWithoutDataOmitsIt() {
        XCTAssertNil(ProtocolError(.internal, "x").json["data"])
    }

    func testANotificationHasNoId() throws {
        let message = try XCTUnwrap(JSONValue.parse(Wire.notification("control_changed")))
        XCTAssertNil(message["id"])
        XCTAssertEqual(message["params"], .object([:]))
    }

    func testIntegersWrittenAsDecimalsStillCount() {
        XCTAssertEqual(JSONValue.parse("640.0")?.intValue, 640)
        XCTAssertNil(JSONValue.parse("640.5")?.intValue)
        XCTAssertNil(JSONValue.parse(#""640""#)?.intValue)
        XCTAssertNil(JSONValue.parse("true")?.intValue)
    }

    func testErrorCodesAreTheOnesOfTheProtocol() {
        let codes = Set(ProtocolError.Code.allCases.map(\.rawValue))
        XCTAssertEqual(codes.count, ProtocolError.Code.allCases.count)
        for code in ["protocol_mismatch", "not_attached", "unknown_profile", "not_connected", "auth_failed",
                     "local_network_denied", "not_controller", "control_timeout", "out_of_bounds"] {
            XCTAssertTrue(codes.contains(code), code)
        }
        for failure in [ConnectFailure.authentication, .localNetworkDenied, .unreachable, .timeout, .lost, .other("")] {
            XCTAssertNotNil(ProtocolError.Code(rawValue: failure.code), failure.code)
        }
    }
}
