import Foundation

/// The timing of input on one target, in the units and under the names
/// `configure` and `get_timing` use. It belongs to the connection: every
/// session of a target sees the same values.
public struct TimingSettings: Equatable, Sendable {
    /// Key paths are immutable values; the compiler cannot see that they are Sendable.
    public struct Setting: @unchecked Sendable {
        public let name: String
        public let range: ClosedRange<Double>
        let value: WritableKeyPath<InputTiming, Double>

        public var summary: String { TimingSettings.summaries[name] ?? name }
    }

    /// Milliseconds, except where the name says otherwise.
    public static let settings: [Setting] = [
        Setting(name: "click_hold_ms", range: 0...5000, value: \.clickHoldMs),
        Setting(name: "double_click_gap_ms", range: 0...5000, value: \.doubleClickGapMs),
        Setting(name: "hover_settle_ms", range: 0...5000, value: \.hoverSettleMs),
        Setting(name: "drag_position_ms", range: 0...5000, value: \.dragPositionMs),
        Setting(name: "drag_press_ms", range: 0...5000, value: \.dragPressMs),
        Setting(name: "drag_step_ms", range: 0...1000, value: \.dragStepMs),
        Setting(name: "drag_settle_ms", range: 0...5000, value: \.dragSettleMs),
        Setting(name: "drag_pixels_per_step", range: 1...500, value: \.dragPixelsPerStep),
        Setting(name: "drag_min_steps", range: 1...500, value: \.dragMinStepsValue),
        Setting(name: "scroll_press_ms", range: 0...1000, value: \.scrollPressMs),
        Setting(name: "scroll_tick_ms", range: 0...1000, value: \.scrollTickMs),
        Setting(name: "key_hold_ms", range: 0...5000, value: \.keyHoldMs),
        Setting(name: "combo_mod_ms", range: 0...1000, value: \.comboModMs),
        Setting(name: "type_key_ms", range: 0...1000, value: \.typeKeyMs),
        Setting(name: "type_inter_key_ms", range: 0...1000, value: \.typeInterKeyMs),
        Setting(name: "type_shift_ms", range: 0...1000, value: \.typeShiftMs),
        Setting(name: "paste_settle_ms", range: 0...5000, value: \.pasteSettleMs),
        Setting(name: "cursor_crop_radius", range: 8...2000, value: \.cursorCropRadiusValue)
    ]

    /// What each setting does, for the one who is asked to choose its value.
    public static let summaries: [String: String] = [
        "click_hold_ms": "How long a click holds the button down, in ms",
        "double_click_gap_ms": "Pause between the two clicks of a double click, in ms",
        "hover_settle_ms": "Wait after hover moves the cursor, in ms",
        "drag_position_ms": "Wait at the start point before a drag presses, in ms",
        "drag_press_ms": "How long a drag holds before it starts to move, in ms",
        "drag_step_ms": "Pause between the points of a drag, in ms",
        "drag_settle_ms": "Wait at the end point before a drag releases, in ms",
        "drag_pixels_per_step": "Distance between the points of a drag, in native pixels",
        "drag_min_steps": "Fewest points a drag is made of",
        "scroll_press_ms": "How long each scroll tick is held, in ms",
        "scroll_tick_ms": "Pause between scroll ticks, in ms",
        "key_hold_ms": "How long a key tap holds the key down, in ms",
        "combo_mod_ms": "Pause after each modifier of a key combo, in ms",
        "type_key_ms": "How long each typed key is held, in ms",
        "type_inter_key_ms": "Pause between typed characters, in ms",
        "type_shift_ms": "Pause around Shift while typing, in ms",
        "paste_settle_ms": "Wait between setting the clipboard and pasting, in ms",
        "cursor_crop_radius": "Half the side of the cursor_crop picture, in native pixels"
    ]

    public private(set) var timing = InputTiming()

    public init() {}

    public var json: JSONValue {
        .object(Dictionary(uniqueKeysWithValues: Self.settings.map { setting in
            let value = timing[keyPath: setting.value]
            return (setting.name, value == value.rounded() ? .int(Int(value)) : .double(value))
        }))
    }

    /// Applies the settings `params` names, or none of them. `reset` returns to
    /// the defaults first. Returns the names that were set.
    public mutating func apply(_ params: JSONValue) -> Result<[String], ProtocolError> {
        let reset = params["reset"]?.boolValue == true
        var updated = reset ? InputTiming() : timing
        var names: [String] = reset ? ["reset"] : []
        for setting in Self.settings {
            guard let given = params[setting.name] else { continue }
            guard let value = given.doubleValue, setting.range.contains(value) else {
                let range = "\(Int(setting.range.lowerBound)) to \(Int(setting.range.upperBound))"
                return .failure(ProtocolError(
                    .invalidParams, "\(setting.name) is a number from \(range).", data: ["param": .string(setting.name)]
                ))
            }
            updated[keyPath: setting.value] = value
            names.append(setting.name)
        }
        guard !names.isEmpty else {
            return .failure(ProtocolError(.invalidParams, "configure names at least one timing setting, or reset."))
        }
        timing = updated
        return .success(names)
    }
}

/// `InputTiming` keeps microseconds; these read and write it in the protocol's units.
extension InputTiming {
    var clickHoldMs: Double { get { Double(clickHoldUs) / 1000 } set { clickHoldUs = UInt32(newValue * 1000) } }
    var doubleClickGapMs: Double {
        get { Double(doubleClickGapUs) / 1000 } set { doubleClickGapUs = UInt32(newValue * 1000) }
    }
    var hoverSettleMs: Double { get { Double(hoverSettleUs) / 1000 } set { hoverSettleUs = UInt32(newValue * 1000) } }
    var dragPositionMs: Double {
        get { Double(dragPositionUs) / 1000 } set { dragPositionUs = UInt32(newValue * 1000) }
    }
    var dragPressMs: Double { get { Double(dragPressUs) / 1000 } set { dragPressUs = UInt32(newValue * 1000) } }
    var dragStepMs: Double { get { Double(dragStepUs) / 1000 } set { dragStepUs = UInt32(newValue * 1000) } }
    var dragSettleMs: Double { get { Double(dragSettleUs) / 1000 } set { dragSettleUs = UInt32(newValue * 1000) } }
    var dragMinStepsValue: Double { get { Double(dragMinSteps) } set { dragMinSteps = Int(newValue) } }
    var scrollPressMs: Double { get { Double(scrollPressUs) / 1000 } set { scrollPressUs = UInt32(newValue * 1000) } }
    var scrollTickMs: Double { get { Double(scrollTickUs) / 1000 } set { scrollTickUs = UInt32(newValue * 1000) } }
    var keyHoldMs: Double { get { Double(keyHoldUs) / 1000 } set { keyHoldUs = UInt32(newValue * 1000) } }
    var comboModMs: Double { get { Double(comboModUs) / 1000 } set { comboModUs = UInt32(newValue * 1000) } }
    var typeKeyMs: Double { get { Double(typeKeyUs) / 1000 } set { typeKeyUs = UInt32(newValue * 1000) } }
    var typeInterKeyMs: Double {
        get { Double(typeInterKeyUs) / 1000 } set { typeInterKeyUs = UInt32(newValue * 1000) }
    }
    var typeShiftMs: Double { get { Double(typeShiftUs) / 1000 } set { typeShiftUs = UInt32(newValue * 1000) } }
    var pasteSettleMs: Double { get { Double(pasteSettleUs) / 1000 } set { pasteSettleUs = UInt32(newValue * 1000) } }
    var cursorCropRadiusValue: Double { get { Double(cursorCropRadius) } set { cursorCropRadius = Int(newValue) } }
}
