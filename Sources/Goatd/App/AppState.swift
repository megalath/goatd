import AppKit
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import GoatdCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// A transient message shown in the top-center toast stack.
struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let symbol: String
    let style: ToastStyle
    /// Takes back what the message reports.
    var undo: (() -> Void)?

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension ToastStyle: Equatable {}

/// The app's single source of truth. It owns preferences, the feature
/// coordinators, the library model, the global hot keys and the toast queue,
/// and forwards nested ObservableObject changes so any view observing
/// `AppState` refreshes when recording, permissions or the library change.
@MainActor
final class AppState: ObservableObject {
    @Published var section: AppSection = .capture
    @Published var prefs: AppPreferences {
        didSet { preferencesDidChange(from: oldValue) }
    }

    @Published var toasts: [ToastItem] = []
    @Published var capturingHotKey: HotKeyTarget?
    @Published var hotKeyNotice: String?
    /// Shortcuts macOS refused, usually because another app holds them.
    @Published private(set) var blockedHotKeys: Set<HotKeyTarget> = []
    /// Set by the app delegate, which owns the main window.
    var mainWindow: MainWindowController?

    let screenshots: ScreenshotCoordinator
    let camera: CameraRecorderService
    let recorder: RecordingCoordinator
    let keepAwake: KeepAwakeManager
    let permissions: PermissionsManager
    let library: LibraryModel
    let inputSharing = InputSharingManager()
    let updater = Updater()

    private let preferencesStore: PreferenceStore
    private var hotKeyManager: HotKeyManager?
    private let textPaster = TextPaster()
    private var hotKeyMonitor: Any?
    private var hotKeyFocusObserver: Any?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []

    init(store: PreferenceStore = PreferenceStore()) {
        preferencesStore = store
        let loaded = store.load()
        prefs = loaded
        let cameraService = CameraRecorderService()
        camera = cameraService
        // Beside the preferences, so another store never touches the real captures.
        screenshots = ScreenshotCoordinator(
            history: CaptureHistory(root: store.fileURL.deletingLastPathComponent().appendingPathComponent("History", isDirectory: true))
        )
        recorder = RecordingCoordinator(camera: cameraService)
        keepAwake = KeepAwakeManager()
        permissions = PermissionsManager()
        library = LibraryModel()

        hotKeyManager = HotKeyManager { [weak self] target in
            Task { @MainActor [weak self] in
                self?.performHotKey(target)
            }
        }
        hotKeyManager?.onRegistrationChanged = { [weak self] blocked in
            Task { @MainActor [weak self] in self?.blockedHotKeys = blocked }
        }
        hotKeyManager?.onMediaKeyCaptured = { [weak self] combo in
            MainActor.assumeIsolated { self?.finishHotKeyCapture(with: combo) }
        }
        hotKeyManager?.apply(hotkeys: loaded.combos)
        screenshots.preferences = loaded

        forwardNestedChanges()
        ensureCaptureFolders()
        keepAwake.resume(active: loaded.keepAwake, withLidClosed: loaded.keepAwakeWithLidClosed)
        installObservers()
        inputSharing.onArrangement = { [weak self] in self?.prefs.otherMac = $0 }
        inputSharing.onNotice = { [weak self] in self?.showToast($0, symbol: "exclamationmark.triangle.fill", style: .error) }
        inputSharing.onIncomingPairing = { [weak self] peerName in
            guard let self, self.section != .mouseKeyboard else { return }
            self.showToast("\(peerName) wants to share mouse & keyboard. Open Mouse & keyboard to approve.", symbol: "display.2", style: .info)
        }
        inputSharing.apply(loaded)
        updater.isBusy = { [weak self] in self.map { $0.recorder.isBusy || $0.screenshots.isInteracting } ?? false }
        updater.onInstalled = { [weak self] in self?.restartIntoUpdate() }
        updater.onFailure = { [weak self] in self?.showToast("Goatd was not updated. \($0)", symbol: "exclamationmark.triangle.fill", style: .error) }
        updater.setAutomatic(loaded.checksForUpdates)
    }

    // MARK: - Bindings

    func binding<T>(_ keyPath: WritableKeyPath<AppPreferences, T>) -> Binding<T> {
        Binding(
            get: { [weak self] in
                self?.prefs[keyPath: keyPath] ?? AppPreferences()[keyPath: keyPath]
            },
            set: { [weak self] value in
                self?.prefs[keyPath: keyPath] = value
            }
        )
    }

    private func preferencesDidChange(from old: AppPreferences) {
        guard prefs != old else { return }
        preferencesStore.save(prefs)
        screenshots.preferences = prefs
        inputSharing.apply(prefs)
        if prefs.checksForUpdates != old.checksForUpdates { updater.setAutomatic(prefs.checksForUpdates) }

        if prefs.combos != old.combos {
            hotKeyManager?.apply(hotkeys: prefs.combos)
        }
        if prefs.appearance != old.appearance {
            applyAppearance()
        }
        if prefs.keepAwake != old.keepAwake || prefs.keepAwakeWithLidClosed != old.keepAwakeWithLidClosed {
            keepAwake.setActive(prefs.keepAwake, withLidClosed: prefs.keepAwakeWithLidClosed)
        }
        if prefs.recordingsFolderPath != old.recordingsFolderPath
            || prefs.screenshotsFolderPath != old.screenshotsFolderPath {
            ensureCaptureFolders()
            refreshLibrary(force: true)
        }
        if section == .recorder,
           prefs.recordingMode != old.recordingMode
            || prefs.mirrorCamera != old.mirrorCamera
            || prefs.cameraDeviceID != old.cameraDeviceID {
            refreshCameraPreviewIfIdle()
        }
    }

    private func forwardNestedChanges() {
        // Nested ObservableObjects do not propagate objectWillChange to their
        // owner. Forwarding keeps pages that read app.recorder.phase,
        // app.permissions.camera or app.library.items live without threading
        // extra @ObservedObject properties through every view.
        let forward: () -> Void = { [weak self] in
            self?.objectWillChange.send()
        }
        recorder.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        camera.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        permissions.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        screenshots.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        keepAwake.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        library.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        inputSharing.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        updater.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
    }

    // MARK: - Lifecycle

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppActivated()
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recorder.refreshDisplays()
                self?.camera.refreshDevices()
            }
        })
        observers.append(center.addObserver(
            forName: .goatdRecordingFinished,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLibrary(force: true)
            }
        })
        observers.append(center.addObserver(
            forName: .goatdScreenshotSaved,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.permissions.refresh()
                self?.refreshLibrary(force: true)
            }
        })
    }

    /// Called when the main window appears or the app returns to the
    /// foreground. Picks up permission changes made in System Settings.
    func handleAppActivated() {
        permissions.refresh()
        hotKeyManager?.retryMediaKeys()
        camera.refreshDevices()
        screenshots.history.findRestored()
        if section == .recorder {
            refreshCameraPreviewIfIdle()
        }
    }

    /// Applies the saved appearance once AppKit is ready. Called from the app
    /// delegate after launch; preference changes later call it immediately.
    func applyAppearanceOnLaunch() {
        applyAppearance()
    }

    private func applyAppearance() {
        switch prefs.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func ensureCaptureFolders() {
        _ = try? CaptureFolders.ensureDirectory(prefs.recordingsFolderURL)
        _ = try? CaptureFolders.ensureDirectory(prefs.screenshotsFolderURL)
    }

    var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    // MARK: - Recording

    func toggleRecording() {
        if screenshots.isInteracting {
            // A capture overlay is open; the recording hotkey dismisses it
            // rather than starting a take underneath the overlay.
            screenshots.cancelActiveInteraction()
            return
        }
        // Starting goes through startRecording so a failure is reported here too.
        if recorder.phase == .idle { return startRecording() }
        recorder.toggleRecording(preferences: prefs)
    }

    func startRecording() {
        guard recorder.phase == .idle else { return }
        permissions.refresh()
        recorder.startRecording(preferences: prefs) { [weak self] result in
            self?.handleRecordingCompletion(result)
        }
    }

    /// Screen modes can record a selected area. The region is picked with the
    /// same overlay as area screenshots, then the take runs for that rect.
    func recordArea() {
        guard recorder.phase == .idle else { return }
        guard !screenshots.isInteracting else { return }
        permissions.refresh()
        guard permissions.screenRecording else {
            showToast(
                "Screen Recording access is required to record an area.",
                symbol: "exclamationmark.triangle.fill",
                style: .error
            )
            return
        }
        screenshots.selectRegion { [weak self] selection in
            guard let self, let selection else { return }
            self.recorder.startRecording(preferences: self.prefs, area: selection) { [weak self] result in
                self?.handleRecordingCompletion(result)
            }
        }
    }

    private func handleRecordingCompletion(_ result: Result<RecordingOutcome, Error>) {
        switch result {
        case .success(let outcome):
            permissions.refresh()
            refreshLibrary(force: true)
            section = .library
            showToast(
                "Recording saved · \(DurationFormat.clock(outcome.duration))",
                symbol: "checkmark.circle.fill",
                style: .success
            )
        case .failure(let error):
            if (error as? GoatdError) == .cancelled {
                showToast("Recording cancelled", symbol: "xmark.circle", style: .info)
            } else {
                showToast(
                    error.localizedDescription,
                    symbol: "exclamationmark.triangle.fill",
                    style: .error
                )
            }
        }
    }

    func refreshCameraPreviewIfIdle() {
        guard recorder.phase == .idle else { return }
        let mode = prefs.recordingMode
        guard mode.recordsCamera else {
            if camera.isPreviewRunning { camera.stopPreview() }
            return
        }
        guard CameraRecorderService.cameraAuthorizationStatus() == .authorized else { return }
        if camera.cameraDevices.isEmpty { camera.refreshDevices() }
        if !camera.isPreviewRunning {
            camera.startPreview(cameraID: prefs.cameraDeviceID, mirror: prefs.mirrorCamera)
        } else {
            camera.updatePreviewMirror(prefs.mirrorCamera)
        }
    }

    func beginCameraPreviewIfNeeded() {
        permissions.refresh()
        camera.refreshDevices()
        refreshCameraPreviewIfIdle()
    }

    func endCameraPreviewIfNeeded() {
        guard recorder.phase == .idle else { return }
        camera.stopPreview()
    }

    func selectDisplay(_ id: UInt32) {
        guard recorder.phase == .idle else { return }
        recorder.selectedDisplayID = id
    }

    // MARK: - Camera and microphone permission helpers

    func requestCameraAccess() async {
        let granted = await CameraRecorderService.requestCameraAccess()
        permissions.refresh()
        camera.refreshDevices()
        if granted {
            refreshCameraPreviewIfIdle()
        } else {
            showToast(
                "Camera access was not granted. Enable Goatd in System Settings → Privacy & Security → Camera.",
                symbol: "video.slash.fill",
                style: .error
            )
        }
    }

    func requestMicrophoneAccess() async {
        let granted = await CameraRecorderService.requestMicrophoneAccess()
        permissions.refresh()
        if !granted {
            showToast(
                "Microphone access was not granted. Enable Goatd in System Settings → Privacy & Security → Microphone.",
                symbol: "mic.slash.fill",
                style: .error
            )
        }
    }

    /// Turning the microphone on is the natural moment to ask for access; if
    /// the user declines, the toggle is left on so the permission banner and
    /// System Settings button are visible on the Recorder page.
    func setCaptureMicrophone(_ enabled: Bool) {
        prefs.captureMicrophone = enabled
        if enabled, CameraRecorderService.microphoneAuthorizationStatus() != .authorized {
            Task { await requestMicrophoneAccess() }
        }
    }

    func openPrivacySettings(_ pane: PermissionsManager.PrivacyPane) {
        permissions.openSettings(for: pane)
    }

    func requestScreenRecordingAccess() {
        permissions.requestScreenRecording()
    }

    func refreshPermissions() {
        permissions.refresh()
        camera.refreshDevices()
    }

    // MARK: - Screenshots

    /// Runs a flow started from a shortcut or the menu bar.
    func capture(_ flow: ScreenshotFlow) {
        guard !recorder.isBusy else {
            showToast("Finish or cancel the recording before taking a screenshot.", symbol: "record.circle", style: .error)
            return
        }
        screenshots.capture(flow) { [weak self] _ in self?.permissions.refresh() }
    }

    func editImage(at url: URL) {
        guard !recorder.isBusy else {
            showToast("Finish or cancel the recording before opening the editor.", symbol: "record.circle", style: .error)
            return
        }
        screenshots.editImage(at: url)
    }

    func chooseImageToEdit() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Edit"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editImage(at: url)
    }

    // MARK: - Windows

    func showMainWindow(_ section: AppSection? = nil) {
        if let section { self.section = section }
        mainWindow?.show()
    }

    /// macOS applies a Screen Recording grant only to a new process.
    ///
    /// The shell in between also keeps the Mac awake until the new Goatd does. With
    /// the lid closed it would otherwise fall asleep in the second without either.
    ///
    /// `clearingPermissions` is for a new version that is signed differently. macOS keeps
    /// the old switches on while they do nothing, so clear them and Goatd can ask again.
    func relaunch(clearingPermissions: Bool = false) {
        let task = Process()
        // Opens only once this one is gone, so two are never in the Dock. The limit is
        // for one that hangs while quitting: the new one then ends it.
        let clear = clearingPermissions ? "/usr/bin/tccutil reset All com.megalath.goatd; " : ""
        let script = "n=0; while kill -0 $1 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done; \(clear)/usr/bin/open -n \"$0\"; sleep 10"
        let shell = ["/bin/sh", "-c", script, Bundle.main.bundlePath, String(getpid())]
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = keepAwake.isActive ? ["/usr/bin/caffeinate", "-di"] + shell : shell
        // The lid helper lets go when the last holder of this closes it.
        task.standardInput = keepAwake.lidLine ?? FileHandle.nullDevice
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            showToast("Could not relaunch: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", style: .error)
        }
    }

    // MARK: - Updates

    /// What to bring back after the restart. Keep awake, sharing and every other
    /// setting come back on their own, because they are saved preferences.
    private struct Resume: Codable {
        static let key = "resumeAfterUpdate"
        let version: String
        let section: String?
        let editors: [UUID]
    }

    private func restartIntoUpdate() {
        let resume = Resume(
            version: updater.current?.description ?? "",
            section: mainWindow?.isVisible == true ? section.rawValue : nil,
            editors: screenshots.editors.map(\.session.id)
        )
        UserDefaults.standard.set(try? JSONEncoder().encode(resume), forKey: Resume.key)
        relaunch(clearingPermissions: !updater.keepsPermissions)
    }

    /// Called once the windows can open.
    func finishUpdate() {
        guard let data = UserDefaults.standard.data(forKey: Resume.key) else { return }
        UserDefaults.standard.removeObject(forKey: Resume.key)
        guard let resume = try? JSONDecoder().decode(Resume.self, from: data) else { return }
        if let section = resume.section { showMainWindow(AppSection(rawValue: section)) }
        for id in resume.editors where screenshots.history.entries.contains(where: { $0.id == id }) { screenshots.reopen(id) }
        if let current = updater.current, let old = AppVersion(resume.version), current > old {
            showToast("Goatd is updated to \(current)", style: .success)
        }
    }

    /// One line for the update button, wherever it is shown.
    var updateDetail: String {
        switch updater.phase {
        case .idle: updater.keepsPermissions ? "Installs and reopens" : "macOS asks for access again"
        case .downloading(let percent): "Downloading \(percent)%"
        case .installing: "Installing"
        case .waiting: recorder.isBusy ? "Restarts after the recording" : "Restarts after the capture"
        }
    }

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            showToast("Could not change the login item: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", style: .error)
        }
        objectWillChange.send()
    }

    // MARK: - Keep awake

    func toggleKeepAwake() {
        prefs.keepAwake = !keepAwake.isActive
        if prefs.keepAwake, !keepAwake.isActive {
            prefs.keepAwake = false
            showToast(keepAwake.lastError ?? "Could not keep this Mac awake.", symbol: "exclamationmark.triangle.fill", style: .error)
            return
        }
        FloatingHUD.showKeepAwake(isOn: keepAwake.isActive, since: keepAwake.switchedAt, detail: keepAwakeDetail)
    }

    /// What keep awake does right now, in a few words.
    var keepAwakeDetail: String {
        guard keepAwake.isActive else { return "This Mac can sleep" }
        guard prefs.keepAwakeWithLidClosed else { return "Until you turn it off" }
        if keepAwake.lastError != nil { return "Only with the lid open" }
        return keepAwake.needsLidPermission ? "Finish setup in Settings" : "Even with the lid closed"
    }

    // MARK: - Mouse and keyboard

    /// Moves the mouse and keyboard to the other Mac, or back.
    func switchMac() {
        guard inputSharing.canSwitch else {
            showToast(inputSharing.isOn ? inputSharing.summary : "Sharing the mouse and keyboard is off.", symbol: "display.2", style: .error)
            return
        }
        inputSharing.toggleMac()
    }

    func placeOtherMac(_ edge: ScreenEdge) {
        prefs.otherMac = Arrangement(edge: edge, chosenAt: Date())
    }

    // MARK: - Hot keys

    private func performHotKey(_ target: HotKeyTarget) {
        guard capturingHotKey == nil else { return }
        switch target {
        case .action(let action): perform(action)
        case .custom(let id): prefs.customHotkeys.first { $0.id == id }.map(perform)
        }
    }

    private func perform(_ action: HotKeyAction) {
        switch action {
        case .toggleRecording: toggleRecording()
        case .shootArea: capture(.area)
        case .shootFullScreen: capture(.fullScreen)
        case .shootWindow: capture(.window)
        case .shootScrolling: capture(.scrolling)
        case .shootText: capture(.text)
        case .repeatArea: capture(.repeatArea)
        case .reopenLast: screenshots.reopenLast()
        case .openClipboard: screenshots.editClipboard()
        case .toggleKeepAwake: toggleKeepAwake()
        case .switchMac: switchMac()
        }
    }

    private func perform(_ hotkey: CustomHotkey) {
        guard !hotkey.isEmpty else {
            showToast("This hotkey does nothing yet. Finish it in Goatd → Hotkeys.", symbol: "keyboard", style: .error)
            return
        }
        switch hotkey.kind {
        case .pasteText:
            permissions.refresh()
            guard permissions.accessibility else {
                permissions.requestAccessibility()
                showToast("Allow Accessibility for Goatd to paste text.", symbol: "exclamationmark.triangle.fill", style: .error)
                return
            }
            textPaster.paste(hotkey.value)
        case .openFile, .openWebsite:
            let url = hotkey.kind == .openFile ? URL(fileURLWithPath: hotkey.value) : hotkey.websiteURL
            if let url, NSWorkspace.shared.open(url) { return }
            showToast("Could not open \(hotkey.value).", symbol: "exclamationmark.triangle.fill", style: .error)
        }
    }

    func customHotkeyValue(_ id: UUID) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.prefs.customHotkeys.first { $0.id == id }?.value ?? "" },
            set: { [weak self] value in
                guard let self, let index = self.prefs.customHotkeys.firstIndex(where: { $0.id == id }) else { return }
                self.prefs.customHotkeys[index].value = value
            }
        )
    }

    func addFileHotkey() {
        guard let path = chooseFileToOpen() else { return }
        prefs.customHotkeys.append(CustomHotkey(kind: .openFile, value: path))
    }

    func chooseFile(for id: UUID) {
        guard let path = chooseFileToOpen() else { return }
        customHotkeyValue(id).wrappedValue = path
    }

    private func chooseFileToOpen() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose what the hotkey opens."
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func removeCustomHotkey(_ id: UUID) {
        guard let index = prefs.customHotkeys.firstIndex(where: { $0.id == id }) else { return }
        if capturingHotKey == .custom(id) { endHotKeyCapture() }
        var removed = prefs.customHotkeys.remove(at: index)
        guard !removed.isEmpty else { return }
        showToast("Hotkey removed", symbol: "trash", undo: { [weak self] in
            guard let self else { return }
            // Its keys may have been given to another hotkey in the meantime.
            if self.prefs.combos.values.contains(where: { $0 == removed.combo }) { removed.combo = nil }
            self.prefs.customHotkeys.insert(removed, at: min(index, self.prefs.customHotkeys.count))
        })
    }

    /// Starts listening for the next key combo to bind to `target`. Global
    /// registrations are suspended while listening so pressing the old combo
    /// does not also fire its action.
    func beginHotKeyCapture(for target: HotKeyTarget) {
        endHotKeyCapture()
        hotKeyNotice = nil
        capturingHotKey = target
        hotKeyManager?.setSuspended(true)
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleHotKeyCapture(event) ? nil : event
        }
        // Leaving the window ends listening. Otherwise every global shortcut
        // would stay suspended until the person came back.
        hotKeyFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelHotKeyCapture() }
        }
    }

    func cancelHotKeyCapture() {
        // Advice about the key to press makes no sense once nothing is listening.
        if capturingHotKey != nil { hotKeyNotice = nil }
        endHotKeyCapture()
    }

    func resetHotKeys() {
        endHotKeyCapture()
        prefs.resetHotkeys()
        hotKeyNotice = "Goatd's shortcuts are back to their defaults."
    }

    /// Returns true when the event was consumed by the recorder.
    private func handleHotKeyCapture(_ event: NSEvent) -> Bool {
        guard let target = capturingHotKey else { return false }

        // Esc cancels. Delete/Backspace with no modifiers clears the binding.
        if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            endHotKeyCapture()
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasModifier = flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
        if !hasModifier && (event.keyCode == 51 || event.keyCode == 117) {
            prefs.assign(nil, to: target)
            hotKeyNotice = "\(prefs.title(for: target)) is now unassigned."
            endHotKeyCapture()
            return true
        }

        let combo = KeyCombo(
            keyCode: UInt32(event.keyCode),
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
        guard combo.isValid else {
            NSSound.beep()
            hotKeyNotice = "That key alone would block normal typing. Hold ⌘, ⌥ or ⌃ with it, or press a top-row key."
            return true
        }
        finishHotKeyCapture(with: combo)
        return true
    }

    private func finishHotKeyCapture(with combo: KeyCombo) {
        guard let target = capturingHotKey else { return }
        let losing = prefs.assign(combo, to: target)
        endHotKeyCapture()
        hotKeyNotice = "\(prefs.title(for: target)) → \(combo.displayString)"
        if !losing.isEmpty {
            hotKeyNotice! += " · unassigned from \(losing.map(prefs.title).joined(separator: ", "))"
        }
    }

    /// Why macOS does not give Goatd this hotkey's keys, or nil when it does.
    func blockedReason(for target: HotKeyTarget) -> String? {
        guard blockedHotKeys.contains(target) else { return nil }
        return prefs.combo(for: target)?.isMediaKey == true ? "Allow Accessibility to use this key" : "Used by another app"
    }

    private func endHotKeyCapture() {
        capturingHotKey = nil
        if let monitor = hotKeyMonitor {
            NSEvent.removeMonitor(monitor)
            hotKeyMonitor = nil
        }
        if let observer = hotKeyFocusObserver {
            NotificationCenter.default.removeObserver(observer)
            hotKeyFocusObserver = nil
        }
        hotKeyManager?.setSuspended(false)
    }

    // MARK: - Library and folders

    func refreshLibrary(force: Bool = true) {
        library.refresh(
            recordingsFolder: prefs.recordingsFolderURL,
            screenshotsFolder: prefs.screenshotsFolderURL,
            force: force
        )
    }

    // MARK: - Capture history

    /// Captures open in an editor stay, because their next change would be lost.
    func deleteCaptures(_ ids: [UUID]) {
        let history = screenshots.history
        let open = ids.filter(history.isOpen).count
        let result = history.trash(ids)
        let moved = ids.count - open - result.failed
        if moved > 0 {
            showTrashed(moved == 1 ? "Capture moved to Trash" : "\(moved) captures moved to Trash", result.items) { history.findRestored() }
        }
        if open > 0 {
            showToast(open == 1 ? "1 capture is open in the editor, so it was kept" : "\(open) captures are open in the editor, so they were kept",
                      symbol: "macwindow", style: .info)
        }
        reportNotTrashed(result.failed)
    }

    private func showTrashed(_ message: String, _ items: [Trash.Item], onPutBack: @escaping () -> Void) {
        let undo = { [weak self] in
            let missing = Trash.putBack(items)
            onPutBack()
            guard missing > 0 else { return }
            self?.showToast("Could not put back \(missing == 1 ? "1 item" : "\(missing) items"). Look in the Trash.",
                            symbol: "exclamationmark.triangle.fill", style: .error)
        }
        showToast(message, symbol: "trash", undo: items.isEmpty ? nil : undo)
    }

    private func reportNotTrashed(_ count: Int) {
        guard count > 0 else { return }
        showToast("Could not move \(count == 1 ? "1 item" : "\(count) items") to the Trash.", symbol: "exclamationmark.triangle.fill", style: .error)
    }

    func chooseFolder(for kind: CaptureFolderKind) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        switch kind {
        case .recordings:
            panel.message = "Choose where Goatd saves recordings."
            panel.directoryURL = prefs.recordingsFolderURL
        case .screenshots:
            panel.message = "Choose where Goatd saves screenshots."
            panel.directoryURL = prefs.screenshotsFolderURL
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch kind {
        case .recordings:
            prefs.recordingsFolderPath = url.path
        case .screenshots:
            prefs.screenshotsFolderPath = url.path
        }
    }

    /// Abbreviates the home directory so folder paths fit in settings rows.
    func abbreviatedPath(_ url: URL) -> String {
        let home = NSHomeDirectory()
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Reveals a file or folder in Finder. Folders open directly; files are
    /// selected in their parent folder; missing files fall back to the folder.
    func reveal(_ url: URL) {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            return
        }
        let parent = url.deletingLastPathComponent()
        if manager.fileExists(atPath: parent.path) {
            NSWorkspace.shared.open(parent)
        } else {
            showToast("Folder not found: \(url.path)", symbol: "folder.badge.questionmark", style: .error)
        }
    }

    func openFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            showToast("That file is no longer at \(url.lastPathComponent).", symbol: "questionmark.folder", style: .error)
            refreshLibrary(force: true)
            return
        }
        NSWorkspace.shared.open(url)
    }

    func deleteLibraryItems(_ items: [LibraryItem]) {
        let result = library.trash(items)
        // A scan that started before this would list the deleted files again.
        if library.isLoading { refreshLibrary(force: true) }
        if !result.items.isEmpty {
            let single = items[0].isRecording ? "Recording" : "Screenshot"
            let name = items.count == 1 ? single : "\(result.items.count) \(result.items.count == 1 ? "item" : "items")"
            showTrashed("\(name) moved to Trash", result.items) { [weak self] in self?.refreshLibrary(force: true) }
        }
        reportNotTrashed(result.failed)
    }

    func copyScreenshotFromLibrary(_ item: LibraryItem) {
        guard !item.isRecording, let image = NSImage(contentsOf: item.url) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        showToast("Copied image to clipboard", symbol: "doc.on.doc.fill", style: .success)
    }

    func copyPath(of item: LibraryItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.url.path, forType: .string)
        showToast("Copied file path", symbol: "link", style: .info)
    }

    // MARK: - Toasts

    /// Shown in the main window, or floating when that window is closed. Most
    /// actions arrive by shortcut, where a toast in a closed window says nothing.
    func showToast(_ message: String, symbol: String = "checkmark.circle.fill", style: ToastStyle = .info, undo: (() -> Void)? = nil) {
        // Undo needs a button, and a right-click can delete in a window that is not in front.
        guard mainWindow?.isFrontmost == true || (undo != nil && mainWindow?.isVisible == true) else {
            FloatingHUD.show(message, symbol: symbol, isError: style == .error)
            return
        }
        let toast = ToastItem(message: message, symbol: symbol, style: style, undo: undo)
        toasts.append(toast)
        if toasts.count > 4 {
            toasts.removeFirst(toasts.count - 4)
        }
        let delay: UInt64
        switch style {
        case .error: delay = 5_500_000_000
        case .info, .success: delay = undo == nil ? 2_800_000_000 : 8_000_000_000
        }
        let id = toast.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            self?.dismissToast(id)
        }
    }

    func dismissToast(_ id: UUID) {
        toasts.removeAll { $0.id == id }
    }
}
