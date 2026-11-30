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
            return offsets(params, in: display)
        case .wait:
            return waitTime(params)
        case .batch:
            return steps(params, display: display)
        default:
            return fields(method, params)
        }
    }

    /// The parameters that are not coordinates.
    private static func fields(_ method: ProtocolMethod, _ params: JSONValue) -> ProtocolError? {
        switch method {
        case .mouseClick:
            return choice(params, "button", ["left", "right", "middle"], required: false)
        case .scroll:
            return choice(params, "direction", ["up", "down", "left", "right"], required: true)
                ?? optionalInteger(params, "amount", 1...100)
        case .keyTap:
            return key(params)
        case .keyCombo:
            return combo(params)
        case .keyType, .paste:
            return text(params)
        case .screenshot:
            return optionalInteger(params, "max_dimension", 16...16384)
        case .cursorCrop:
            return optionalInteger(params, "radius", 8...2000) ?? optionalInteger(params, "max_dimension", 16...16384)
        default:
            return nil
        }
    }

    private static func invalid(_ param: String, _ message: String) -> ProtocolError {
        ProtocolError(.invalidParams, message, data: ["param": .string(param)])
    }

    private static func choice(
        _ params: JSONValue, _ name: String, _ allowed: [String], required: Bool
    ) -> ProtocolError? {
        guard let given = params[name] else {
            return required ? invalid(name, "\(name) is required: \(allowed.joined(separator: ", ")).") : nil
        }
        guard let value = given.stringValue, allowed.contains(value) else {
            return invalid(name, "\(name) is one of \(allowed.joined(separator: ", ")).")
        }
        return nil
    }

    private static func optionalInteger(
        _ params: JSONValue, _ name: String, _ range: ClosedRange<Int>
    ) -> ProtocolError? {
        guard let given = params[name] else { return nil }
        guard let value = given.intValue, range.contains(value) else {
            return invalid(name, "\(name) is an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return nil
    }

    private static func key(_ params: JSONValue) -> ProtocolError? {
        guard let name = params["key"]?.stringValue, namedKeyToKeysym(name) != nil else {
            return invalid("key", "key names a key, such as return, esc, f5 or a.")
        }
        return nil
    }

    /// `key` as "cmd+shift+s", or `keys` as a list of key names.
    private static func combo(_ params: JSONValue) -> ProtocolError? {
        let names: [String]
        if let combo = params["key"]?.stringValue {
            names = combo.split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        } else if let keys = params["keys"]?.arrayValue {
            names = keys.map { $0.stringValue ?? "" }
        } else {
            return invalid("key", "key_combo takes key (\"cmd+c\") or keys ([\"cmd\", \"c\"]).")
        }
        guard !names.isEmpty, let unknown = names.first(where: { namedKeyToKeysym($0) == nil }) else {
            return names.isEmpty ? invalid("keys", "A combo holds at least one key.") : nil
        }
        return invalid(params["key"] == nil ? "keys" : "key", "Unknown key in combo: '\(unknown)'.")
    }

    private static func text(_ params: JSONValue) -> ProtocolError? {
        guard let text = params["text"]?.stringValue, !text.isEmpty else {
            return invalid("text", "text is required and is not empty.")
        }
        return nil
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

    /// `dx` and `dy` of a nudge: a step no longer than the display is. Where
    /// the cursor ends up is kept on the display by whoever moves it.
    private static func offsets(_ params: JSONValue, in display: DisplaySize) -> ProtocolError? {
        if let error = integers(params, ["dx", "dy"]) { return error }
        let limit = max(display.width, display.height)
        for key in ["dx", "dy"] {
            guard let value = params[key]?.intValue, (-limit...limit).contains(value) else {
                return ProtocolError(
                    .outOfBounds, "\(key) is from -\(limit) to \(limit) on this display.",
                    data: ["param": .string(key)]
                )
            }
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
