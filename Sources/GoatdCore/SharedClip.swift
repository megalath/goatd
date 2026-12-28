import Foundation

/// What was copied on one Mac, on its way to the other.
public struct SharedClip: Codable, Equatable, Sendable {
    /// One dictionary for each copied item: the pasteboard type and its data.
    public var items: [[String: Data]]

    public init(items: [[String: Data]]) { self.items = items }

    /// Enough for a screenshot of a large display. More would take so long that
    /// the user pastes the old contents before it arrives.
    public static let limit = 32 * 1024 * 1024

    /// Binary, because JSON would make every picture a third larger once more.
    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    public init(encoded data: Data) throws {
        self = try PropertyListDecoder().decode(SharedClip.self, from: data)
    }
}

/// A piece of an encoded clip.
public struct ClipPart: Codable, Equatable, Sendable {
    public var id: Int
    /// Bytes in the whole clip.
    public var total: Int
    public var data: Data

    public init(id: Int, total: Int, data: Data) {
        self.id = id
        self.total = total
        self.data = data
    }
}

/// Cuts a clip into parts and sends the next one only when an earlier one has
/// arrived. A large picture uses the same connection as the mouse, and would
/// otherwise hold up every movement behind it.
public struct ClipSender {
    /// As JSON it still fits into one message.
    static let partSize = 32 * 1024
    static let partsOnTheWay = 8
    private var id = 0
    private var clip = Data()
    private var sent = 0
    private var arrived = 0

    public init() {}

    public var isSending: Bool { arrived < clip.count }

    /// Replaces a clip that is still being sent.
    public mutating func start(_ clip: Data) -> [ClipPart] {
        id += 1
        self.clip = clip
        sent = 0
        arrived = 0
        return (0..<Self.partsOnTheWay).compactMap { _ in next() }
    }

    public mutating func partArrived(id: Int, bytes: Int) -> ClipPart? {
        guard id == self.id, isSending else { return nil }
        arrived += bytes
        if !isSending { clip = Data(); sent = 0; arrived = 0; return nil }
        return next()
    }

    public mutating func cancel() {
        clip = Data()
        sent = 0
        arrived = 0
    }

    private mutating func next() -> ClipPart? {
        guard sent < clip.count else { return nil }
        let end = min(sent + Self.partSize, clip.count)
        defer { sent = end }
        return ClipPart(id: id, total: clip.count, data: clip.subdata(in: sent..<end))
    }
}

/// Puts the parts together again.
public struct ClipReceiver {
    private var id: Int?
    private var received = Data()

    public init() {}

    /// Returns the encoded clip with its last part.
    public mutating func add(_ part: ClipPart) -> Data? {
        if part.id != id {
            id = part.id
            received = Data()
        }
        guard part.total <= SharedClip.limit, received.count + part.data.count <= part.total else {
            received = Data()
            return nil
        }
        received.append(part.data)
        guard received.count == part.total else { return nil }
        defer { received = Data() }
        return received
    }

    public mutating func cancel() {
        id = nil
        received = Data()
    }
}
