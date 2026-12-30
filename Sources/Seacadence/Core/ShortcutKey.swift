import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem

/// A physical macOS key, independent of the current input source.
struct Shortcut: Hashable, Codable, Sendable {
    let key: Int64

    init?(key: Int64) {
        guard (0...127).contains(key), key != kVK_Escape else { return nil }
        self.key = key
    }

    private init(_ code: Int) { key = Int64(code) }

    static let fn = Shortcut(kVK_Function)
    static let rightOption = Shortcut(kVK_RightOption)

    // Caps Lock reports a latched state, so it isn't a momentary hold key.
    static let modifierKeys: [Shortcut] = [.fn] + pairs.flatMap { [Shortcut($0.left), Shortcut($0.right)] }

    private typealias Pair = (
        left: Int, right: Int, leftBit: Int32, rightBit: Int32,
        flag: CGEventFlags, name: String, symbol: String
    )

    private static let pairs: [Pair] = [
        (kVK_Control, kVK_RightControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK, .maskControl, "Control", "⌃"),
        (kVK_Option, kVK_RightOption, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK, .maskAlternate, "Option", "⌥"),
        (kVK_Command, kVK_RightCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK, .maskCommand, "Command", "⌘"),
        (kVK_Shift, kVK_RightShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK, .maskShift, "Shift", "⇧")
    ]

    private var pair: Pair? { Self.pairs.first { $0.left == key || $0.right == key } }

    var isCapsLock: Bool { key == kVK_CapsLock }
    var isModifier: Bool { !flag.isEmpty }

    var flag: CGEventFlags {
        if self == .fn { return .maskSecondaryFn }
        if isCapsLock { return .maskAlphaShift }
        return pair?.flag ?? []
    }

    func isPressed(in flags: CGEventFlags) -> Bool {
        let mask = flag
        guard !mask.isEmpty, flags.contains(mask) else { return false }
        guard let pair else { return true }
        // Some keyboards supply only the common flag. If either side is reported,
        // the other key staying down must not keep this key held.
        let left = flags.rawValue & UInt64(pair.leftBit) != 0
        let right = flags.rawValue & UInt64(pair.rightBit) != 0
        if !left && !right { return true }
        return key == pair.left ? left : right
    }

    var title: String {
        if let pair { return (key == pair.left ? "Left " : "Right ") + pair.name }
        return Self.labels[Int(key)]?.title ?? Self.printed[Int(key)] ?? "Key \(key)"
    }

    var keycap: String {
        if let pair { return pair.symbol + "\u{202F}" + (key == pair.left ? "L" : "R") }
        return Self.labels[Int(key)]?.cap ?? title
    }

    private static let labels: [Int: (title: String, cap: String)] = [
        kVK_Function: ("Fn", "fn"), kVK_CapsLock: ("Caps Lock", "⇪"),
        kVK_Return: ("Return", "↩"), kVK_Tab: ("Tab", "⇥"),
        kVK_Delete: ("Delete", "⌫"), kVK_ForwardDelete: ("Forward Delete", "⌦"),
        kVK_LeftArrow: ("Left Arrow", "←"), kVK_RightArrow: ("Right Arrow", "→"),
        kVK_UpArrow: ("Up Arrow", "↑"), kVK_DownArrow: ("Down Arrow", "↓"),
        kVK_Home: ("Home", "↖"), kVK_End: ("End", "↘"),
        kVK_PageUp: ("Page Up", "⇞"), kVK_PageDown: ("Page Down", "⇟"),
        kVK_VolumeUp: ("Volume Up", "Vol +"), kVK_VolumeDown: ("Volume Down", "Vol −"),
        kVK_ANSI_KeypadEnter: ("Keypad Enter", "Num ⌤"), kVK_ANSI_KeypadClear: ("Keypad Clear", "Num ⌧")
    ]

    private static let printed: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ISO_Section: "§",
        kVK_Space: "Space", kVK_Help: "Help", kVK_Mute: "Mute", kVK_ContextualMenu: "Menu",
        kVK_JIS_Yen: "¥", kVK_JIS_Underscore: "_", kVK_JIS_Eisu: "Eisu", kVK_JIS_Kana: "Kana",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_ANSI_Keypad0: "Num 0", kVK_ANSI_Keypad1: "Num 1", kVK_ANSI_Keypad2: "Num 2",
        kVK_ANSI_Keypad3: "Num 3", kVK_ANSI_Keypad4: "Num 4", kVK_ANSI_Keypad5: "Num 5",
        kVK_ANSI_Keypad6: "Num 6", kVK_ANSI_Keypad7: "Num 7", kVK_ANSI_Keypad8: "Num 8",
        kVK_ANSI_Keypad9: "Num 9", kVK_ANSI_KeypadDecimal: "Num .", kVK_JIS_KeypadComma: "Num ,",
        kVK_ANSI_KeypadPlus: "Num +", kVK_ANSI_KeypadMinus: "Num −", kVK_ANSI_KeypadMultiply: "Num ×",
        kVK_ANSI_KeypadDivide: "Num ÷", kVK_ANSI_KeypadEquals: "Num ="
    ]

    // Keep the original string representation for the two existing shortcuts.
    // A bad assignment must not invalidate the rest of the user's preferences.
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let code = try? value.decode(Int64.self) {
            self = Shortcut(key: code) ?? .fn
        } else {
            self = (try? value.decode(String.self)) == "rightOption" ? .rightOption : .fn
        }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .fn: try value.encode("fn")
        case .rightOption: try value.encode("rightOption")
        default: try value.encode(key)
        }
    }
}
