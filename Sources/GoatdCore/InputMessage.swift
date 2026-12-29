import CryptoKit
import Foundation

/// One action of the mouse or keyboard, without anything that only means
/// something on the Mac it came from, such as a position on screen.
public struct InputEvent: Codable, Equatable, Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case move(dx: Double, dy: Double)
        case button(number: Int, isDown: Bool, clicks: Int)
        case scroll(Scroll)
        case key(code: UInt16, isDown: Bool, isRepeat: Bool)
        /// Volume, brightness and playback keys. The value macOS packs them into.
        case mediaKey(Int)
    }

    public struct Scroll: Codable, Equatable, Sendable {
        public var lines: [Int]
        public var points: [Double]
        public var fixed: [Double]
        public var isContinuous: Bool
        public var phase: Int
        public var momentum: Int

        public init(lines: [Int], points: [Double], fixed: [Double], isContinuous: Bool, phase: Int, momentum: Int) {
            self.lines = lines
            self.points = points
            self.fixed = fixed
            self.isContinuous = isContinuous
            self.phase = phase
            self.momentum = momentum
        }
    }

    public var action: Action
    /// The modifier keys that were down, as Quartz event flags.
    public var flags: UInt64

    public init(_ action: Action, flags: UInt64 = 0) {
        self.action = action
        self.flags = flags
    }

    /// Two moves in a row are one longer move. Used when the network is behind,
    /// so the pointer catches up at once instead of replaying the delay.
    public func merged(with next: InputEvent) -> InputEvent? {
        guard case .move(let dx, let dy) = action, case .move(let nextX, let nextY) = next.action, flags == next.flags else { return nil }
        return InputEvent(.move(dx: dx + nextX, dy: dy + nextY), flags: flags)
    }
}

/// Everything two Goatds say to each other.
public enum InputMessage: Codable, Equatable, Sendable {
    /// Raise this when an older Goatd could not understand the messages.
    public static let version = 2

    case hello(Hello)
    /// Whether macOS lets the sender's Goatd move the pointer and type.
    case ready(Bool)
    case arrange(Arrangement)
    /// The pointer arrives. Without a fraction it appears where it was last.
    case enter(fraction: Double?)
    case input(InputEvent)
    /// The Mac with the mouse takes it back.
    case leave
    /// The other Mac gives the mouse back.
    case release(fraction: Double?)
    case ping
    /// What was copied on the sender's Mac, in parts.
    case clip(ClipPart)
    case clipArrived(id: Int, bytes: Int)

    public struct Hello: Codable, Equatable, Sendable {
        public var version: Int
        public var id: String
        public var name: String
        public var isReady: Bool
        public var arrangement: Arrangement?

        public init(version: Int = InputMessage.version, id: String, name: String, isReady: Bool, arrangement: Arrangement?) {
            self.version = version
            self.id = id
            self.name = name
            self.isReady = isReady
            self.arrangement = arrangement
        }
    }
}

/// Where the other Mac is. Chosen on either Mac; the newest choice counts.
public struct Arrangement: Codable, Equatable, Sendable {
    public var edge: ScreenEdge
    public var chosenAt: Date

    public init(edge: ScreenEdge, chosenAt: Date) {
        self.edge = edge
        self.chosenAt = chosenAt
    }

    /// The same arrangement seen from the other Mac.
    public var mirrored: Arrangement { Arrangement(edge: edge.opposite, chosenAt: chosenAt) }
}

/// Splits a stream of bytes into messages: four bytes of length, then JSON.
public struct MessageFramer {
    public enum Failure: Error { case tooLong }
    /// Far above any real message. Stops a broken sender from filling memory.
    static let limit = 64 * 1024
    private var buffer = Data()

    public init() {}

    public static func encode(_ message: InputMessage) throws -> Data {
        let body = try JSONEncoder().encode(message)
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: 4) + body
    }

    public mutating func append(_ data: Data) throws -> [InputMessage] {
        buffer.append(data)
        var messages: [InputMessage] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= Self.limit else { throw Failure.tooLong }
            guard buffer.count >= 4 + length else { break }
            messages.append(try JSONDecoder().decode(InputMessage.self, from: buffer.dropFirst(4).prefix(length)))
            // A new Data, so its indexes start at zero again.
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return messages
    }
}

/// The secret both Macs share. Whoever has it can type on them, so it is long
/// enough that guessing it from recorded traffic is hopeless.
public struct PairingCode: Equatable, Sendable {
    /// No I, L, O or U: they are easily misread or spell words.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let length = 16
    /// 16 characters without separators.
    public let text: String

    public static func random() -> PairingCode {
        var generator = SystemRandomNumberGenerator()
        return PairingCode(text: String((0..<length).map { _ in alphabet.randomElement(using: &generator)! }))
    }

    /// Maps 16 bytes of uniform key material onto the 32-character alphabet.
    /// Because 32 is a power of two, taking the low 5 bits of each byte is unbiased.
    public static func derived(from entropy: Data) -> PairingCode? {
        guard entropy.count >= length else { return nil }
        return PairingCode(text: String(entropy.prefix(length).map { alphabet[Int($0 & 0x1F)] }))
    }

    private init(text: String) { self.text = text }

    /// Accepts what a person types: any case, any separators, O for 0, I or L for 1.
    public init?(_ typed: String) {
        let cleaned = typed.uppercased().compactMap { character -> Character? in
            switch character {
            case "O": "0"
            case "I", "L": "1"
            default: character == "-" || character.isWhitespace ? nil : character
            }
        }
        guard cleaned.count == Self.length, cleaned.allSatisfy(Self.alphabet.contains) else { return nil }
        text = String(cleaned)
    }

    public var display: String {
        stride(from: 0, to: text.count, by: 4).map { String(text.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    public var key: Data {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(text.utf8)), info: Data("goatd input sharing 1".utf8), outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }
}
