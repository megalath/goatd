import AppKit
import CoreGraphics
import GoatdCore

/// Runs hotkeys on the top-row keys without fn, such as Dictation or Mute.
///
/// Carbon's hotkey API never sees these keys. An event tap does, and it can also
/// keep the key from doing its usual job at the same time. It needs Accessibility.
/// It has its own thread, because macOS holds back every key until the tap answers.
final class MediaKeyTap {
    /// Called on the main thread.
    private let onPress: (KeyCombo) -> Void
    private let lock = NSLock()
    private var wanted: Set<KeyCombo> = []
    private var learns = false
    private var lastPress: [UInt32: TimeInterval] = [:]
    private var tap: CFMachPort?

    init(onPress: @escaping (KeyCombo) -> Void) { self.onPress = onPress }

    /// Takes the wanted keys, or whichever is pressed next while a page listens for
    /// a new one. Returns false when macOS does not allow it.
    func update(wanted: Set<KeyCombo>, learns: Bool) -> Bool {
        lock.withLock {
            self.wanted = wanted
            self.learns = learns
            lastPress.removeAll()
        }
        let isNeeded = learns || !wanted.isEmpty
        if isNeeded, tap == nil { install() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: isNeeded) }
        return !isNeeded || tap != nil
    }

    private func install() {
        // Without this check macOS would ask for access when Goatd starts.
        guard AXIsProcessTrusted() else { return }
        let mask = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, InputCapture.systemDefined]
            .reduce(CGEventMask(0)) { $0 | CGEventMask(1) << CGEventMask($1) }
        // Last in line, so keys meant for the other Mac are already gone. Lives as
        // long as the app, like the hotkey manager that owns it.
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
            let isTaken = Unmanaged<MediaKeyTap>.fromOpaque(info!).takeUnretainedValue().take(type, event)
            return isTaken ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passRetained(self).toOpaque()) else { return }
        self.tap = tap
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.name = "Goatd top-row keys"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func take(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { [self] in
                let isNeeded = lock.withLock { learns || !wanted.isEmpty }
                if let tap, isNeeded { CGEvent.tapEnable(tap: tap, enable: true) }
            }
            return false
        }
        guard let press = Self.press(type, event) else { return false }
        let flags = event.flags
        let combo = KeyCombo(
            keyCode: press.code, command: flags.contains(.maskCommand), shift: flags.contains(.maskShift),
            option: flags.contains(.maskAlternate), control: flags.contains(.maskControl)
        )
        let (isTaken, isNew) = lock.withLock { () -> (Bool, Bool) in
            guard learns || wanted.contains(combo) else { return (false, false) }
            let now = ProcessInfo.processInfo.systemUptime
            // One press of a brightness key can arrive as two events.
            guard press.isDown, !press.isRepeat, now - (lastPress[press.code] ?? 0) > 0.1 else { return (true, false) }
            lastPress[press.code] = now
            return (true, true)
        }
        if isNew { DispatchQueue.main.async { [self] in onPress(combo) } }
        return isTaken
    }

    private static func press(_ type: CGEventType, _ event: CGEvent) -> (code: UInt32, isDown: Bool, isRepeat: Bool)? {
        if type == .keyDown || type == .keyUp {
            guard let code = MediaKey.code(keyCode: UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))) else { return nil }
            return (code, type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        }
        guard let system = NSEvent(cgEvent: event), system.type == .systemDefined, system.subtype.rawValue == InputCapture.mediaSubtype else { return nil }
        let data = system.data1
        guard let code = MediaKey.code(systemKey: UInt32((data >> 16) & 0xFFFF)) else { return nil }
        return (code, (data >> 8) & 0xFF == 0x0A, data & 1 != 0)
    }
}
