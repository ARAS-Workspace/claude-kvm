import Foundation

/// Every method of protocol v2 and what admitting it takes.
public enum ProtocolMethod: String, CaseIterable, Sendable {
    case hello, attach, detach

    case status, screenshot, reconnect
    case cursorCrop = "cursor_crop"
    case detectElements = "detect_elements"
    case diffCheck = "diff_check"
    case setBaseline = "set_baseline"
    case getTiming = "get_timing"

    case hover, nudge, scroll, paste, configure, batch
    case mouseMove = "mouse_move"
    case mouseClick = "mouse_click"
    case mouseDoubleClick = "mouse_double_click"
    case mouseDrag = "mouse_drag"
    case keyTap = "key_tap"
    case keyCombo = "key_combo"
    case keyType = "key_type"

    case takeControl = "take_control"
    case releaseControl = "release_control"

    /// A pause between the steps of a batch; not a request of its own.
    case wait

    public enum Kind: Sendable {
        /// `hello`, `attach`, `detach`: the session itself.
        case lifecycle
        /// Open to every attached session.
        case read
        /// Only the controller's; the first to send one becomes it.
        case input
        /// Asking for control or giving it up.
        case control
    }

    public var kind: Kind {
        switch self {
        case .hello, .attach, .detach:
            .lifecycle
        case .status, .screenshot, .reconnect, .cursorCrop, .detectElements, .diffCheck, .setBaseline,
             .getTiming, .wait:
            .read
        case .hover, .nudge, .scroll, .paste, .configure, .batch, .mouseMove, .mouseClick,
             .mouseDoubleClick, .mouseDrag, .keyTap, .keyCombo, .keyType:
            .input
        case .takeControl, .releaseControl:
            .control
        }
    }

    /// Whether the method needs the target connected. The others answer from
    /// what the service knows, or act on the connection itself.
    public var needsConnection: Bool {
        switch self {
        case .hello, .attach, .detach, .status, .reconnect, .getTiming, .configure,
             .takeControl, .releaseControl, .wait:
            false
        default:
            true
        }
    }

    /// Whether the method acts at a point (`x`, `y`) of the display.
    public var needsPoint: Bool {
        switch self {
        case .hover, .scroll, .mouseMove, .mouseClick, .mouseDoubleClick, .mouseDrag:
            true
        default:
            false
        }
    }

    /// Whether the method may be a step of a `batch`: only what is carried
    /// out on the target itself. The rest is answered by the service and has
    /// no place in a sequence of actions.
    public var allowedInBatch: Bool {
        switch self {
        case .status, .reconnect, .getTiming, .configure, .batch:
            false
        default:
            kind == .read || kind == .input
        }
    }

    /// Whether a request needs its session to control the target. A `batch`
    /// does only when one of its steps does: a queue that waits and looks is
    /// open to every session, as its steps are on their own.
    public func needsControl(params: JSONValue) -> Bool {
        guard self == .batch else { return kind == .input }
        let steps = params["steps"]?.arrayValue ?? []
        return steps.contains { step in
            step["method"]?.stringValue.flatMap(ProtocolMethod.init(rawValue:))?.kind == .input
        }
    }
}
