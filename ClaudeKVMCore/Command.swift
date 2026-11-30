import Foundation

/// PC (Procedure Call) request over stdin NDJSON.
/// {"method":"mouse_click","params":{"x":640,"y":480},"id":1}
public struct PCRequest: Decodable {
    public let method: String
    public let params: Params?
    public let id: PCId?

    public struct Params: Decodable {
        // Action parameters
        public let x: Int?
        public let y: Int?
        public let toX: Int?
        public let toY: Int?
        public let dx: Int?
        public let dy: Int?
        public let button: String?
        public let key: String?
        public let keys: [String]?
        public let text: String?
        public let direction: String?
        public let amount: Int?
        public let ms: Int?

        // Configure — timing (ms) + display
        public let reset: Bool?
        public let maxDimension: Int?
        public let clickHoldMs: Int?
        public let doubleClickGapMs: Int?
        public let hoverSettleMs: Int?
        public let dragPositionMs: Int?
        public let dragPressMs: Int?
        public let dragStepMs: Int?
        public let dragSettleMs: Int?
        public let dragPixelsPerStep: Double?
        public let dragMinSteps: Int?
        public let scrollPressMs: Int?
        public let scrollTickMs: Int?
        public let keyHoldMs: Int?
        public let comboModMs: Int?
        public let typeKeyMs: Int?
        public let typeInterKeyMs: Int?
        public let typeShiftMs: Int?
        public let pasteSettleMs: Int?
        public let cursorCropRadius: Int?

        // swiftlint:disable nesting
        enum CodingKeys: String, CodingKey {
            case x, y, toX, toY, dx, dy
            case button, key, keys, text, direction, amount, ms
            case reset
            case maxDimension = "max_dimension"
            case clickHoldMs = "click_hold_ms"
            case doubleClickGapMs = "double_click_gap_ms"
            case hoverSettleMs = "hover_settle_ms"
            case dragPositionMs = "drag_position_ms"
            case dragPressMs = "drag_press_ms"
            case dragStepMs = "drag_step_ms"
            case dragSettleMs = "drag_settle_ms"
            case dragPixelsPerStep = "drag_pixels_per_step"
            case dragMinSteps = "drag_min_steps"
            case scrollPressMs = "scroll_press_ms"
            case scrollTickMs = "scroll_tick_ms"
            case keyHoldMs = "key_hold_ms"
            case comboModMs = "combo_mod_ms"
            case typeKeyMs = "type_key_ms"
            case typeInterKeyMs = "type_inter_key_ms"
            case typeShiftMs = "type_shift_ms"
            case pasteSettleMs = "paste_settle_ms"
            case cursorCropRadius = "cursor_crop_radius"
        }
        // swiftlint:enable nesting
    }
}

/// PC identifier — string or number, used to correlate request/response pairs.
public enum PCId: Codable, Equatable {
    case string(String)
    case number(Int)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .string(text)
        } else if let number = try? container.decode(Int.self) {
            self = .number(number)
        } else {
            throw DecodingError.typeMismatch(
                PCId.self, .init(codingPath: [], debugDescription: "Expected string or int")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let text): try container.encode(text)
        case .number(let number): try container.encode(number)
        }
    }
}
