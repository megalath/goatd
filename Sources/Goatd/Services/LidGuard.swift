import CoreGraphics
import Foundation
import GoatdCore
import IOKit.pwr_mgt
import IOKit.ps

/// Keeps the Mac awake while its lid is closed.
///
/// Power assertions do not cover the lid. The kernel has a separate switch for
/// it, which needs no password but outlives the process that set it. If Goatd
/// crashed while holding it, the Mac would stay awake in a bag until a restart.
/// So a second Goatd process holds the switch and puts it back when its input
/// closes, which macOS does however Goatd ends.
///
/// macOS also clears that switch itself about a second after a charger is
/// plugged in, and a closed Mac then sleeps within milliseconds. Setting it again
/// is always too late. Turning off all sleep survives that but needs admin
/// rights, so the helper does it too once `LidPermission` is installed.
enum LidGuard {
    fileprivate static let argument = "--lid-guard"
    fileprivate static let releaseArgument = "--release"
    static var isThisProcess: Bool { CommandLine.arguments.dropFirst().first == argument }

    private static var releasing = false
    /// False once macOS refused, so it is not asked again every few seconds.
    private static var mayDisableSleep = true
    /// Whether this helper turned all sleep off. macOS can take a moment to show it.
    private static var disabledAllSleep = false
    private static var sources: [DispatchSourceProtocol] = []
    private static let takeover = Notification.Name("com.megalath.goatd.lid-guard-takeover")

    /// The helper's whole life. It never becomes an app.
    static func run() -> Never {
        // Leaves the app's process group, so ending that does not end this first.
        setsid()
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler { releasing = true; tick() }
        terminate.resume()
        sources.append(terminate)

        if CommandLine.arguments.contains(releaseArgument) {
            releasing = true
        } else {
            let result = setLidSleepDisabled(true)
            guard result == kIOReturnSuccess else { report("failed"); exit(1) }
            // Always tried, so the answer is true. The first tick lets go if it must.
            mayDisableSleep = setAllSleepDisabled(true)
            report(mayDisableSleep ? "held" : "partial")
            let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
            input.setEventHandler {
                var byte: UInt8 = 0
                // Nothing is ever sent. Zero bytes means Goatd let go or is gone.
                guard read(STDIN_FILENO, &byte, 1) <= 0 else { return }
                input.cancel()
                releasing = true
                tick()
            }
            input.resume()
            sources.append(input)
        }

        takeOver()

        // macOS writes the same switch when a display or charger is unplugged,
        // so set it again regularly.
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in tick() }
        timer.tolerance = 1.5
        tick()
        RunLoop.main.run()
        exit(0)
    }

    /// The newest helper replaces the others. On a desk a helper waits for
    /// undocking after its Goatd is gone. Each restart would add one more, and
    /// at undocking the old ones would let go of the lid while the new one holds it.
    private static func takeOver() {
        let center = DistributedNotificationCenter.default()
        let own = String(getpid())
        center.addObserver(forName: takeover, object: nil, queue: .main) { note in
            // Not zero: the switch was left as it is, for the new helper.
            if note.object as? String != own { exit(1) }
        }
        center.postNotificationName(takeover, object: own, userInfo: nil, deliverImmediately: true)
    }

    private static func tick() {
        guard releasing else {
            if mustLetGo {
                // All sleep first: clearing the lid switch is what makes a closed Mac sleep.
                if disabledAllSleep || isAllSleepDisabled { setAllSleepDisabled(false) }
                _ = setLidSleepDisabled(false)
            } else {
                _ = setLidSleepDisabled(true)
                if mayDisableSleep, !isAllSleepDisabled, !setAllSleepDisabled(true) {
                    mayDisableSleep = false
                    report("partial")
                }
            }
            return
        }
        let sleepAllowed = !(disabledAllSleep || isAllSleepDisabled) || setAllSleepDisabled(false)
        // On a desk with a display and power, macOS holds this switch itself.
        // Clearing it there would put a closed Mac to sleep, so wait for undocking.
        guard !isDocked else { return }
        exit(setLidSleepDisabled(false) == kIOReturnSuccess && sleepAllowed ? 0 : 1)
    }

    private static var isDocked: Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displays, &count) == .success,
              displays.prefix(Int(count)).contains(where: { CGDisplayIsBuiltin($0) == 0 }),
              let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
    }

    private static func report(_ result: String) {
        FileHandle.standardOutput.write(Data("\(result)\n".utf8))
    }

    private static var mustLetGo: Bool {
        var percent: Int?, onBattery = false
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            onBattery = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
            for source in sources {
                guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                percent = details[kIOPSCurrentCapacityKey] as? Int
            }
        }
        return LidPermission.mustLetGo(batteryPercent: percent, onBattery: onBattery, thermalState: ProcessInfo.processInfo.thermalState)
    }

    private static var isAllSleepDisabled: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool ?? false
    }

    /// Fails at once, without asking for a password, when the rule is not installed.
    @discardableResult
    private static func setAllSleepDisabled(_ disabled: Bool) -> Bool {
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", LidPermission.tool] + LidPermission.arguments(sleepDisabled: disabled)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Not waitUntilExit: that runs the run loop, and the timer with it.
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return false }
        done.wait()
        guard process.terminationStatus == 0 else { return false }
        disabledAllSleep = disabled
        return true
    }

    private static func setLidSleepDisabled(_ disabled: Bool) -> IOReturn {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return kIOReturnNoDevice }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        let opened = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard opened == kIOReturnSuccess else { return opened }
        defer { IOServiceClose(connection) }
        var input: UInt64 = disabled ? 1 : 0
        return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil)
    }
}

/// The app's side: starts the helper, and lets go of it.
@MainActor
final class LidHold {
    enum Cover {
        case full
        /// Holds until the charger is plugged in. `LidPermission` is missing.
        case untilPluggedIn
        case failed
    }

    /// Called when the helper knows how well the lid is covered, and if that changes.
    var onResult: (Cover) -> Void = { _ in }

    private var helper: Process?
    /// Open for as long as the lid is held. Closing it tells the helper to let go.
    private(set) var line: FileHandle?
    private static let marker = "lidHoldMayRemain"

    func start() {
        guard line == nil else { return }
        // A helper still waiting to let go would undo the new hold later.
        if let helper, helper.isRunning { kill(helper.processIdentifier, SIGKILL) }
        launch(releaseOnly: false)
    }

    func stop() {
        guard line != nil else { return }
        try? line?.close()
        line = nil
    }

    /// Clears what a previous run left if both of its processes were killed.
    func recover() {
        if line == nil, UserDefaults.standard.bool(forKey: Self.marker) { launch(releaseOnly: true) }
    }

    private func launch(releaseOnly: Bool) {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = releaseOnly ? [LidGuard.argument, LidGuard.releaseArgument] : [LidGuard.argument]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            // Stays open: the helper also says when it loses the permission later.
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            let cover: Cover
            if text.hasPrefix("held") { cover = .full } else if text.hasPrefix("partial") { cover = .untilPluggedIn } else { return }
            Task { @MainActor [weak self] in
                guard let self, self.helper === process, self.line != nil else { return }
                self.onResult(cover)
            }
        }
        process.terminationHandler = { [weak self] ended in
            Task { @MainActor [weak self] in self?.helperEnded(ended) }
        }
        UserDefaults.standard.set(true, forKey: Self.marker)
        do {
            try process.run()
            helper = process
            if !releaseOnly { line = input.fileHandleForWriting }
        } catch {
            NSLog("Goatd: could not start the lid helper: \(error)")
            if !releaseOnly { onResult(.failed) }
        }
    }

    private func helperEnded(_ ended: Process) {
        guard ended === helper else { return }
        helper = nil
        if ended.terminationReason == .exit, ended.terminationStatus == 0 {
            UserDefaults.standard.set(false, forKey: Self.marker)
        }
        guard line != nil else { return }
        // It ended while the lid should still be held.
        stop()
        onResult(.failed)
    }
}
