import Foundation

/// A request as it arrived: an id to answer to, a method, and its parameters.
public struct WireRequest: Equatable, Sendable {
    public let id: JSONValue
    public let method: String
    public let params: JSONValue

    public init(id: JSONValue, method: String, params: JSONValue = .object([:])) {
        self.id = id
        self.method = method
        self.params = params
    }
}

/// A line that is not a request, with the id to answer to when it had one.
public struct WireRejection: Error, Equatable, Sendable {
    public let id: JSONValue
    public let error: ProtocolError
}

/// The framing of protocol v2: one JSON object per line.
public enum Wire {
    /// A longer line closes the connection instead of being read.
    public static let maxLineBytes = 64 * 1024 * 1024

    public static func parse(_ line: String) -> Result<WireRequest, WireRejection> {
        guard let message = JSONValue.parse(line), message.isObject else {
            return reject(.null, "The line is not a JSON object.")
        }
        let id = message["id"] ?? .null
        guard id.intValue != nil || id.stringValue != nil else {
            return reject(.null, "A request carries an id: an integer or a string.")
        }
        guard let method = message["method"]?.stringValue, !method.isEmpty else {
            return reject(id, "A request names its method.")
        }
        let params = message["params"] ?? .object([:])
        guard params.isObject else {
            return reject(id, "params is an object.")
        }
        return .success(WireRequest(id: id, method: method, params: params))
    }

    public static func result(id: JSONValue, _ result: JSONValue = .object([:])) -> String {
        JSONValue.object(["id": id, "result": result]).line()
    }

    public static func failure(id: JSONValue, _ error: ProtocolError) -> String {
        JSONValue.object(["id": id, "error": error.json]).line()
    }

    public static func notification(_ method: String, _ params: JSONValue = .object([:])) -> String {
        JSONValue.object(["method": .string(method), "params": params]).line()
    }

    private static func reject(_ id: JSONValue, _ message: String) -> Result<WireRequest, WireRejection> {
        .failure(WireRejection(id: id, error: ProtocolError(.invalidRequest, message)))
    }
}
