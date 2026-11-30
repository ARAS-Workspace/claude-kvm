import Foundation

// MARK: - Button Masks (VNC RFB protocol)

public enum MouseButton: Int {
    case left   = 1
    case middle = 2
    case right  = 4
    case scrollUp    = 8
    case scrollDown  = 16
    case scrollLeft  = 32
    case scrollRight = 64
}

// MARK: - Timing (deterministic, zero randomness)

public struct InputTiming: Equatable, Sendable {
    // Mouse
    public var clickHoldUs: UInt32     = 50_000   // 50ms
    public var doubleClickGapUs: UInt32 = 50_000  // 50ms
    public var hoverSettleUs: UInt32   = 400_000  // 400ms

    // Drag
    public var dragPositionUs: UInt32  = 30_000   // 30ms
    public var dragPressUs: UInt32     = 50_000   // 50ms
    public var dragStepUs: UInt32      = 5_000    // 5ms
    public var dragSettleUs: UInt32    = 30_000   // 30ms
    public var dragPixelsPerStep: Double = 20.0   // 20px
    public var dragMinSteps: Int       = 10

    // Scroll
    public var scrollPressUs: UInt32   = 10_000   // 10ms
    public var scrollTickUs: UInt32    = 20_000   // 20ms

    // Keyboard
    public var keyHoldUs: UInt32       = 30_000   // 30ms
    public var comboModUs: UInt32      = 10_000   // 10ms

    // Typing
    public var typeKeyUs: UInt32       = 20_000   // 20ms
    public var typeInterKeyUs: UInt32  = 20_000   // 20ms
    public var typeShiftUs: UInt32     = 10_000   // 10ms
    public var pasteSettleUs: UInt32   = 30_000   // 30ms

    // Display
    public var cursorCropRadius: Int   = 150      // px

    public init() {}
}

// MARK: - Scroll Direction

public enum ScrollDirection: String {
    case up, down, left, right

    public var buttonMask: Int {
        switch self {
        case .up:    return MouseButton.scrollUp.rawValue
        case .down:  return MouseButton.scrollDown.rawValue
        case .left:  return MouseButton.scrollLeft.rawValue
        case .right: return MouseButton.scrollRight.rawValue
        }
    }
}

// MARK: - Key Symbol Constants

public enum KeySym {
    public static let shiftLeft: UInt32 = 0xFFE1
    public static let shiftRight: UInt32 = 0xFFE2
    public static let ctrlLeft: UInt32 = 0xFFE3
    public static let ctrlRight: UInt32 = 0xFFE4
    public static let altLeft: UInt32 = 0xFFE9
    public static let altRight: UInt32 = 0xFFEA
    public static let metaLeft: UInt32 = 0xFFE7
    public static let metaRight: UInt32 = 0xFFE8
    public static let superLeft: UInt32 = 0xFFEB
    public static let superRight: UInt32 = 0xFFEC
    public static let tab: UInt32 = 0xFF09
    public static let returnKey: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let backspace: UInt32 = 0xFF08
    public static let delete: UInt32 = 0xFFFF
    public static let home: UInt32 = 0xFF50
    public static let end: UInt32 = 0xFF57
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let arrowLeft: UInt32 = 0xFF51
    public static let arrowUp: UInt32 = 0xFF52
    public static let arrowRight: UInt32 = 0xFF53
    public static let arrowDown: UInt32 = 0xFF54
    public static let space: UInt32 = 0x0020
    public static let insert: UInt32 = 0xFF63
    public static let capsLock: UInt32 = 0xFFE5
    public static let numLock: UInt32 = 0xFF7F
    public static let scrollLock: UInt32 = 0xFF14
    public static let printScreen: UInt32 = 0xFF61
    public static let pause: UInt32 = 0xFF13
    public static let menu: UInt32 = 0xFF67
    public static let f1: UInt32 = 0xFFBE
    public static let f2: UInt32 = 0xFFBF
    public static let f3: UInt32 = 0xFFC0
    public static let f4: UInt32 = 0xFFC1
    public static let f5: UInt32 = 0xFFC2
    public static let f6: UInt32 = 0xFFC3
    public static let f7: UInt32 = 0xFFC4
    public static let f8: UInt32 = 0xFFC5
    public static let f9: UInt32 = 0xFFC6
    public static let f10: UInt32 = 0xFFC7
    public static let f11: UInt32 = 0xFFC8
    public static let f12: UInt32 = 0xFFC9
}

// MARK: - Named Key → KeySym Resolution

// A lookup table written as a switch: one branch per key name.
// swiftlint:disable:next cyclomatic_complexity
public func namedKeyToKeysym(_ name: String) -> UInt32? {
    switch name.lowercased() {
    case "shift", "lshift":      return KeySym.shiftLeft
    case "rshift":               return KeySym.shiftRight
    case "ctrl", "control":      return KeySym.ctrlLeft
    case "rctrl":                return KeySym.ctrlRight
    case "alt", "option", "opt": return KeySym.altLeft
    case "ralt":                 return KeySym.altRight
    case "cmd", "command", "meta", "super": return KeySym.metaLeft
    case "rcmd":                 return KeySym.metaRight
    case "tab":                  return KeySym.tab
    case "return", "enter", "ret": return KeySym.returnKey
    case "escape", "esc":        return KeySym.escape
    case "backspace":            return KeySym.backspace
    case "delete", "del":        return KeySym.delete
    case "home":                 return KeySym.home
    case "end":                  return KeySym.end
    case "pageup", "pgup":       return KeySym.pageUp
    case "pagedown", "pgdn", "pgdown": return KeySym.pageDown
    case "up", "arrowup":        return KeySym.arrowUp
    case "down", "arrowdown":    return KeySym.arrowDown
    case "left", "arrowleft":    return KeySym.arrowLeft
    case "right", "arrowright":  return KeySym.arrowRight
    case "space", "spc":         return KeySym.space
    case "ins", "insert":        return KeySym.insert
    case "capslock", "caps":     return KeySym.capsLock
    case "numlock":              return KeySym.numLock
    case "scrolllock":           return KeySym.scrollLock
    case "printscreen", "print", "prtsc": return KeySym.printScreen
    case "pause", "break":       return KeySym.pause
    case "menu", "contextmenu":  return KeySym.menu
    case "f1":  return KeySym.f1
    case "f2":  return KeySym.f2
    case "f3":  return KeySym.f3
    case "f4":  return KeySym.f4
    case "f5":  return KeySym.f5
    case "f6":  return KeySym.f6
    case "f7":  return KeySym.f7
    case "f8":  return KeySym.f8
    case "f9":  return KeySym.f9
    case "f10": return KeySym.f10
    case "f11": return KeySym.f11
    case "f12": return KeySym.f12
    default:
        if name.count == 1, let ch = name.first {
            return charToKeysym(ch).keysym
        }
        return nil
    }
}

// MARK: - Character → KeySym Resolution

public func charToKeysym(_ ch: Character) -> (keysym: UInt32, shift: Bool) {
    guard let scalar = ch.unicodeScalars.first else { return (0, false) }
    let code = scalar.value

    if code >= 0x20 && code <= 0x7E {
        if ch.isUppercase {
            return (code, true)
        }
        let shiftedSymbols: [Character: UInt32] = [
            "!": 0x21, "@": 0x40, "#": 0x23, "$": 0x24, "%": 0x25,
            "^": 0x5E, "&": 0x26, "*": 0x2A, "(": 0x28, ")": 0x29,
            "_": 0x5F, "+": 0x2B, "{": 0x7B, "}": 0x7D, "|": 0x7C,
            ":": 0x3A, "\"": 0x22, "<": 0x3C, ">": 0x3E, "?": 0x3F,
            "~": 0x7E
        ]
        if let sym = shiftedSymbols[ch] {
            return (sym, true)
        }
        return (code, false)
    }

    if code > 0x7E {
        return (0x01000000 + code, false)
    }

    return (0, false)
}
