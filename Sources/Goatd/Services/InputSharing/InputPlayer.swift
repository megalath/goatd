import AppKit
import CoreGraphics
import Foundation
import GoatdCore
import IOKit.pwr_mgt

/// Performs the other Mac's mouse and keyboard actions on this Mac.
final class InputPlayer {
    /// Marks these events, so Goatd does not take them for this Mac's own mouse.
    static let mark: Int64 = 0x474F4154

    private let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = InputPlayer.mark
        // By default macOS ignores the real trackpad for a moment after each one.
        source?.localEventsSuppressionInterval = 0
        return source
    }()
    private var buttons: Set<Int> = []
    /// macOS 27 ignores some clicks and drags without a number that is new, and
    /// the same from press to release.
    private var clickNumber: Int64 = 0
    private var lastWake: TimeInterval = 0
    private var activity: IOPMAssertionID = 0

    func showPointer(at point: CGPoint) {
        wakeScreen()
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
        play(InputEvent(.move(dx: 0, dy: 0)), at: point)
    }

    func play(_ input: InputEvent, at point: CGPoint) {
        wakeScreen()
        guard let event = event(for: input, at: point) else { return }
        event.post(tap: .cghidEventTap)
    }

    /// Made events do not count as someone using the Mac, so its screen would
    /// turn off in the middle of typing.
    private func wakeScreen() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastWake > 20 else { return }
        lastWake = now
        IOPMAssertionDeclareUserActivity("Goatd: the other Mac's mouse is here" as CFString, kIOPMUserActiveLocal, &activity)
    }

    private func event(for input: InputEvent, at point: CGPoint) -> CGEvent? {
        let event: CGEvent?
        switch input.action {
        case .move(let dx, let dy):
            // Apps only follow a drag when the move says which button is down.
            let button = buttons.min()
            let type: CGEventType = switch button {
            case nil: .mouseMoved
            case 0: .leftMouseDragged
            case 1: .rightMouseDragged
            default: .otherMouseDragged
            }
            event = mouse(type, button: button ?? 0, at: point)
            if button != nil { event?.setIntegerValueField(.mouseEventNumber, value: clickNumber) }
            event?.setDoubleValueField(.mouseEventDeltaX, value: dx)
            event?.setDoubleValueField(.mouseEventDeltaY, value: dy)
        case .button(let number, let isDown, let clicks):
            guard (0..<32).contains(number) else { return nil }
            if isDown { buttons.insert(number); nextClick() } else { buttons.remove(number) }
            let type: CGEventType = switch number {
            case 0: isDown ? .leftMouseDown : .leftMouseUp
            case 1: isDown ? .rightMouseDown : .rightMouseUp
            default: isDown ? .otherMouseDown : .otherMouseUp
            }
            event = mouse(type, button: number, at: point)
            event?.setIntegerValueField(.mouseEventNumber, value: clickNumber)
            // Two single clicks are not a double click unless this says so.
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        case .scroll(let scroll):
            guard scroll.lines.count == 2, scroll.points.count == 2, scroll.fixed.count == 2 else { return nil }
            event = CGEvent(scrollWheelEvent2Source: source, units: scroll.isContinuous ? .pixel : .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
            // Lines first: setting them also changes the other two.
            event?.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(scroll.lines[0]))
            event?.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(scroll.lines[1]))
            event?.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: scroll.fixed[0])
            event?.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: scroll.fixed[1])
            event?.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: scroll.points[0])
            event?.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: scroll.points[1])
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: scroll.isContinuous ? 1 : 0)
            event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scroll.phase))
            event?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(scroll.momentum))
            event?.location = point
        case .key(let code, let isDown, let isRepeat):
            event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        case .mediaKey(let data):
            event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(input.flags)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: InputCapture.mediaSubtype, data1: data, data2: -1
            )?.cgEvent
            event?.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        }
        event?.flags = CGEventFlags(rawValue: input.flags)
        return event
    }

    /// Continues from the clicks this Mac has counted itself, which go on meanwhile.
    private func nextClick() {
        let counted = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(Int64(0)) {
            $0 + Int64(CGEventSource.counterForEventType(.hidSystemState, eventType: $1))
        }
        clickNumber = max(clickNumber, counted) + 1
    }

    private func mouse(_ type: CGEventType, button: Int, at point: CGPoint) -> CGEvent? {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: CGMouseButton(rawValue: UInt32(button)) ?? .left)
        event?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        return event
    }
}
