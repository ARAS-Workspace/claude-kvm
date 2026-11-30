import ClaudeKVMCore
import XCTest

/// An MCP session with its client and the service both played by the test.
class MCPSessionTestCase: XCTestCase {
    var session = MCPSession(version: "2.0.0", environment: ["CLAUDE_KVM_PROFILE": "dev-vm"])

    func client(_ method: String, _ params: JSONValue = [:], id: Int? = 1) -> [MCPSession.Effect] {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method), "params": params]
        if let id { message["id"] = .int(id) }
        return session.client(line: JSONValue.object(message).line())
    }

    func call(_ tool: String, _ arguments: JSONValue = [:], id: Int = 1) -> [MCPSession.Effect] {
        client("tools/call", ["name": .string(tool), "arguments": arguments], id: id)
    }

    func toClient(_ effects: [MCPSession.Effect]) -> [JSONValue] {
        effects.compactMap { if case .toClient(let line) = $0 { return JSONValue.parse(line) } else { return nil } }
    }

    func toService(_ effects: [MCPSession.Effect]) -> [JSONValue] {
        effects.compactMap { if case .toService(let line) = $0 { return JSONValue.parse(line) } else { return nil } }
    }

    func answer(_ request: JSONValue?, _ result: JSONValue) -> [MCPSession.Effect] {
        session.service(line: JSONValue.object(["id": request?["id"] ?? .null, "result": result]).line())
    }

    func refuse(_ request: JSONValue?, _ code: String, _ data: JSONValue = [:]) -> [MCPSession.Effect] {
        let error: JSONValue = ["code": .string(code), "message": "refused", "data": data]
        return session.service(line: JSONValue.object(["id": request?["id"] ?? .null, "error": error]).line())
    }

    func text(_ message: JSONValue?) -> String {
        let content = message?["result"]?["content"]?.arrayValue ?? []
        return content.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    let connected: JSONValue = [
        "profile": "dev-vm", "target": "emre@192.168.64.7:5900", "state": "connected",
        "display": ["width": .int(2560), "height": .int(1600)], "controller": "none", "sessions": .int(1),
        "max_dimension": .int(1280), "retry_in_ms": .null, "reason": .null
    ]

    /// Takes the session through connect, hello and attach, and returns what
    /// the pending tool call sent to the service.
    @discardableResult
    func attach(after effects: [MCPSession.Effect], status: JSONValue? = nil) -> [MCPSession.Effect] {
        XCTAssertEqual(effects, [.connect])
        let hello = toService(session.serviceConnected()).first
        XCTAssertEqual(hello?["method"], "hello")
        let attach = toService(answer(hello, ["protocol": .int(2), "version": "2.0.0"])).first
        XCTAssertEqual(attach?["params"]?["profile"], "dev-vm")
        return answer(attach, status ?? connected)
    }

    /// Attached to a connected target, with nothing in flight.
    func ready() {
        _ = client("notifications/initialized", id: nil)
        _ = answer(toService(attach(after: call("status"))).first, connected)
    }
}
