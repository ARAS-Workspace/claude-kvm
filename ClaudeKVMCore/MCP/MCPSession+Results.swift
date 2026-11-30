import Foundation

/// Results: from the service's answer in native pixels to what the client reads.
extension MCPSession {
    mutating func render(
        _ result: Result<JSONValue, ServiceError>, as rendering: Rendering, for client: JSONValue
    ) -> String {
        switch result {
        case .failure(let error):
            return Self.toolError(id: client, explain(error))
        case .success(let value):
            return content(of: value, as: rendering, for: client)
        }
    }

    private mutating func content(of value: JSONValue, as rendering: Rendering, for client: JSONValue) -> String {
        switch rendering {
        case .plain:
            return Self.toolResult(id: client, [Self.text(Self.outcome(value))])
        case .screenshot:
            let size = "display: \(value["width"]?.intValue ?? 0)×\(value["height"]?.intValue ?? 0)"
            return Self.toolResult(id: client, [image(value), Self.text(size)])
        case .cursorCrop:
            return Self.toolResult(id: client, [image(value), Self.text(cursor(value))])
        case .nudge:
            return Self.toolResult(id: client, [Self.text("OK"), Self.text(cursor(value))])
        case .elements:
            let elements = (value["elements"]?.arrayValue ?? []).map(scaled)
            return Self.toolResult(id: client, [Self.text(JSONValue.array(elements).line())])
        case .queue(let names):
            return queueResult(value, names: names, for: client)
        case .status:
            adopt(value)
            return Self.toolResult(id: client, [Self.text(statusText())])
        case .control:
            adopt(value)
            return Self.toolResult(id: client, [Self.text("This session now controls the target.")])
        case .settings(let changed):
            return settingsResult(value, changed: changed, for: client)
        }
    }

    /// What an action that returns no picture has to say for itself.
    private static func outcome(_ value: JSONValue) -> String {
        if let changed = value["changed"]?.boolValue { return "changeDetected: \(changed)" }
        if let note = value["note"]?.stringValue { return "OK (\(note))" }
        return "OK"
    }

    private func image(_ value: JSONValue) -> JSONValue {
        ["type": "image", "data": value["image"] ?? "", "mimeType": "image/png"]
    }

    /// The cursor of an answer, in the scaled view.
    private func cursor(_ value: JSONValue) -> String {
        let native = (x: value["x"]?.intValue ?? 0, y: value["y"]?.intValue ?? 0)
        let point = view?.toScaled(x: native.x, y: native.y) ?? native
        return "cursor: (\(point.x), \(point.y))"
    }

    /// A text element with its box moved into the scaled view.
    private func scaled(_ element: JSONValue) -> JSONValue {
        guard let view, case .object(var members) = element else { return element }
        let origin = view.toScaled(x: element["x"]?.intValue ?? 0, y: element["y"]?.intValue ?? 0)
        members["x"] = .int(origin.x)
        members["y"] = .int(origin.y)
        members["w"] = .int(view.lengthToScaled(element["w"]?.intValue ?? 0))
        members["h"] = .int(view.lengthToScaled(element["h"]?.intValue ?? 0))
        return .object(members)
    }

    private func queueResult(_ value: JSONValue, names: [String], for client: JSONValue) -> String {
        let steps = value["steps"]?.arrayValue ?? []
        var failed = false
        var lines: [String] = []
        for (index, step) in steps.enumerated() {
            let name = index < names.count ? names[index] : "step"
            if let error = step["error"] {
                failed = true
                lines.append("\(index + 1). \(name): Error: \(explain(ServiceError(error)))")
            } else {
                lines.append("\(index + 1). \(name): \(Self.outcome(step["result"] ?? .object([:])))")
            }
        }
        if steps.count < names.count { lines.append("Stopped: \(names.count - steps.count) action(s) not run.") }
        return Self.toolResult(id: client, [Self.text(lines.joined(separator: "\n"))], isError: failed)
    }

    private func settingsResult(_ value: JSONValue, changed: [String], for client: JSONValue) -> String {
        let all = changed + (value["changed"]?.arrayValue ?? []).compactMap(\.stringValue)
        var lines = all.isEmpty ? [] : ["Changed: \(all.joined(separator: ", "))"]
        lines.append("max_dimension: \(maxDimensionOverride ?? profileMaxDimension) (this session)")
        if let view { lines.append("display: \(view.scaled.width)×\(view.scaled.height)") }
        lines.append("timing: \((value["timing"] ?? .object([:])).line())")
        return Self.toolResult(id: client, [Self.text(lines.joined(separator: "\n"))])
    }

    /// What a client is told when it initializes: the version agreed on, what
    /// the server can do, and how its tools go together.
    func initialize(_ params: JSONValue) -> JSONValue {
        let requested = params["protocolVersion"]?.stringValue ?? ""
        let negotiated = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
        return [
            "protocolVersion": .string(negotiated),
            "capabilities": ["tools": ["listChanged": .bool(true)]],
            "serverInfo": ["name": "claude-kvm", "version": .string(version)],
            "instructions": .string(MCPInstructions.text)
        ]
    }

    /// The answer to every tool call of a session that names no profile.
    func noProfile(id: JSONValue) -> Effect {
        .toClient(Self.toolError(id: id, ProfileSelection.missingProfileMessage(name: nil, environment: environment)))
    }

    func statusText() -> String {
        var lines = ["profile: \(profile)", "state: \(status["state"]?.stringValue ?? "unknown")"]
        if let target = status["target"]?.stringValue { lines.insert("target: \(target)", at: 1) }
        if let view {
            let size = "\(view.scaled.width)×\(view.scaled.height)"
            lines.append("display: \(size) (native \(view.native.width)×\(view.native.height))")
        }
        if let reason = status["reason"]?.stringValue {
            // A failure without a code of its own says what happened in words.
            lines.append("reason: \(status["reason_detail"]?.stringValue ?? Self.reasons[reason] ?? reason)")
        }
        if let retry = status["retry_in_ms"]?.intValue {
            lines.append("next attempt in: \(retry / 1000) s")
        } else if status["state"]?.stringValue == "reconnecting" {
            lines.append("next attempt: under way")
        }
        let controller = status["controller"]?.stringValue ?? "none"
        lines.append("controller: \(Self.controllers[controller] ?? controller)")
        if let sessions = status["sessions"]?.intValue { lines.append("sessions on this target: \(sessions)") }
        return lines.joined(separator: "\n")
    }

    private static let controllers = [
        "self": "this session", "other": "another session (use take_control to take over)", "none": "nobody"
    ]

    private static let reasons = [
        "auth_failed": "the target refused the password",
        "local_network_denied": "no route to the target; allow claude-kvm-daemon under System Settings → "
            + "Privacy & Security → Local Network",
        "unreachable": "the target cannot be reached",
        "timeout": "the target did not answer in time",
        "not_connected": "the connection was lost"
    ]

    /// What an error of the service means to the one driving the session.
    func explain(_ error: ServiceError) -> String {
        switch error.code {
        case "not_controller":
            if error.data["interrupted"]?.boolValue == true { return error.message }
            if error.data["busy"]?.boolValue == true {
                return "Another session controls this target and is in the middle of a gesture. "
                    + "Looking still works; take_control takes over when the gesture ends, or after ten seconds."
            }
            let idle = (error.data["idle_ms"]?.intValue ?? 0) / 1000
            return "Another session controls this target (its last input was \(idle) s ago). "
                + "Looking still works; use take_control to take over."
        case "not_connected":
            let state = error.data["state"]?.stringValue ?? "not connected"
            let retry = error.data["retry_in_ms"]?.intValue.map { "; next attempt in \($0 / 1000) s" } ?? ""
            return "The target is not connected (\(state)\(retry)). See status for the reason."
        case "auth_failed":
            return """
                The target refused the password of profile '\(profile)'. Correct it with:
                  claude-kvm-daemon profile set \(profile) --password
                then call reconnect.
                """
        default:
            return error.message
        }
    }
}
