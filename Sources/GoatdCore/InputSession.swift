import CoreGraphics
import Foundation

/// Decides which Mac the mouse and keyboard act on.
///
/// Both Macs run one of these. It only takes in what happened and answers with
/// what to do, so every rule about crossing, held keys and lost connections can
/// be checked without a second Mac or a moving pointer.
public struct InputSession {
    public enum Phase: Equatable, Sendable {
        /// The mouse and keyboard act on their own Mac.
        case local
        /// This Mac's mouse and keyboard act on the other Mac.
        case controlling
        /// The other Mac's mouse and keyboard act on this Mac.
        case controlled
    }

    public enum Effect: Equatable, Sendable {
        case send(InputMessage)
        /// Take the mouse and keyboard away from this Mac.
        case capture
        /// Give them back. The pointer goes to the point, or stays where it is.
        case stopCapture(pointer: CGPoint?)
        case showPointer(at: CGPoint)
        case play(InputEvent, at: CGPoint)
    }

    private enum Held: Hashable { case key(UInt16), button(Int) }

    public private(set) var phase = Phase.local
    public var layout = ScreenLayout(displays: [])
    /// Nil until the user has said where the other Mac is. Nothing crosses then.
    public var edge: ScreenEdge?
    public var span = EdgeSpan.whole
    public var needsPush = true
    /// Whether macOS lets Goatd control the other Mac, and this one.
    public var peerIsReady = false
    public var isReady = false
    /// Settles who wins when both Macs cross at the same moment.
    public var winsTies = false

    private var push = EdgePush()
    private var exitDisplay: CGRect?
    /// Pressed here while controlling, or pressed by the other Mac while controlled.
    private var held: Set<Held> = []
    private var pointer = CGPoint.zero
    private var lastInputAt: TimeInterval = 0

    public init() {}

    // MARK: This Mac's own mouse and keyboard

    /// The pointer moved on this Mac while its mouse acts here.
    public mutating func localMove(to point: CGPoint, dx: CGFloat, dy: CGFloat, at time: TimeInterval) -> [Effect] {
        guard phase == .local, isReady, peerIsReady, let edge, let exit = layout.exit(at: point, edge: edge, span: span) else {
            push.reset()
            return []
        }
        guard push.push(outward: edge.outward(dx: dx, dy: dy), at: time, needsForce: needsPush) else { return [] }
        return startControlling(fraction: exit.fraction, from: exit.display)
    }

    /// The shortcut: moves the mouse and keyboard to whichever Mac does not have them.
    public mutating func toggle() -> [Effect] {
        switch phase {
        case .local: isReady && peerIsReady ? startControlling(fraction: nil, from: nil) : []
        case .controlling: stopControlling(pointer: nil) + [.send(.leave)]
        case .controlled: giveBack(fraction: nil)
        }
    }

    /// An event taken from this Mac. False means this Mac should still get it.
    public mutating func captured(_ event: InputEvent) -> (isTaken: Bool, effects: [Effect]) {
        guard phase == .controlling else { return (false, []) }
        if let (item, isDown) = Self.holdable(event) {
            if isDown {
                if case .key(_, _, true) = event.action, !held.contains(item) {
                    // Held since before the crossing. It belongs to this Mac.
                    return (true, [])
                }
                held.insert(item)
            } else if held.remove(item) == nil {
                // Pressed before the crossing. Without this it stays down here.
                return (false, [])
            }
        }
        return (true, [.send(.input(event))])
    }

    // MARK: The other Mac

    public mutating func received(_ message: InputMessage, pointer actual: @autoclosure () -> CGPoint, at time: TimeInterval) -> [Effect] {
        switch message {
        case .enter(let fraction):
            // Both crossed at once. The other side ignores ours in the same way.
            if phase == .controlling, winsTies { return [] }
            guard isReady else { return [.send(.release(fraction: nil))] }
            var effects = phase == .controlling ? stopControlling(pointer: nil) : []
            effects += releaseHeld()
            phase = .controlled
            push.reset()
            lastInputAt = time
            pointer = actual()
            if let fraction, let edge, let point = layout.entry(fraction: fraction, edge: edge, span: span) { pointer = point }
            return effects + [.showPointer(at: pointer)]
        case .input(let event):
            guard phase == .controlled else { return [] }
            return play(event, actual: actual, at: time)
        case .leave:
            return phase == .controlled ? stopBeingControlled() : []
        case .release(let fraction):
            guard phase == .controlling else { return [] }
            guard let fraction, let edge else { return stopControlling(pointer: nil) }
            return stopControlling(pointer: layout.entry(fraction: fraction, edge: edge, span: span, preferring: exitDisplay))
        case .hello, .ready, .arrange, .ping, .clip, .clipArrived:
            return []
        }
    }

    /// The connection ended. Both Macs get their own mouse and keyboard back.
    public mutating func disconnected() -> [Effect] {
        peerIsReady = false
        push.reset()
        switch phase {
        case .local: return []
        case .controlling: return stopControlling(pointer: nil)
        case .controlled: return stopBeingControlled()
        }
    }

    // MARK: Steps

    private mutating func startControlling(fraction: CGFloat?, from display: CGRect?) -> [Effect] {
        phase = .controlling
        exitDisplay = display
        held = []
        push.reset()
        return [.send(.enter(fraction: fraction.map(Double.init))), .capture]
    }

    private mutating func stopControlling(pointer: CGPoint?) -> [Effect] {
        phase = .local
        held = []
        push.reset()
        return [.stopCapture(pointer: pointer)]
    }

    private mutating func giveBack(fraction: CGFloat?) -> [Effect] {
        stopBeingControlled() + [.send(.release(fraction: fraction.map(Double.init)))]
    }

    private mutating func stopBeingControlled() -> [Effect] {
        phase = .local
        push.reset()
        return releaseHeld()
    }

    /// Lets go of everything the other Mac still holds down here.
    private mutating func releaseHeld() -> [Effect] {
        let items = held
        held = []
        return items.map { item in
            switch item {
            case .key(let code): .play(InputEvent(.key(code: code, isDown: false, isRepeat: false)), at: pointer)
            case .button(let number): .play(InputEvent(.button(number: number, isDown: false, clicks: 1)), at: pointer)
            }
        }
    }

    private mutating func play(_ event: InputEvent, actual: () -> CGPoint, at time: TimeInterval) -> [Effect] {
        // This Mac's own trackpad may have moved the pointer in the meantime.
        if time - lastInputAt > 0.5 { pointer = actual() }
        lastInputAt = time
        if let (item, isDown) = Self.holdable(event) {
            if isDown { held.insert(item) } else { held.remove(item) }
        }
        guard case .move(let dx, let dy) = event.action else { return [.play(event, at: pointer)] }
        pointer = layout.moved(pointer, dx: dx, dy: dy)
        let effects = [Effect.play(event, at: pointer)]
        // Something that is being dragged cannot come along, so stay with it.
        guard !isDragging, let edge, let exit = layout.exit(at: pointer, edge: edge, span: span) else {
            push.reset()
            return effects
        }
        guard push.push(outward: edge.outward(dx: dx, dy: dy), at: time, needsForce: needsPush) else { return effects }
        return effects + giveBack(fraction: exit.fraction)
    }

    private var isDragging: Bool {
        held.contains { if case .button = $0 { true } else { false } }
    }

    private static func holdable(_ event: InputEvent) -> (Held, isDown: Bool)? {
        switch event.action {
        case .key(let code, let isDown, _): (.key(code), isDown)
        case .button(let number, let isDown, _): (.button(number), isDown)
        case .move, .scroll, .mediaKey: nil
        }
    }
}
