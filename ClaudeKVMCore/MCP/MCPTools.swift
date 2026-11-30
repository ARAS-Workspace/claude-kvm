import Foundation

/// The tools a session offers its MCP client, and their schemas.
public enum MCPTools {
    /// Actions of `vnc_command` that take a point of the display.
    static let pointActions: Set<String> = [
        "mouse_click", "mouse_double_click", "mouse_move", "hover", "mouse_drag", "scroll"
    ]
    static let commandActions = [
        "screenshot", "cursor_crop", "diff_check", "set_baseline", "detect_elements",
        "mouse_click", "mouse_double_click", "mouse_move", "hover", "nudge", "mouse_drag", "scroll",
        "key_tap", "key_combo", "key_type", "paste", "wait"
    ]
    /// `action_queue` returns text only, so it takes no action that returns a picture.
    static let queueActions = commandActions.filter { !["screenshot", "cursor_crop", "detect_elements"].contains($0) }

    public static func list(view: ViewScaling?) -> JSONValue {
        .array([command(view), queue(), status, reconnect, takeControl, configure])
    }

    private static func tool(_ name: String, _ description: String, _ schema: JSONValue) -> JSONValue {
        ["name": .string(name), "description": .string(description), "inputSchema": schema]
    }

    private static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string))]
    }

    private static func field(_ type: String, _ description: String) -> JSONValue {
        ["type": .string(type), "description": .string(description)]
    }

    private static func choice(_ values: [String], _ description: String) -> JSONValue {
        ["type": "string", "enum": .array(values.map(JSONValue.string)), "description": .string(description)]
    }

    private static var actionFields: [String: JSONValue] {
        [
            "x": field("integer", "X coordinate"), "y": field("integer", "Y coordinate"),
            "toX": field("integer", "Drag target X"), "toY": field("integer", "Drag target Y"),
            "dx": field("integer", "Relative X offset (nudge)"), "dy": field("integer", "Relative Y offset (nudge)"),
            "button": choice(["left", "right", "middle"], "Mouse button"),
            "key": field("string", "Key name or combo string (e.g. \"cmd+c\")"),
            "keys": ["type": "array", "items": ["type": "string"], "description": "Key names of a combo"],
            "text": field("string", "Text to type or paste"),
            "direction": choice(["up", "down", "left", "right"], "Scroll direction"),
            "amount": field("integer", "Scroll amount (default 3)"),
            "ms": field("integer", "Wait duration in ms (default 500)")
        ]
    }

    private static func command(_ view: ViewScaling?) -> JSONValue {
        let display = view.map { "Display: \($0.scaled.width)×\($0.scaled.height)px." }
            ?? "The display size is known once the target is connected; see status."
        let description = """
            Control a remote desktop via VNC. \(display)
            All coordinates are in this scaled space.

            ACTIONS:
              screenshot                              → full screen PNG
              cursor_crop                             → crop around cursor with crosshair
              diff_check                              → detect screen changes since baseline
              set_baseline                            → save current screen for diff comparison
              mouse_click    {x, y, button?}          → click (left|right|middle)
              mouse_double_click {x, y}               → double click
              mouse_move     {x, y}                   → move cursor
              hover          {x, y}                   → move cursor + settle wait
              nudge          {dx, dy}                 → relative cursor move
              mouse_drag     {x, y, toX, toY}         → drag from start to end
              scroll         {x, y, direction, amount?} → scroll (up|down|left|right)
              key_tap        {key}                    → single key press (enter|escape|tab|space|...)
              key_combo      {key} or {keys:[...]}    → modifier combo (e.g. "cmd+c" or ["cmd","shift","3"])
              key_type       {text}                   → type text character by character
              paste          {text}                   → paste text via clipboard
              detect_elements                         → OCR text detection with bounding boxes
              wait           {ms?}                    → pause (default 500ms)

            Use screenshot → analyze → act → verify pattern.
            """
        var properties = actionFields
        properties["action"] = choice(commandActions, "The action to perform")
        return tool("vnc_command", description, object(properties, required: ["action"]))
    }

    private static func queue() -> JSONValue {
        let description = """
            Execute multiple VNC actions in sequence as one gesture. Returns text results only (no screenshots).
            Stops on first error. Use for batching confident action sequences.

            Examples:
              Navigate: [click(640,91), ctrl+a, paste("url"), return]
              Type:     [click(300,200), key_type("hello"), tab, key_type("world")]
            """
        var properties = actionFields
        properties["action"] = choice(queueActions, "The action to perform")
        let actions: JSONValue = [
            "type": "array", "minItems": .int(1), "maxItems": .int(20),
            "items": object(properties, required: ["action"]),
            "description": "Ordered actions to execute sequentially"
        ]
        return tool("action_queue", description, object(["actions": actions], required: ["actions"]))
    }

    private static let status = tool(
        "status",
        "Connection state of the target, its display size, who controls it, and why it is not connected if it is not.",
        object([:])
    )

    private static let reconnect = tool(
        "reconnect",
        "Try to connect to the target now. The way out after a refused password has been corrected.",
        object([:])
    )

    private static let takeControl = tool(
        "take_control",
        """
        Take control of the target from another session. Only one session at a time may send mouse and \
        keyboard input; the others can still look. Control passes when the other session's gesture ends.
        """,
        object([:])
    )

    private static var configure: JSONValue {
        var properties: [String: JSONValue] = [
            "reset": field("boolean", "Reset the timing to its defaults"),
            "max_dimension": field("integer", "Longest side of this session's view of the display, in pixels")
        ]
        for setting in TimingSettings.settings {
            properties[setting.name] = field("number", "Timing of input on the target")
        }
        return tool(
            "configure",
            """
            Show or change settings. Without arguments: the current settings. max_dimension changes the size \
            of this session's screenshots and coordinates. The timing settings belong to the target and apply \
            to every session; only the session in control may change them.
            """,
            object(properties)
        )
    }
}
