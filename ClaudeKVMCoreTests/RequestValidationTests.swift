import ClaudeKVMCore
import XCTest

final class RequestValidationTests: XCTestCase {
    private let display = DisplaySize(width: 1920, height: 1080)

    private func check(_ method: ProtocolMethod, _ params: [String: JSONValue]) -> ProtocolError? {
        RequestValidation.check(method, params: .object(params), display: display)
    }

    func testAPointInsideTheDisplayIsValid() {
        XCTAssertNil(check(.mouseClick, ["x": .int(0), "y": .int(0)]))
        XCTAssertNil(check(.mouseClick, ["x": .int(1919), "y": .int(1079)]))
        XCTAssertNil(check(.hover, ["x": .double(10.0), "y": .int(10)]))
    }

    func testAClickWithoutCoordinatesIsAnErrorNotAClickAtTheOrigin() {
        let missing = check(.mouseClick, [:])
        XCTAssertEqual(missing?.code, .invalidParams)
        XCTAssertEqual(missing?.data["param"], "x")
        XCTAssertEqual(check(.mouseClick, ["x": .int(5)])?.data["param"], "y")
        XCTAssertEqual(check(.mouseClick, ["x": "5", "y": .int(5)])?.code, .invalidParams)
        XCTAssertEqual(check(.mouseClick, ["x": .double(5.5), "y": .int(5)])?.code, .invalidParams)
    }

    func testAPointOutsideTheDisplayNamesItsSize() {
        for point in [(1920, 0), (0, 1080), (-1, 5), (5, -1)] {
            let error = check(.mouseMove, ["x": .int(point.0), "y": .int(point.1)])
            XCTAssertEqual(error?.code, .outOfBounds)
            XCTAssertEqual(error?.data["width"], .int(1920))
            XCTAssertEqual(error?.data["height"], .int(1080))
        }
    }

    func testEveryPointMethodIsChecked() {
        for method in ProtocolMethod.allCases where method.needsPoint {
            XCTAssertEqual(check(method, [:])?.code, .invalidParams, method.rawValue)
        }
    }

    func testADragNeedsBothEnds() {
        let start: [String: JSONValue] = ["x": .int(10), "y": .int(10)]
        XCTAssertEqual(check(.mouseDrag, start)?.data["param"], "toX")
        XCTAssertNil(check(.mouseDrag, start.merging(["toX": .int(500), "toY": .int(500)]) { $1 }))
        XCTAssertEqual(check(.mouseDrag, start.merging(["toX": .int(5000), "toY": .int(5)]) { $1 })?.code, .outOfBounds)
    }

    func testANudgeIsRelativeAndUnbounded() {
        XCTAssertNil(check(.nudge, ["dx": .int(-5), "dy": .int(3)]))
        XCTAssertEqual(check(.nudge, ["dx": .int(1)])?.data["param"], "dy")
    }

    func testMethodsWithoutCoordinatesNeedNone() {
        XCTAssertNil(check(.screenshot, [:]))
        XCTAssertNil(check(.keyType, ["text": "line one\nline two"]))
        XCTAssertNil(check(.status, [:]))
    }

    func testKeysMustBeKnown() {
        XCTAssertNil(check(.keyTap, ["key": "return"]))
        XCTAssertNil(check(.keyTap, ["key": "a"]))
        XCTAssertEqual(check(.keyTap, [:])?.data["param"], "key")
        XCTAssertEqual(check(.keyTap, ["key": "hyper"])?.code, .invalidParams)
    }

    func testACombinationIsAStringOrAList() {
        XCTAssertNil(check(.keyCombo, ["key": "cmd+shift+s"]))
        XCTAssertNil(check(.keyCombo, ["key": "cmd + c"]))
        XCTAssertNil(check(.keyCombo, ["keys": .array(["cmd", "c"])]))
        XCTAssertEqual(check(.keyCombo, [:])?.code, .invalidParams)
        XCTAssertEqual(check(.keyCombo, ["key": "cmd+hyper"])?.message, "Unknown key in combo: 'hyper'.")
        XCTAssertEqual(check(.keyCombo, ["keys": .array(["cmd", .int(1)])])?.data["param"], "keys")
        XCTAssertEqual(check(.keyCombo, ["keys": .array([])])?.code, .invalidParams)
        XCTAssertEqual(check(.keyCombo, ["key": "cmd+"])?.code, .invalidParams)
    }

    func testTextIsRequiredForTypingAndPasting() {
        XCTAssertNil(check(.paste, ["text": "şifre\n"]))
        XCTAssertEqual(check(.keyType, [:])?.data["param"], "text")
        XCTAssertEqual(check(.paste, ["text": ""])?.code, .invalidParams)
        XCTAssertEqual(check(.keyType, ["text": .int(1)])?.code, .invalidParams)
    }

    func testScrollNeedsADirection() {
        let point: [String: JSONValue] = ["x": .int(5), "y": .int(5)]
        XCTAssertNil(check(.scroll, point.merging(["direction": "down", "amount": .int(5)]) { $1 }))
        XCTAssertEqual(check(.scroll, point)?.data["param"], "direction")
        XCTAssertEqual(check(.scroll, point.merging(["direction": "sideways"]) { $1 })?.code, .invalidParams)
        let zero = check(.scroll, point.merging(["direction": "up", "amount": .int(0)]) { $1 })
        XCTAssertEqual(zero?.data["param"], "amount")
    }

    func testTheButtonIsOptionalButKnown() {
        let point: [String: JSONValue] = ["x": .int(5), "y": .int(5)]
        XCTAssertNil(check(.mouseClick, point.merging(["button": "right"]) { $1 }))
        XCTAssertEqual(check(.mouseClick, point.merging(["button": "fourth"]) { $1 })?.data["param"], "button")
    }

    func testTheScreenshotSizeIsBounded() {
        XCTAssertNil(check(.screenshot, ["max_dimension": .int(1280)]))
        XCTAssertEqual(check(.screenshot, ["max_dimension": .int(4)])?.data["param"], "max_dimension")
        XCTAssertEqual(check(.screenshot, ["max_dimension": "big"])?.code, .invalidParams)
        XCTAssertEqual(check(.cursorCrop, ["radius": .int(2)])?.data["param"], "radius")
    }

    func testAValidBatch() {
        let steps: [JSONValue] = [
            .object(["method": "mouse_click", "params": .object(["x": .int(5), "y": .int(5)])]),
            .object(["method": "wait", "params": .object(["ms": .int(200)])]),
            .object(["method": "screenshot"])
        ]
        XCTAssertNil(check(.batch, ["steps": .array(steps)]))
    }

    func testABatchNeedsStepsAndNotTooMany() {
        XCTAssertEqual(check(.batch, [:])?.code, .invalidParams)
        XCTAssertEqual(check(.batch, ["steps": .array([])])?.code, .invalidParams)
        let many = Array(repeating: JSONValue.object(["method": "screenshot"]), count: 101)
        XCTAssertEqual(check(.batch, ["steps": .array(many)])?.code, .invalidParams)
    }

    func testABadStepIsNamedByItsIndex() {
        let steps: [JSONValue] = [
            .object(["method": "screenshot"]),
            .object(["method": "mouse_click", "params": .object(["x": .int(9999), "y": .int(5)])])
        ]
        let error = check(.batch, ["steps": .array(steps)])
        XCTAssertEqual(error?.code, .outOfBounds)
        XCTAssertEqual(error?.data["step"], .int(1))
        XCTAssertEqual(error?.message.hasPrefix("Step 1:"), true)
    }

    func testABatchCannotHoldLifecycleControlOrAnotherBatch() {
        for name in ["attach", "detach", "hello", "take_control", "release_control", "batch"] {
            let error = check(.batch, ["steps": .array([.object(["method": .string(name)])])])
            XCTAssertEqual(error?.code, .invalidParams, name)
        }
        let unknown = check(.batch, ["steps": .array([.object(["method": "shutdown"])])])
        XCTAssertEqual(unknown?.code, .unknownMethod)
    }

    func testAWaitIsBounded() {
        XCTAssertNil(check(.wait, ["ms": .int(0)]))
        XCTAssertNil(check(.wait, ["ms": .int(60_000)]))
        XCTAssertEqual(check(.wait, ["ms": .int(60_001)])?.code, .invalidParams)
        XCTAssertEqual(check(.wait, ["ms": .int(-1)])?.code, .invalidParams)
        XCTAssertEqual(check(.wait, [:])?.code, .invalidParams)
    }
}
