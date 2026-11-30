import Foundation

/// One MCP session, between its client (stdin and stdout) and the service
/// (the socket), as a pure state machine: lines from either side go in,
/// what to write to either side comes out. Scaling lives here: the client
/// works in a scaled view, the service in the target's own pixels.
///
/// It attaches as soon as the client is ready. When the service is not
/// there it stays quiet, and the next tool call tries again and explains.
public struct MCPSession {
    public enum Effect: Equatable, Sendable {
        case toClient(String)
        case toService(String)
        /// Open the socket to the service, then report how it went.
        case connect
        /// Call `retryTimerFired` after this long.
        case retry(after: TimeInterval)
    }

    enum Link: Equatable {
        case down, connecting, greeting, attaching, ready
        /// `attach` was refused; the next tool call asks again.
        case refused
    }

    /// How the service's answer to a tool call becomes the tool's result.
    enum Rendering: Equatable {
        case plain, screenshot, cursorCrop, elements, nudge, status, control
        case queue([String])
        case settings(changed: [String])
    }

    enum Pending: Equatable {
        case hello, attach
        case call(client: JSONValue, Rendering)
    }

    struct Call: Equatable {
        let id: JSONValue
        let name: String
        let arguments: JSONValue
    }

    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let serviceDown = """
        The claude-kvm service is not running. Install it, so that it starts on its own:
          claude-kvm-daemon service install
        or run it in a terminal:
          claude-kvm-daemon serve
        """

    public let profile: String
    let environment: [String: String]
    let version: String
    var link: Link = .down
    var queued: [Call] = []
    var pending: [Int: Pending] = [:]
    var nextID = 1
    var native: DisplaySize?
    var profileMaxDimension = 1280
    var maxDimensionOverride: Int?
    var status: [String: JSONValue] = [:]
    var clientInitialized = false
    private var backoff = RetryBackoff()
    private var retryPending = false

    public init(version: String, environment: [String: String]) {
        self.version = version
        self.environment = environment
        self.profile = ProfileSelection.name(in: environment) ?? ""
    }

    /// The session's view of the display; nil until the target has connected.
    public var view: ViewScaling? {
        native.map { ViewScaling(native: $0, maxDimension: maxDimensionOverride ?? profileMaxDimension) }
    }

    // MARK: - The client

    public mutating func client(line: String) -> [Effect] {
        guard let message = JSONValue.parse(line), message.isObject else {
            return [.toClient(Self.failure(id: .null, code: -32700, "Parse error"))]
        }
        guard let method = message["method"]?.stringValue else {
            return [.toClient(Self.failure(id: message["id"] ?? .null, code: -32600, "Invalid Request"))]
        }
        guard let id = message["id"] else {
            return method == "notifications/initialized" ? initialized() : []
        }
        let params = message["params"] ?? .object([:])
        switch method {
        case "initialize":
            return [.toClient(Self.success(id: id, initialize(params)))]
        case "ping":
            return [.toClient(Self.success(id: id, .object([:])))]
        case "tools/list":
            return [.toClient(Self.success(id: id, ["tools": MCPTools.list(view: view)]))]
        case "tools/call":
            return callTool(id: id, params)
        default:
            return [.toClient(Self.failure(id: id, code: -32601, "Method not found: \(method)"))]
        }
    }

    /// The client is ready. The session attaches now rather than on the first
    /// tool call: a reload reaches the target at once, the service sees the
    /// session, and the tool list can name the display.
    private mutating func initialized() -> [Effect] {
        clientInitialized = true
        // A session that names no profile has nothing to attach to.
        guard link == .down, !profile.isEmpty else { return [] }
        link = .connecting
        return [.connect]
    }

    private func initialize(_ params: JSONValue) -> JSONValue {
        let requested = params["protocolVersion"]?.stringValue ?? ""
        let negotiated = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
        return [
            "protocolVersion": .string(negotiated),
            "capabilities": ["tools": ["listChanged": .bool(true)]],
            "serverInfo": ["name": "claude-kvm", "version": .string(version)]
        ]
    }

    private mutating func callTool(id: JSONValue, _ params: JSONValue) -> [Effect] {
        let names = ["vnc_command", "action_queue", "status", "reconnect", "take_control", "configure"]
        guard let name = params["name"]?.stringValue, names.contains(name) else {
            return [.toClient(Self.failure(id: id, code: -32602, "Unknown tool"))]
        }
        guard !profile.isEmpty else { return [noProfile(id: id)] }
        let call = Call(id: id, name: name, arguments: params["arguments"] ?? .object([:]))
        switch link {
        case .ready:
            return start(call)
        case .down:
            queued.append(call)
            link = .connecting
            return [.connect]
        case .refused:
            queued.append(call)
            return attach()
        case .connecting, .greeting, .attaching:
            queued.append(call)
            return []
        }
    }

    // MARK: - The service

    /// The socket is open: greet the service.
    public mutating func serviceConnected() -> [Effect] {
        link = .greeting
        return [request("hello", ["protocol": .int(SessionGate.protocolVersion)], .hello)]
    }

    /// The socket could not be opened.
    public mutating func serviceUnavailable() -> [Effect] {
        link = .down
        return failQueued(Self.serviceDown) + scheduleRetry()
    }

    /// A session that lost the service, or never found it, keeps looking for
    /// it in the background, so that it is attached again by the time it is
    /// next asked for something.
    private mutating func scheduleRetry() -> [Effect] {
        guard clientInitialized, !retryPending else { return [] }
        retryPending = true
        return [.retry(after: backoff.next())]
    }

    public mutating func retryTimerFired() -> [Effect] {
        retryPending = false
        guard link == .down else { return [] }
        link = .connecting
        return [.connect]
    }

    /// The socket closed: every call in flight fails, and the next one reconnects.
    public mutating func serviceClosed() -> [Effect] {
        link = .down
        let lost = "The connection to the claude-kvm service was lost. Try again."
        var effects: [Effect] = []
        for id in pending.keys.sorted() {
            if case .call(let client, _)? = pending[id] { effects.append(.toClient(Self.toolError(id: client, lost))) }
        }
        pending = [:]
        return effects + failQueued(lost) + scheduleRetry()
    }

    public mutating func service(line: String) -> [Effect] {
        guard let message = JSONValue.parse(line) else { return [] }
        guard let id = message["id"]?.intValue else { return notified(message) }
        guard let waiting = pending.removeValue(forKey: id) else { return [] }
        let result: Result<JSONValue, ServiceError>
        if let error = message["error"] {
            result = .failure(ServiceError(error))
        } else {
            result = .success(message["result"] ?? .object([:]))
        }
        switch waiting {
        case .hello:
            return greeted(result)
        case .attach:
            return attached(result)
        case .call(let client, let rendering):
            return [.toClient(render(result, as: rendering, for: client))] + displayEffects()
        }
    }

    private mutating func greeted(_ result: Result<JSONValue, ServiceError>) -> [Effect] {
        if case .failure(let error) = result {
            link = .down
            return failQueued("The claude-kvm service could not be used: \(error.message)")
        }
        return attach()
    }

    private mutating func attach() -> [Effect] {
        link = .attaching
        return [request("attach", ["profile": .string(profile)], .attach)]
    }

    private mutating func attached(_ result: Result<JSONValue, ServiceError>) -> [Effect] {
        switch result {
        case .failure(let error):
            link = .refused
            let message = error.code == "unknown_profile"
                ? ProfileSelection.missingProfileMessage(name: profile, environment: environment)
                : error.message
            return failQueued(message)
        case .success(let status):
            link = .ready
            backoff.reset()
            adopt(status)
            let calls = queued
            queued = []
            return displayEffects() + calls.flatMap { start($0) }
        }
    }

    private mutating func notified(_ message: JSONValue) -> [Effect] {
        guard let method = message["method"]?.stringValue, let params = message["params"] else { return [] }
        switch method {
        case "state_changed":
            adopt(params)
        case "display_changed":
            adopt(["display": params])
        case "control_changed":
            status["controller"] = params["controller"]
        default:
            break
        }
        return displayEffects()
    }

    /// Takes over what a status object or a notification says.
    mutating func adopt(_ update: JSONValue) {
        guard case .object(let members) = update else { return }
        status.merge(members) { _, new in new }
        if let size = members["max_dimension"]?.intValue { profileMaxDimension = size }
        guard let display = members["display"] else { return }
        if let width = display["width"]?.intValue, let height = display["height"]?.intValue {
            native = DisplaySize(width: width, height: height)
        } else if status["state"] != "connected" {
            // The size is kept through an outage so coordinates stay meaningful.
            status["display"] = native.map { ["width": .int($0.width), "height": .int($0.height)] } ?? .null
        }
    }

    // MARK: - Plumbing

    private var announcedView: ViewScaling?

    /// Tells the client its tool list changed when the view it describes did.
    private mutating func displayEffects() -> [Effect] {
        guard view != announcedView else { return [] }
        announcedView = view
        guard clientInitialized else { return [] }
        return [.toClient(JSONValue.object([
            "jsonrpc": "2.0", "method": "notifications/tools/list_changed"
        ]).line())]
    }

    mutating func request(_ method: String, _ params: JSONValue, _ waiting: Pending) -> Effect {
        let id = nextID
        nextID += 1
        pending[id] = waiting
        return .toService(JSONValue.object(["id": .int(id), "method": .string(method), "params": params]).line())
    }

    private mutating func failQueued(_ message: String) -> [Effect] {
        defer { queued = [] }
        return queued.map { .toClient(Self.toolError(id: $0.id, message)) }
    }

    static func success(id: JSONValue, _ result: JSONValue) -> String {
        JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).line()
    }

    static func failure(id: JSONValue, code: Int, _ message: String) -> String {
        let error: JSONValue = ["code": .int(code), "message": .string(message)]
        return JSONValue.object(["jsonrpc": "2.0", "id": id, "error": error]).line()
    }

    static func toolResult(id: JSONValue, _ content: [JSONValue], isError: Bool = false) -> String {
        success(id: id, ["content": .array(content), "isError": .bool(isError)])
    }

    static func toolError(id: JSONValue, _ message: String) -> String {
        toolResult(id: id, [text(message)], isError: true)
    }

    static func text(_ text: String) -> JSONValue {
        ["type": "text", "text": .string(text)]
    }
}

/// An error of protocol v2, as the session received it.
struct ServiceError: Error, Equatable {
    let code: String
    let message: String
    let data: JSONValue

    init(_ error: JSONValue) {
        code = error["code"]?.stringValue ?? "internal"
        message = error["message"]?.stringValue ?? "The service reported an error."
        data = error["data"] ?? .object([:])
    }
}
