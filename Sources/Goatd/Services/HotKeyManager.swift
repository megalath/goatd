import Carbon
import Foundation
import GoatdCore

/// Registers Goatd's global shortcuts through Carbon's hot-key API. Carbon is
/// still the only supported way to receive a key combo while another app is
/// frontmost without requesting Accessibility or Input Monitoring access.
final class HotKeyManager {
    private let onAction: (HotKeyTarget) -> Void
    private var eventHandler: EventHandlerRef?
    private var registeredRefs: [EventHotKeyRef] = []
    private var targetForID: [UInt32: HotKeyTarget] = [:]
    private var currentHotkeys: [HotKeyTarget: KeyCombo] = [:]
    private var suspended = false
    /// Reports shortcuts macOS refused, so the Hotkeys page can say so. A shortcut that
    /// silently does nothing is the hardest failure to diagnose.
    var onRegistrationChanged: ((Set<HotKeyTarget>) -> Void)?
    private var blocked: Set<HotKeyTarget> = []
    private var nextID: UInt32 = 1
    /// A top-row key was pressed while a page listens for a new shortcut.
    var onMediaKeyCaptured: ((KeyCombo) -> Void)?
    private lazy var mediaKeys = MediaKeyTap { [weak self] in self?.handleMediaKey($0) }

    init(onAction: @escaping (HotKeyTarget) -> Void) {
        self.onAction = onAction
        installHandler()
    }

    deinit {
        unregisterAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    /// Replaces all registrations with the supplied map. Called at launch and
    /// every time preferences change.
    func apply(hotkeys: [HotKeyTarget: KeyCombo]) {
        currentHotkeys = hotkeys
        reloadRegistrations()
    }

    /// While a page is listening for a new shortcut, global
    /// registrations are dropped so pressing the old combo does not also fire
    /// the action being reassigned.
    func setSuspended(_ suspend: Bool) {
        guard suspend != suspended else { return }
        suspended = suspend
        reloadRegistrations()
    }

    /// Top-row keys start working once Accessibility is allowed.
    func retryMediaKeys() {
        if blocked.contains(where: { currentHotkeys[$0]?.isMediaKey == true }) { reloadRegistrations() }
    }

    private func handleMediaKey(_ combo: KeyCombo) {
        if suspended {
            onMediaKeyCaptured?(combo)
        } else if let target = currentHotkeys.first(where: { $0.value == combo })?.key {
            onAction(target)
        }
    }

    private func reloadRegistrations() {
        unregisterAll()
        guard !suspended else {
            _ = mediaKeys.update(wanted: [], learns: true)
            return
        }
        blocked.removeAll()
        defer { onRegistrationChanged?(blocked) }
        let media = currentHotkeys.filter(\.value.isMediaKey)
        if !mediaKeys.update(wanted: Set(media.values), learns: false) { blocked.formUnion(media.keys) }
        for (target, combo) in currentHotkeys where combo.isValid && !combo.isMediaKey {
            register(combo, for: target)
        }
    }

    private func register(_ combo: KeyCombo, for target: HotKeyTarget) {
        let id = nextID
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifierFlags,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            blocked.insert(target)
            NSLog("Goatd: could not register hotkey \(combo.displayString) (OSStatus \(status))")
            return
        }
        nextID += 1
        registeredRefs.append(ref)
        targetForID[id] = target
    }

    private func unregisterAll() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        targetForID.removeAll()
    }

    private func installHandler() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.handler,
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        if status != noErr {
            NSLog("Goatd: could not install hotkey event handler (OSStatus \(status))")
        }
    }

    fileprivate func handleHotKey(id: UInt32) {
        guard let target = targetForID[id] else { return }
        // Carbon delivers hot keys on the main thread; hop explicitly so the
        // closure runs on the main actor regardless of how the event arrives.
        DispatchQueue.main.async { [weak self] in
            self?.onAction(target)
        }
    }

    private static let signature: OSType = 0x474F4154 // 'GOAT'

    private static let handler: EventHandlerUPP = { _, event, userData in
        guard let userData, let event else { return noErr }
        let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == HotKeyManager.signature else { return noErr }
        manager.handleHotKey(id: hotKeyID.id)
        return noErr
    }
}
