import Foundation

public struct DisplaySize: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public func contains(x: Int, y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }
}

/// What a forwarded request must carry before anything is sent to the target.
/// A click without coordinates is an error here; it never becomes a click at (0, 0).
public enum RequestValidation {
    public static let maxBatchSteps = 100

    /// Nil when `params` are valid for `method` on a display of `display`.
    public static func check(
        _ method: ProtocolMethod, params: JSONValue, display: DisplaySize
    ) -> ProtocolError? {
        if method.needsPoint, let error = point(params, "x", "y", in: display) { return error }
        switch method {
        case .mouseDrag:
            return point(params, "toX", "toY", in: display)
        case .nudge:
            return integers(params, ["dx", "dy"])
        case .wait:
            return waitTime(params)
        case .batch:
            return steps(params, display: display)
        default:
            return nil
        }
    }

    private static func point(
        _ params: JSONValue, _ xKey: String, _ yKey: String, in display: DisplaySize
    ) -> ProtocolError? {
        if let error = integers(params, [xKey, yKey]) { return error }
        guard let x = params[xKey]?.intValue, let y = params[yKey]?.intValue else { return nil }
        guard display.contains(x: x, y: y) else {
            return ProtocolError(
                .outOfBounds,
                "(\(x), \(y)) is outside the \(display.width)×\(display.height) display.",
                data: ["width": .int(display.width), "height": .int(display.height)]
            )
        }
        return nil
    }

    private static func integers(_ params: JSONValue, _ keys: [String]) -> ProtocolError? {
        for key in keys where params[key]?.intValue == nil {
            return ProtocolError(.invalidParams, "\(key) is required and is an integer.", data: ["param": .string(key)])
        }
        return nil
    }

    private static func waitTime(_ params: JSONValue) -> ProtocolError? {
        guard let time = params["ms"]?.intValue, (0...60_000).contains(time) else {
            return ProtocolError(.invalidParams, "ms is an integer from 0 to 60000.", data: ["param": "ms"])
        }
        return nil
    }

    private static func steps(_ params: JSONValue, display: DisplaySize) -> ProtocolError? {
        guard let steps = params["steps"]?.arrayValue, !steps.isEmpty, steps.count <= maxBatchSteps else {
            return ProtocolError(
                .invalidParams, "steps is a list of 1 to \(maxBatchSteps) steps.", data: ["param": "steps"]
            )
        }
        for (index, step) in steps.enumerated() {
            if let error = stepError(step, display: display) {
                var data = error.data
                data["step"] = .int(index)
                return ProtocolError(error.code, "Step \(index): \(error.message)", data: data)
            }
        }
        return nil
    }

    private static func stepError(_ step: JSONValue, display: DisplaySize) -> ProtocolError? {
        guard let name = step["method"]?.stringValue, let method = ProtocolMethod(rawValue: name) else {
            return ProtocolError(.unknownMethod, "Unknown method.")
        }
        guard method.allowedInBatch else {
            return ProtocolError(.invalidParams, "\(name) cannot be a step of a batch.")
        }
        let params = step["params"] ?? .object([:])
        guard params.isObject else {
            return ProtocolError(.invalidParams, "params is an object.")
        }
        return check(method, params: params, display: display)
    }
}
