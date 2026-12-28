import AppKit
import CoreGraphics
import Foundation
import GoatdCore

/// Watches this Mac's mouse, and takes the mouse and keyboard away from it
/// while they act on the other Mac.
///
/// These are two separate event taps. The one that takes events sees every key,
/// so it is only switched on during that time. The other one only watches the
/// pointer and cannot delay it. Both run on their own thread: macOS waits for
/// the answer to each event, so a busy main thread would freeze all input.
final class InputCapture {
    /// The pointer moved on this Mac: position and movement.
    var onMove: (CGPoint, CGVector) -> Void = { _, _ in }
    /// Returns whether the event was taken from this Mac.
    var onEvent: (InputEvent) -> Bool = { _ in false }
    /// macOS switched a tap off, which it does when an answer took too long.
    var onInterrupted: () -> Void = {}

    private var watchTap: CFMachPort?
    private var takeTap: CFMachPort?
    private var runLoop: CFRunLoop?
    /// Where the hidden pointer waits. Like the taps, only touched by the caller.
    private var parked: CGPoint?
    private var left = CGPoint.zero
    private var isWatching = false
    /// A jump of the pointer that macOS may still add to the next movement.
    private var jump = CGVector.zero
    private var eventsToCheckForJump = 0
    private var hideAttemptsLeft = 0

    /// False when macOS does not allow it, which means Accessibility is off.
    func install() -> Bool {
        guard watchTap == nil else { return true }
        let watched = Self.mask([.mouseMoved])
        let taken = Self.mask([
            .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
        ]) | CGEventMask(1 << Self.systemDefined)
        // The thread below keeps this object alive for as long as a tap can call it.
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let watch = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: watched, callback: { _, type, event, info in
            Unmanaged<InputCapture>.fromOpaque(info!).takeUnretainedValue().watched(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else { return false }
        guard let take = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: taken, callback: { _, type, event, info in
            let isTaken = Unmanaged<InputCapture>.fromOpaque(info!).takeUnretainedValue().take(type, event)
            return isTaken ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else { CFMachPortInvalidate(watch); return false }
        CGEvent.tapEnable(tap: watch, enable: false)
        CGEvent.tapEnable(tap: take, enable: false)
        isWatching = false
        watchTap = watch
        takeTap = take

        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            for tap in [watch, take] {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            }
            runLoop = CFRunLoopGetCurrent()
            started.signal()
            CFRunLoopRun()
        }
        thread.name = "Goatd input"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
        return true
    }

    func remove() {
        endTaking(pointer: nil)
        for tap in [watchTap, takeTap].compactMap({ $0 }) {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        watchTap = nil
        takeTap = nil
        if let runLoop { CFRunLoopStop(runLoop) }
        runLoop = nil
    }

    /// Only while the pointer can cross, so a Goatd with no other Mac costs nothing.
    func setWatching(_ watching: Bool) {
        guard let watchTap, watching != isWatching else { return }
        isWatching = watching
        CGEvent.tapEnable(tap: watchTap, enable: watching)
    }

    /// Switches on again what should be on.
    func resume() {
        if let watchTap, isWatching { CGEvent.tapEnable(tap: watchTap, enable: true) }
        if let takeTap, parked != nil { CGEvent.tapEnable(tap: takeTap, enable: true) }
    }

    /// Keeps the waiting pointer in place and hidden. Called with every movement,
    /// and returns it without what came from the pointer's own jump.
    func hold(_ event: InputEvent) -> InputEvent {
        guard let parked, case .move(var dx, var dy) = event.action else { return event }
        // Usually the first event after a jump contains it, but not always. Only
        // take it out where that leaves less movement, so real movement stays.
        if eventsToCheckForJump > 0 {
            eventsToCheckForJump -= 1
            let x = dx - jump.dx, y = dy - jump.dy
            if abs(x) + abs(y) < abs(dx) + abs(dy) {
                (dx, dy) = (x, y)
                eventsToCheckForJump = 0
            }
        }
        // The app in front can connect the mouse to the pointer again.
        if let now = CGEvent(source: nil)?.location, abs(now.x - parked.x) > 2 || abs(now.y - parked.y) > 2 {
            CGAssociateMouseAndMouseCursorPosition(0)
            moveAway(from: now, to: parked)
        }
        // Coming from the Dock, macOS refuses to hide the pointer for a moment.
        if hideAttemptsLeft > 0 {
            hideAttemptsLeft -= 1
            CGDisplayShowCursor(CGMainDisplayID())
            CGDisplayHideCursor(CGMainDisplayID())
        }
        return InputEvent(.move(dx: dx, dy: dy), flags: event.flags)
    }

    private func moveAway(from point: CGPoint, to target: CGPoint) {
        CGWarpMouseCursorPosition(target)
        jump = CGVector(dx: target.x - point.x, dy: target.y - point.y)
        eventsToCheckForJump = 5
    }

    func beginTaking() {
        guard let takeTap, parked == nil else { return }
        left = CGEvent(source: nil)?.location ?? .zero
        // Not where it left: that is where the Dock and the menu bar are.
        let screen = CGDisplayBounds(CGMainDisplayID())
        let middle = CGPoint(x: screen.midX.rounded(), y: screen.midY.rounded())
        parked = middle
        CGEvent.tapEnable(tap: takeTap, enable: true)
        CGAssociateMouseAndMouseCursorPosition(0)
        moveAway(from: left, to: middle)
        // A jump sends no event, so the Dock would still think the pointer is on
        // it. Posted after the taps, so Goatd does not see it.
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: middle, mouseButton: .left)?.post(tap: .cgSessionEventTap)
        hideAttemptsLeft = 20
        Self.allowHidingFromBackground
        CGDisplayHideCursor(CGMainDisplayID())
    }

    func endTaking(pointer: CGPoint?) {
        guard parked != nil else { return }
        parked = nil
        if let takeTap { CGEvent.tapEnable(tap: takeTap, enable: false) }
        CGWarpMouseCursorPosition(pointer ?? left)
        // After the warp: this also ends the pause macOS puts on the mouse after one.
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
    }

    // MARK: Taps

    private func watched(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return onInterrupted() }
        // Moves that the other Mac makes here are handled where they are played.
        guard event.getIntegerValueField(.eventSourceUserData) != InputPlayer.mark else { return }
        onMove(event.location, Self.movement(event))
    }

    private func take(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            onInterrupted()
            return false
        }
        guard let input = Self.input(type, event) else { return false }
        return onEvent(input)
    }

    // MARK: Translation

    static let systemDefined = UInt32(NSEvent.EventType.systemDefined.rawValue)
    private static let capsLock: UInt16 = 57

    private static func mask(_ types: [CGEventType]) -> CGEventMask {
        types.reduce(0) { $0 | CGEventMask(1 << $1.rawValue) }
    }

    private static func movement(_ event: CGEvent) -> CGVector {
        CGVector(dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
    }

    /// Nil for events that stay on this Mac.
    static func input(_ type: CGEventType, _ event: CGEvent) -> InputEvent? {
        let flags = event.flags.rawValue
        func button(_ isDown: Bool) -> InputEvent {
            InputEvent(.button(
                number: Int(event.getIntegerValueField(.mouseEventButtonNumber)), isDown: isDown,
                clicks: Int(event.getIntegerValueField(.mouseEventClickState))
            ), flags: flags)
        }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let movement = movement(event)
            return InputEvent(.move(dx: movement.dx, dy: movement.dy), flags: flags)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return button(true)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: return button(false)
        case .scrollWheel:
            return InputEvent(.scroll(.init(
                lines: [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2].map { Int(event.getIntegerValueField($0)) },
                points: [.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2].map(event.getDoubleValueField),
                fixed: [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2].map(event.getDoubleValueField),
                isContinuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                momentum: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase))
            )), flags: flags)
        case .keyDown, .keyUp:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return InputEvent(.key(code: code, isDown: type == .keyDown, isRepeat: isRepeat), flags: flags)
        case .flagsChanged:
            // Caps lock is a state of the keyboard and its light, so it stays
            // here. Its effect travels in the flags of every key.
            guard code != capsLock, let bit = modifierBits[code] else { return nil }
            return InputEvent(.key(code: code, isDown: flags & bit != 0, isRepeat: false), flags: flags)
        default:
            guard type.rawValue == systemDefined, let system = NSEvent(cgEvent: event), system.subtype.rawValue == mediaSubtype else { return nil }
            return InputEvent(.mediaKey(system.data1), flags: flags)
        }
    }

    static let mediaSubtype: Int16 = 8

    /// Left and right are separate, so letting go of one does not look like both.
    private static let modifierBits: [UInt16: UInt64] = [
        59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000,
        63: CGEventFlags.maskSecondaryFn.rawValue,
    ]

    /// macOS lets only the app in front hide the pointer. This lifts that for
    /// Goatd. It is private, so without it the pointer just stays visible.
    private static let allowHidingFromBackground: Void = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(everywhere, "_CGSDefaultConnection"), let set = dlsym(everywhere, "CGSSetConnectionProperty") else {
            NSLog("Goatd: the pointer stays visible while the mouse is on the other Mac")
            return
        }
        let id = unsafeBitCast(connection, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()
}
