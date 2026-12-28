import Foundation
import GoatdCore
import IOKit.pwr_mgt

/// Keeps the Mac and its screen awake until it is turned off. There is no timer.
///
/// The screen counts too: when it turns off, the Mac can lock at once, which
/// looks just like sleep. The power assertions belong to this process and end
/// with it. The lid needs more than an assertion, see `LidGuard`.
@MainActor
final class KeepAwakeManager: ObservableObject {
    @Published private(set) var isActive = false
    /// When it was last switched, for the animation. Long ago at launch, so
    /// starting Goatd does not play it.
    @Published private(set) var switchedAt = Date(timeIntervalSinceReferenceDate: 0)
    /// Briefly true after turning off, so the menu bar can show the X.
    @Published private(set) var justTurnedOff = false
    @Published private(set) var lastError: String?
    /// Plugging in with the lid closed still puts the Mac to sleep. Kept while
    /// off, so turning on again does not first claim more than it can do.
    @Published private(set) var needsLidPermission = false
    @Published private(set) var isAskingForPermission = false
    /// The password was given, but macOS still refuses.
    @Published private(set) var permissionFailed = false

    private let lid = LidHold()
    /// Whoever holds this open keeps the lid held, so a restart can bridge the gap.
    var lidLine: FileHandle? { lid.line }
    private var assertions: [IOPMAssertionID] = []
    private var coversLid = false
    private var triedPermission = false

    init() {
        lid.onResult = { [weak self] cover in
            self?.needsLidPermission = cover == .untilPluggedIn
            self?.permissionFailed = cover == .untilPluggedIn && self?.triedPermission == true
            self?.lastError = cover == .failed ? "This Mac stays awake, but only with the lid open. Turn keep awake off and on to try again." : nil
        }
    }

    /// Picks up the saved state when Goatd starts.
    func resume(active: Bool, withLidClosed: Bool) {
        if active { setActive(true, withLidClosed: withLidClosed, animated: false) }
        lid.recover()
    }

    func setActive(_ active: Bool, withLidClosed: Bool, animated: Bool = true) {
        coversLid = withLidClosed
        if active != isActive {
            lastError = nil
            if active { guard holdAssertions() else { return } } else { releaseAssertions() }
            isActive = active
            if animated {
                switchedAt = Date()
                if active { justTurnedOff = false } else { showOffMark() }
            }
        }
        if isActive && coversLid {
            lid.start()
        } else {
            lid.stop()
            lastError = nil
        }
    }

    /// macOS asks for the password. Goatd never sees it.
    func allowWithLidClosed() {
        guard !isAskingForPermission else { return }
        isAskingForPermission = true
        permissionFailed = false
        triedPermission = false
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The script is an argument, so nothing in it needs escaping.
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt \"Goatd wants to keep this Mac awake when you plug it in with the lid closed.\" with administrator privileges",
            "-e", "end run",
            LidPermission.installScript(uid: getuid())
        ]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        process.terminationHandler = { [weak self] ended in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            // AppleScript's number for a dialog the user cancelled.
            let cancelled = ended.terminationStatus != 0 && text.contains("-128")
            if ended.terminationStatus != 0, !cancelled { NSLog("Goatd: the lid permission was not saved: \(text)") }
            Task { @MainActor [weak self] in self?.permissionAnswered(cancelled: cancelled) }
        }
        do { try process.run() } catch {
            isAskingForPermission = false
            permissionFailed = true
            NSLog("Goatd: could not ask for the lid permission: \(error)")
        }
    }

    /// A new helper finds out whether the permission is there.
    private func permissionAnswered(cancelled: Bool) {
        isAskingForPermission = false
        guard !cancelled else { return }
        triedPermission = true
        guard isActive, coversLid else { return }
        lid.stop()
        lid.start()
    }

    private func showOffMark() {
        justTurnedOff = true
        let moment = switchedAt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, self.switchedAt == moment else { return }
            self.justTurnedOff = false
        }
    }

    /// Holds both or neither, so "on" always means both are held.
    private func holdAssertions() -> Bool {
        // The system one still counts when the screen is off anyway, as with the lid closed.
        for type in [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep] {
            var assertion: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                type as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Goatd keeps this Mac awake" as CFString,
                &assertion
            )
            guard result == kIOReturnSuccess else {
                releaseAssertions()
                lastError = "Could not keep this Mac awake (IOKit error \(result))."
                return false
            }
            assertions.append(assertion)
        }
        return true
    }

    private func releaseAssertions() {
        for assertion in assertions { IOPMAssertionRelease(assertion) }
        assertions = []
    }
}
