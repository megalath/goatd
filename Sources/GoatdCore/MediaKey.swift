import Foundation

/// The top-row keys as they come from the keyboard without fn: brightness, volume,
/// Dictation and so on. macOS does not send them as F-keys, and its hotkey API does
/// not know most of them, so they have codes of their own here.
///
/// Some arrive as ordinary key codes above the normal range. Others arrive as
/// system events with a small number, which is stored from 0x100 up.
public enum MediaKey {
    private static let systemBase: UInt32 = 0x100

    private static let names: [UInt32: String] = [
        131: "Launchpad", 160: "Mission Control", 176: "Dictation", 177: "Spotlight", 178: "Focus",
        systemBase + 0: "Volume up", systemBase + 1: "Volume down", systemBase + 7: "Mute",
        systemBase + 2: "Brightness up", systemBase + 3: "Brightness down",
        systemBase + 16: "Play", systemBase + 17: "Next", systemBase + 18: "Previous",
        systemBase + 19: "Fast forward", systemBase + 20: "Rewind",
        systemBase + 21: "Keyboard light up", systemBase + 22: "Keyboard light down",
    ]

    /// Brightness can arrive both ways for one press. Both get the same code.
    private static let twins: [UInt32: UInt32] = [144: systemBase + 2, 145: systemBase + 3]

    public static func name(for code: UInt32) -> String? { names[code] }

    /// Nil for every ordinary key.
    public static func code(keyCode: UInt32) -> UInt32? {
        if let twin = twins[keyCode] { return twin }
        return keyCode < systemBase && names[keyCode] != nil ? keyCode : nil
    }

    public static func code(systemKey: UInt32) -> UInt32? {
        let code = systemBase + systemKey
        return names[code] == nil ? nil : code
    }
}
