import Foundation

/// A hotkey the user made: what it does and the keys that do it.
///
/// It is saved with the preferences, as plain text. The Hotkeys page says so,
/// because this is not a place for passwords.
public struct CustomHotkey: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case pasteText
        case openFile
        case openWebsite
    }

    public let id: UUID
    public let kind: Kind
    /// The text to paste, the path to open or the address to open.
    public var value: String
    /// Nil until the user has chosen keys, or when another hotkey took them.
    public var combo: KeyCombo?

    public init(id: UUID = UUID(), kind: Kind, value: String = "", combo: KeyCombo? = nil) {
        self.id = id
        self.kind = kind
        self.value = value
        self.combo = combo
    }

    public var isEmpty: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// One short line for messages.
    public var title: String {
        guard !isEmpty else { return "New hotkey" }
        switch kind {
        case .pasteText:
            let line = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
            return "Paste “\(line.count > 30 ? line.prefix(30) + "…" : line)”"
        case .openFile:
            return "Open \(URL(fileURLWithPath: value).deletingPathExtension().lastPathComponent)"
        case .openWebsite:
            return "Open \(value)"
        }
    }

    /// People type "example.com". Without a scheme macOS would look for a file.
    public var websiteURL: URL? {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        let hasScheme = address.contains("://") || address.lowercased().hasPrefix("mailto:")
        return URL(string: hasScheme ? address : "https://\(address)")
    }
}

/// Anything keys can be bound to. One type for both kinds, so the same keys can
/// never be given to one of Goatd's actions and to a hotkey the user made.
public enum HotKeyTarget: Hashable, Sendable {
    case action(HotKeyAction)
    case custom(UUID)
}

public enum TypedText {
    /// macOS cuts off the text of one keyboard event after 20 UTF-16 units.
    public static let eventLimit = 20

    /// Splits text into pieces that fit one keyboard event, never inside an emoji
    /// or an accented letter.
    public static func pieces(_ text: String) -> [String] {
        var pieces: [String] = []
        var piece = ""
        for character in text {
            if !piece.isEmpty, piece.utf16.count + character.utf16.count > eventLimit {
                pieces.append(piece)
                piece = ""
            }
            piece.append(character)
        }
        if !piece.isEmpty { pieces.append(piece) }
        return pieces
    }

    /// Whether typing gives exactly this text. A typed line break can send a chat
    /// message and a tab can leave the field. Apps also autocorrect typed words at a
    /// space, and replace quotes and double hyphens. Pasted text is left alone.
    public static func canType(_ text: String) -> Bool {
        !text.contains("--") && !text.contains("..") && text.allSatisfy {
            $0.isLetter || $0.isNumber || "@._+-/:#!$%&=?~*^".contains($0)
        }
    }
}
