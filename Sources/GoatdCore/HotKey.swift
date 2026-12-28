import Foundation

/// Modifier mask values shared with Carbon hot keys. They are kept as plain
/// constants in Core so tests and model code do not need to import Carbon.
public enum KeyModifiers {
    public static let command: UInt32 = 0x0100
    public static let shift: UInt32 = 0x0200
    public static let option: UInt32 = 0x0800
    public static let control: UInt32 = 0x1000

    public static let supportedMask: UInt32 = command | shift | option | control
}

/// A global shortcut. `keyCode` is a macOS virtual key code and
/// `modifierFlags` uses Carbon's modifier mask so it can be registered
/// directly with `RegisterEventHotKey`.
public struct KeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifierFlags: UInt32

    public init(keyCode: UInt32, modifierFlags: UInt32) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags & KeyModifiers.supportedMask
    }

    public init(
        keyCode: UInt32,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        var flags: UInt32 = 0
        if command { flags |= KeyModifiers.command }
        if shift { flags |= KeyModifiers.shift }
        if option { flags |= KeyModifiers.option }
        if control { flags |= KeyModifiers.control }
        self.init(keyCode: keyCode, modifierFlags: flags)
    }

    /// F-keys and the other top-row keys work alone. Any other key needs Command, Option, or Control: alone or
    /// with Shift it would swallow ordinary typing.
    public var isValid: Bool {
        KeyName.isFunctionKey(keyCode) || isMediaKey
            || modifierFlags & (KeyModifiers.command | KeyModifiers.option | KeyModifiers.control) != 0
    }

    /// A top-row key without fn. Only an event tap can receive it.
    public var isMediaKey: Bool { MediaKey.name(for: keyCode) != nil }

    public var displayString: String {
        var result = ""
        if modifierFlags & KeyModifiers.control != 0 { result += "⌃" }
        if modifierFlags & KeyModifiers.option != 0 { result += "⌥" }
        if modifierFlags & KeyModifiers.shift != 0 { result += "⇧" }
        if modifierFlags & KeyModifiers.command != 0 { result += "⌘" }
        result += KeyName.name(for: keyCode)
        return result
    }
}

/// Human-readable names for common virtual key codes.
public enum KeyName {
    private static let names: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "⎋", 64: "F17", 65: ".", 67: "*", 69: "+",
        71: "Clear", 75: "/", 76: "⌤", 78: "-", 79: "F18", 80: "F19",
        81: "=", 82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5",
        88: "6", 89: "7", 90: "F20", 91: "8", 92: "9", 96: "F5",
        97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘",
        120: "F2", 121: "⇟", 122: "F1", 123: "←", 124: "→", 125: "↓",
        126: "↑",
    ]

    public static func name(for keyCode: UInt32) -> String {
        names[keyCode] ?? MediaKey.name(for: keyCode) ?? "Key \(keyCode)"
    }

    /// F1 to F20.
    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        guard let name = names[keyCode], name.hasPrefix("F") else { return false }
        return Int(name.dropFirst()) != nil
    }
}
