import ClaudeKVMCore
import XCTest

final class ProtocolTests: XCTestCase {
    private func decode(_ json: String) throws -> PCRequest {
        try JSONDecoder().decode(PCRequest.self, from: Data(json.utf8))
    }

    private func encode(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRequestWithParamsAndNumericId() throws {
        let request = try decode(#"{"method":"mouse_click","params":{"x":640,"y":480,"button":"right"},"id":1}"#)
        XCTAssertEqual(request.method, "mouse_click")
        XCTAssertEqual(request.params?.x, 640)
        XCTAssertEqual(request.params?.button, "right")
        XCTAssertEqual(request.id, .number(1))
    }

    func testRequestIdMayBeAString() throws {
        XCTAssertEqual(try decode(#"{"method":"health","id":"abc"}"#).id, .string("abc"))
    }

    func testRequestWithoutParamsOrId() throws {
        let request = try decode(#"{"method":"screenshot"}"#)
        XCTAssertNil(request.params)
        XCTAssertNil(request.id)
    }

    func testSnakeCaseTimingFieldsDecode() throws {
        let request = try decode(#"{"method":"configure","params":{"max_dimension":800,"click_hold_ms":80}}"#)
        XCTAssertEqual(request.params?.maxDimension, 800)
        XCTAssertEqual(request.params?.clickHoldMs, 80)
    }

    func testMissingCoordinatesStayAbsent() throws {
        let request = try decode(#"{"method":"mouse_click","params":{}}"#)
        XCTAssertNil(request.params?.x)
        XCTAssertNil(request.params?.y)
    }

    func testRequestWithoutMethodIsRejected() {
        XCTAssertThrowsError(try decode(#"{"id":1}"#))
        XCTAssertThrowsError(try decode("not json"))
    }

    func testSuccessCarriesTheIdAndNoError() throws {
        let object = try encode(PCResponse.success(id: .number(7), detail: "OK", x: 3, y: 4))
        XCTAssertEqual(object["id"] as? Int, 7)
        XCTAssertNil(object["error"])
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["detail"] as? String, "OK")
        XCTAssertEqual(result["x"] as? Int, 3)
        XCTAssertNil(result["image"])
    }

    func testErrorCarriesCodeAndMessage() throws {
        let object = try encode(PCResponse.error(id: .string("a"), message: "boom"))
        XCTAssertEqual(object["id"] as? String, "a")
        XCTAssertNil(object["result"])
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32000)
        XCTAssertEqual(error["message"] as? String, "boom")
    }

    func testTextElementUsesShortKeys() throws {
        let element = TextElement(text: "Tamam", elX: 1, elY: 2, elW: 3, elH: 4, confidence: 0.5)
        let object = try encode(element)
        XCTAssertEqual(object["x"] as? Int, 1)
        XCTAssertEqual(object["w"] as? Int, 3)
        XCTAssertNil(object["elX"])
    }

    func testNotificationHasNoId() throws {
        let note = PCNotification(method: "display_changed", params: ["scaledWidth": .int(1280), "ok": .bool(true)])
        let object = try encode(note)
        XCTAssertEqual(object["method"] as? String, "display_changed")
        XCTAssertNil(object["id"])
        XCTAssertEqual((object["params"] as? [String: Any])?["scaledWidth"] as? Int, 1280)
    }
}
