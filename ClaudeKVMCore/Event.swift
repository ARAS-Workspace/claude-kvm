import Foundation

/// Detected text element from OCR with bounding box in scaled coordinates.
public struct TextElement: Encodable {
    public let text: String
    public let elX: Int
    public let elY: Int
    public let elW: Int
    public let elH: Int
    public let confidence: Double

    public init(text: String, elX: Int, elY: Int, elW: Int, elH: Int, confidence: Double) {
        self.text = text
        self.elX = elX
        self.elY = elY
        self.elW = elW
        self.elH = elH
        self.confidence = confidence
    }

    public enum CodingKeys: String, CodingKey {
        case text
        case elX = "x"
        case elY = "y"
        case elW = "w"
        case elH = "h"
        case confidence
    }
}

/// PC (Procedure Call) response over stdout NDJSON.
/// {"result":{"detail":"OK"},"id":1}
public struct PCResponse: Encodable {
    public let result: ResultPayload?
    public let error: ErrorPayload?
    public let id: PCId?

    public struct ResultPayload: Encodable {
        public var detail: String?
        public var image: String?
        public var x: Int?
        public var y: Int?
        public var scaledWidth: Int?
        public var scaledHeight: Int?
        public var timing: [String: Double]?
        public var elements: [TextElement]?
    }

    public struct ErrorPayload: Encodable {
        public var code: Int
        public var message: String
    }

    public static func success(
        id: PCId?,
        detail: String? = nil,
        image: String? = nil,
        x: Int? = nil,
        y: Int? = nil,
        scaledWidth: Int? = nil,
        scaledHeight: Int? = nil,
        timing: [String: Double]? = nil,
        elements: [TextElement]? = nil
    ) -> PCResponse {
        PCResponse(
            result: ResultPayload(
                detail: detail, image: image, x: x, y: y,
                scaledWidth: scaledWidth, scaledHeight: scaledHeight,
                timing: timing, elements: elements
            ),
            error: nil, id: id
        )
    }

    public static func error(id: PCId?, code: Int = -32000, message: String) -> PCResponse {
        PCResponse(result: nil, error: ErrorPayload(code: code, message: message), id: id)
    }
}

/// PC (Procedure Call) notification — no id, server->caller.
/// {"method":"vnc_state","params":{"state":"connected"}}
public struct PCNotification: Encodable {
    public let method: String
    public let params: [String: PCValue]?

    public init(method: String, params: [String: PCValue]?) {
        self.method = method
        self.params = params
    }
}

/// PC value type for notification params.
public enum PCValue: Encodable {
    case string(String)
    case int(Int)
    case bool(Bool)

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let text): try container.encode(text)
        case .int(let number): try container.encode(number)
        case .bool(let flag): try container.encode(flag)
        }
    }
}
