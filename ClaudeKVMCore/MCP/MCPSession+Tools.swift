import Foundation

/// Tool calls: from the client's scaled view to a request in native pixels.
extension MCPSession {
    /// A tool call that could not become a request, and why.
    struct Refusal: Error {
        let message: String
    }

    struct ServiceRequest {
        let method: String
        let params: JSONValue
        let rendering: Rendering
    }

    mutating func start(_ call: Call) -> [Effect] {
        do {
            let wanted = try serviceRequest(for: call)
            return [request(wanted.method, wanted.params, .call(client: call.id, wanted.rendering))]
        } catch let refusal as Refusal {
            return [.toClient(Self.toolError(id: call.id, refusal.message))]
        } catch {
            return [.toClient(Self.toolError(id: call.id, "\(error)"))]
        }
    }

    private mutating func serviceRequest(for call: Call) throws -> ServiceRequest {
        switch call.name {
        case "vnc_command":
            guard let action = call.arguments["action"]?.stringValue, MCPTools.commandActions.contains(action) else {
                throw Refusal(message: "action is one of: \(MCPTools.commandActions.joined(separator: ", ")).")
            }
            return try actionRequest(action, call.arguments)
        case "action_queue":
            return try queueRequest(call.arguments)
        case "status":
            return ServiceRequest(method: "status", params: .object([:]), rendering: .status)
        case "reconnect":
            return ServiceRequest(method: "reconnect", params: .object([:]), rendering: .status)
        case "take_control":
            return ServiceRequest(method: "take_control", params: .object([:]), rendering: .control)
        default:
            return try configureRequest(call.arguments)
        }
    }

    // MARK: - Actions

    private func actionRequest(_ action: String, _ arguments: JSONValue) throws -> ServiceRequest {
        switch action {
        case "screenshot":
            let size = maxDimensionOverride ?? profileMaxDimension
            return ServiceRequest(method: action, params: ["max_dimension": .int(size)], rendering: .screenshot)
        case "cursor_crop":
            return ServiceRequest(method: action, params: .object([:]), rendering: .cursorCrop)
        case "detect_elements":
            return ServiceRequest(method: action, params: .object([:]), rendering: .elements)
        case "wait":
            let step: JSONValue = ["method": "wait", "params": try waitParams(arguments)]
            return ServiceRequest(method: "batch", params: ["steps": .array([step])], rendering: .plain)
        case "nudge":
            return ServiceRequest(method: action, params: try inputParams(action, arguments), rendering: .nudge)
        default:
            return ServiceRequest(method: action, params: try inputParams(action, arguments), rendering: .plain)
        }
    }

    private func queueRequest(_ arguments: JSONValue) throws -> ServiceRequest {
        guard let actions = arguments["actions"]?.arrayValue, (1...20).contains(actions.count) else {
            throw Refusal(message: "actions is a list of 1 to 20 actions.")
        }
        var steps: [JSONValue] = []
        var names: [String] = []
        for (index, entry) in actions.enumerated() {
            guard let action = entry["action"]?.stringValue, MCPTools.queueActions.contains(action) else {
                throw Refusal(message: "Action \(index + 1): not an action of action_queue.")
            }
            do {
                let params = action == "wait" ? try waitParams(entry) : try inputParams(action, entry)
                steps.append(["method": .string(action), "params": params])
                names.append(action)
            } catch let refusal as Refusal {
                throw Refusal(message: "Action \(index + 1) (\(action)): \(refusal.message)")
            }
        }
        return ServiceRequest(method: "batch", params: ["steps": .array(steps)], rendering: .queue(names))
    }

    private func waitParams(_ arguments: JSONValue) throws -> JSONValue {
        let time = arguments["ms"]?.intValue ?? 500
        guard (0...60_000).contains(time) else { throw Refusal(message: "ms is from 0 to 60000.") }
        return ["ms": .int(time)]
    }

    /// The parameters of an input action, with every coordinate moved from
    /// the scaled view to native pixels.
    private func inputParams(_ action: String, _ arguments: JSONValue) throws -> JSONValue {
        var params: [String: JSONValue] = [:]
        for name in ["button", "key", "keys", "text", "direction", "amount"] {
            params[name] = arguments[name]
        }
        if MCPTools.pointActions.contains(action) {
            let point = try nativePoint(arguments, "x", "y")
            params["x"] = .int(point.x)
            params["y"] = .int(point.y)
        }
        if action == "mouse_drag" {
            let end = try nativePoint(arguments, "toX", "toY")
            params["toX"] = .int(end.x)
            params["toY"] = .int(end.y)
        }
        if action == "nudge" {
            guard let dx = arguments["dx"]?.intValue, let dy = arguments["dy"]?.intValue else {
                throw Refusal(message: "dx and dy are required and are integers.")
            }
            // Refused here, before a number too large to scale is scaled.
            let limit = view.map { max($0.scaled.width, $0.scaled.height) } ?? 8192
            guard abs(dx) <= limit, abs(dy) <= limit else {
                throw Refusal(message: "dx and dy are from -\(limit) to \(limit) on this display.")
            }
            params["dx"] = .int(view?.lengthToNative(dx) ?? dx)
            params["dy"] = .int(view?.lengthToNative(dy) ?? dy)
        }
        return .object(params)
    }

    private func nativePoint(_ arguments: JSONValue, _ xName: String, _ yName: String) throws -> (x: Int, y: Int) {
        guard let x = arguments[xName]?.intValue, let y = arguments[yName]?.intValue else {
            throw Refusal(message: "\(xName) and \(yName) are required and are integers.")
        }
        // Without a display there is no view to map from; the service answers not_connected.
        guard let view else { return (x, y) }
        guard let point = view.toNative(x: x, y: y) else {
            throw Refusal(message: "(\(x), \(y)) is outside the \(view.scaled.width)×\(view.scaled.height) display.")
        }
        return point
    }

    // MARK: - Settings

    /// `max_dimension` is this session's own and never reaches the service;
    /// the timing settings are the target's and do.
    private mutating func configureRequest(_ arguments: JSONValue) throws -> ServiceRequest {
        var changed: [String] = []
        if let given = arguments["max_dimension"] {
            guard let size = given.intValue, (320...8192).contains(size) else {
                throw Refusal(message: "max_dimension is an integer from 320 to 8192.")
            }
            maxDimensionOverride = size
            changed.append("max_dimension")
        }
        var timing: [String: JSONValue] = [:]
        for setting in TimingSettings.settings {
            timing[setting.name] = arguments[setting.name]
        }
        if arguments["reset"]?.boolValue == true {
            timing["reset"] = .bool(true)
            maxDimensionOverride = arguments["max_dimension"] == nil ? nil : maxDimensionOverride
        }
        let method = timing.isEmpty ? "get_timing" : "configure"
        return ServiceRequest(method: method, params: .object(timing), rendering: .settings(changed: changed))
    }
}
