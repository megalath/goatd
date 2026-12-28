import AVFoundation
import AppKit
import CoreGraphics
import Foundation
import GoatdCore

/// Runs one Loom-style recording from countdown to finished MP4.
///
/// The coordinator owns the session state machine and the temporary files:
///  - pure camera recordings go through CameraRecorderService and are remuxed
///    from QuickTime to MP4;
///  - pure screen recordings stream straight from ScreenCaptureKit, optionally
///    cropped afterwards for an area selection;
///  - screen + camera captures both sources and burns the camera into a
///    circular bubble during a single AVAssetExportSession pass, which keeps
///    the mixed microphone/system audio track untouched.
///
/// UI observes `phase`, `elapsed`, `activeMode` and starts or stops through
/// `startRecording` / `stopRecording` / `cancel`; exactly one completion runs
/// for every accepted start.
@MainActor
final class RecordingCoordinator: ObservableObject {
    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case preparing
        case recording
        case stopping
        case exporting
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var activeMode: RecordingMode?
    @Published private(set) var lastError: String?
    /// Size of the selected recording area in points, when an area take is
    /// active. Nil for full-display recordings. Shown on the Recorder page.
    @Published private(set) var activeAreaSize: CGSize?
    @Published private(set) var displays: [DisplayOption] = []
    @Published var selectedDisplayID: UInt32?

    let camera: CameraRecorderService
    private let screenRecorder = ScreenRecorderService()
    private let hud = RecordingHUDController()

    // Session identity: callbacks from an earlier session are ignored once the
    // token changes, so a late camera finish can never leak into the next take.
    private var token: UUID?
    private var prefsSnapshot: AppPreferences?
    private var completion: ((Result<RecordingOutcome, Error>) -> Void)?
    private var runningTask: Task<Void, Never>?

    private var stopRequested = false
    private var cancelled = false
    private var stopContinuation: CheckedContinuation<Void, Never>?
    private var pendingFailure: Error?

    private var elapsedTask: Task<Void, Never>?
    private var startedAt: Date?
    private var finalElapsed: TimeInterval = 0

    private var tempDirectory: URL?
    private var finalOutputURL: URL?
    private var currentScreenURL: URL?
    private var cameraTempURL: URL?
    private var cameraResult: Result<URL, Error>?
    private var cameraStartAttempted = false
    private var cameraRecordingStarted = false
    private var exportCompleted = false

    init(camera: CameraRecorderService) {
        self.camera = camera
        refreshDisplays()
    }

    // MARK: - Derived state

    var isBusy: Bool { phase != .idle }

    var isCapturing: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isCountingDown: Bool {
        if case .countdown = phase { return true }
        return false
    }

    var isFinishing: Bool {
        phase == .stopping || phase == .exporting
    }

    var phaseLabel: String {
        switch phase {
        case .idle: "Ready"
        case .countdown(let remaining): "Starting in \(remaining)…"
        case .preparing: "Preparing…"
        case .recording: "Recording"
        case .stopping: "Finishing capture…"
        case .exporting: "Exporting video…"
        }
    }

    // MARK: - Displays

    /// Re-reads attached displays. Called at launch, before each recording and
    /// whenever macOS reports a display change.
    func refreshDisplays() {
        let latest = DisplayCatalog.current()
        displays = latest
        if let selectedDisplayID, latest.contains(where: { $0.id == selectedDisplayID }) {
            return
        }
        selectedDisplayID = latest.first?.id
    }

    // MARK: - Public controls

    func startRecording(
        preferences: AppPreferences,
        area: RegionSelection? = nil,
        completion: ((Result<RecordingOutcome, Error>) -> Void)? = nil
    ) {
        guard phase == .idle else {
            completion?(.failure(GoatdError.message("A recording is already in progress.")))
            return
        }
        refreshDisplays()
        lastError = nil

        let newToken = UUID()
        token = newToken
        prefsSnapshot = preferences
        self.completion = completion
        activeMode = preferences.recordingMode
        activeAreaSize = area?.rectInDisplay.size
        stopRequested = false
        cancelled = false
        pendingFailure = nil
        cameraResult = nil
        cameraStartAttempted = false
        cameraRecordingStarted = false
        exportCompleted = false
        finalElapsed = 0
        elapsed = 0
        currentScreenURL = nil
        cameraTempURL = nil
        finalOutputURL = nil
        phase = .preparing

        runningTask?.cancel()
        runningTask = Task { @MainActor [weak self] in
            await self?.runSession(token: newToken, area: area)
        }
    }

    /// Stops an active recording and lets the session finalize the file. During
    /// the countdown or preparation phases it behaves like `cancel()`.
    func stopRecording() {
        switch phase {
        case .idle, .stopping, .exporting:
            return
        case .recording:
            phase = .stopping
            stopElapsedClock()
            hud.hideRecordingControls()
            requestStopSignal()
        case .countdown, .preparing:
            cancelled = true
            requestStopSignal()
        }
    }

    /// Aborts countdown, preparation or an active take without exporting.
    func cancel() {
        guard phase != .idle, phase != .stopping, phase != .exporting else {
            if phase == .stopping || phase == .exporting {
                // Already finalizing; there is nothing safe to abort.
                return
            }
            return
        }
        cancelled = true
        requestStopSignal()
    }

    /// Global hotkey and menu bar entry point.
    func toggleRecording(preferences: AppPreferences) {
        switch phase {
        case .idle:
            startRecording(preferences: preferences)
        case .recording:
            stopRecording()
        case .countdown, .preparing:
            cancel()
        case .stopping, .exporting:
            break
        }
    }

    // MARK: - Session flow

    private func runSession(token sessionToken: UUID, area: RegionSelection?) async {
        var cameraStarted = false
        var screenStarted = false
        var screenError: Error?
        var cameraError: Error?

        do {
            guard let prefs = prefsSnapshot, token == sessionToken else {
                throw GoatdError.cancelled
            }
            try await validatePermissions(prefs)
            guard token == sessionToken else { throw GoatdError.cancelled }

            let mode = prefs.recordingMode

            // Countdown gives the user time to arrange windows; the card can
            // be cancelled with Esc, its button, the hotkey or the menu item.
            let seconds = max(0, prefs.countdownSeconds)
            if seconds > 0 {
                phase = .countdown(seconds)
                hud.updateCountdown(remaining: seconds, total: seconds)
                hud.showCountdown(seconds: seconds, title: mode.title) { [weak self] in
                    self?.cancel()
                }
                for remaining in stride(from: seconds - 1, through: 0, by: -1) {
                    try await pause(seconds: 1, token: sessionToken)
                    guard token == sessionToken else { throw GoatdError.cancelled }
                    if remaining > 0 {
                        phase = .countdown(remaining)
                        hud.updateCountdown(remaining: remaining, total: seconds)
                    }
                }
                hud.hideCountdown()
            }

            if cancelled { throw GoatdError.cancelled }
            phase = .preparing

            let directory = try makeTempDirectory(for: sessionToken)
            tempDirectory = directory

            let folder = prefs.recordingsFolderURL
            do {
                try CaptureFolders.ensureDirectory(folder)
            } catch {
                throw GoatdError.exportFailed(
                    "Could not create the recordings folder at \(folder.path): \(error.localizedDescription)"
                )
            }
            let prefix: String
            switch mode {
            case .camera: prefix = "Goatd Camera"
            case .screen: prefix = "Goatd Screen"
            case .screenAndCamera: prefix = "Goatd Recording"
            }
            let finalURL = CaptureFileNaming.uniqueURL(
                CaptureFileNaming.recordingURL(in: folder, prefix: prefix)
            )
            finalOutputURL = finalURL

            // The HUD must exist before ScreenCaptureKit snapshots shareable
            // windows; its window numbers are then excluded from the stream so
            // the Stop pill and live bubble never appear in the final video.
            hud.showRecordingControls(title: mode.title, elapsed: 0) { [weak self] in
                self?.stopRecording()
            }

            let display = resolveDisplay(for: prefs, area: area)
            if mode == .camera {
                hud.showCameraPreview(
                    service: camera,
                    mirror: prefs.mirrorCamera,
                    frame: cameraOnlyPreviewFrame(),
                    circular: false
                )
            } else if mode == .screenAndCamera,
                      let bubble = bubblePreviewFrame(preferences: prefs, display: display, area: area) {
                hud.showCameraPreview(
                    service: camera,
                    mirror: prefs.mirrorCamera,
                    frame: bubble,
                    circular: true
                )
            }

            // Start camera first so the live preview is already producing
            // frames when the screen stream begins.
            if mode.recordsCamera {
                let cameraURL = directory.appendingPathComponent("camera-raw.mov")
                cameraTempURL = cameraURL
                beginCameraRecording(preferences: prefs, url: cameraURL)
                cameraStarted = true
                try await waitForCameraStart(token: sessionToken)
                cameraRecordingStarted = true
            }

            if mode.recordsScreen {
                let screenURL = directory.appendingPathComponent("screen-raw.mp4")
                currentScreenURL = screenURL
                screenRecorder.alwaysExcludedWindowNumbers = hud.excludedWindowNumbers
                screenRecorder.onFailure = { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, self.token == sessionToken else { return }
                        self.handleUnexpectedFailure(error)
                    }
                }
                let request = ScreenCaptureRequest(
                    displayID: display.id,
                    areaInDisplayPoints: area?.rectInDisplay,
                    quality: prefs.recordingQuality,
                    frameRate: prefs.recordingFrameRate,
                    captureSystemAudio: prefs.captureSystemAudio,
                    captureMicrophone: prefs.captureMicrophone,
                    microphoneDeviceID: prefs.microphoneDeviceID,
                    showCursor: prefs.showCursor,
                    excludeGoatdWindows: prefs.excludeGoatdWindows,
                    outputURL: screenURL
                )
                do {
                    try await screenRecorder.start(request)
                } catch {
                    if cameraStarted {
                        await abortCameraStart()
                        cameraStarted = false
                    }
                    throw error
                }
                screenStarted = true
            }

            if let failure = pendingFailure { throw failure }
            if cancelled { throw GoatdError.cancelled }
            guard token == sessionToken else { throw GoatdError.cancelled }

            startedAt = Date()
            phase = .recording
            startElapsedClock()

            await waitForStopSignal()
            guard token == sessionToken else { return }

            // Freeze the displayed duration; stop everything that is running
            // before exporting so both tracks end at roughly the same moment.
            phase = .stopping
            stopElapsedClock()
            hud.hideRecordingControls()
            hud.hideCameraPreview()

            if cameraStarted, cameraRecordingStarted {
                camera.stopRecording()
            }
            if screenStarted {
                do {
                    try await screenRecorder.stop()
                } catch {
                    screenError = error
                }
                screenRecorder.onFailure = nil
                screenRecorder.alwaysExcludedWindowNumbers = []
            }
            if cameraStarted {
                if cameraRecordingStarted {
                    do {
                        _ = try await waitForCameraResult()
                    } catch {
                        cameraError = error
                    }
                } else {
                    await abortCameraStart()
                }
            }
            camera.stopPreview()

            if let pendingFailure { throw pendingFailure }
            if let screenError { throw screenError }
            if let cameraError { throw cameraError }

            phase = .exporting
            let frameRate = prefs.recordingFrameRate
            switch mode {
            case .camera:
                guard let cameraURL = cameraTempURL else {
                    throw GoatdError.recordingFailed("The camera recording did not produce a file.")
                }
                try await VideoCompositor.exportCameraRecording(from: cameraURL, to: finalURL)

            case .screen:
                guard let screenURL = currentScreenURL else {
                    throw GoatdError.recordingFailed("The screen recording did not produce a file.")
                }
                if let area {
                    let crop = ScreenshotGeometry.pixelCropRect(
                        selection: area.rectInDisplay,
                        displayPointSize: area.displayPointSize,
                        imagePixelSize: display.pixelSize
                    )
                    let outputSize = prefs.recordingQuality.outputSize(for: crop.size)
                    try await VideoCompositor.exportScreenRecording(
                        screenURL: screenURL,
                        cameraURL: nil,
                        outputURL: finalURL,
                        cropRectInScreenPixels: crop,
                        outputSize: outputSize,
                        bubble: nil,
                        frameRate: frameRate
                    )
                } else {
                    try moveCapture(from: screenURL, to: finalURL)
                }

            case .screenAndCamera:
                guard let screenURL = currentScreenURL, let cameraURL = cameraTempURL else {
                    throw GoatdError.recordingFailed("The recording did not produce both source files.")
                }
                var pixelCrop: CGRect?
                var outputSize: CGSize?
                if let area {
                    let crop = ScreenshotGeometry.pixelCropRect(
                        selection: area.rectInDisplay,
                        displayPointSize: area.displayPointSize,
                        imagePixelSize: display.pixelSize
                    )
                    pixelCrop = crop
                    outputSize = prefs.recordingQuality.outputSize(for: crop.size)
                }
                let bubble = CameraBubbleConfiguration(
                    position: prefs.cameraBubblePosition,
                    diameterFraction: prefs.cameraBubbleSize,
                    mirrorCamera: prefs.mirrorCamera
                )
                try await VideoCompositor.exportScreenRecording(
                    screenURL: screenURL,
                    cameraURL: cameraURL,
                    outputURL: finalURL,
                    cropRectInScreenPixels: pixelCrop,
                    outputSize: outputSize,
                    bubble: bubble,
                    frameRate: frameRate
                )
            }
            exportCompleted = true

            let measured = (try? await AVURLAsset(url: finalURL).load(.duration).seconds) ?? 0
            let duration = measured.isFinite && measured > 0.05 ? measured : max(finalElapsed, 0)
            let outcome = RecordingOutcome(url: finalURL, mode: mode, duration: duration)

            let callback = completion
            removeTempDirectory()
            finishSession()
            lastError = nil
            NotificationCenter.default.post(name: .goatdRecordingFinished, object: finalURL)
            callback?(.success(outcome))
        } catch {
            let wasCancelled = cancelled || (error as? GoatdError) == .cancelled
            let effectiveError: Error = wasCancelled ? GoatdError.cancelled : error
            let callback = completion
            await emergencyTeardown()
            if !exportCompleted, let finalOutputURL {
                try? FileManager.default.removeItem(at: finalOutputURL)
            }
            removeTempDirectory()
            if !wasCancelled {
                lastError = effectiveError.localizedDescription
            }
            finishSession()
            callback?(.failure(effectiveError))
        }
    }

    // MARK: - Permissions

    private func validatePermissions(_ prefs: AppPreferences) async throws {
        let mode = prefs.recordingMode

        if mode.recordsScreen, !CGPreflightScreenCaptureAccess() {
            throw GoatdError.permission(
                "Screen Recording access is required. Enable Goatd in System Settings → Privacy & Security → Screen Recording, then relaunch Goatd."
            )
        }

        if mode.recordsCamera {
            let status = CameraRecorderService.cameraAuthorizationStatus()
            if status == .notDetermined {
                let granted = await CameraRecorderService.requestCameraAccess()
                guard granted else {
                    throw GoatdError.permission(
                        "Camera access is required. Enable Goatd in System Settings → Privacy & Security → Camera."
                    )
                }
            } else if status != .authorized {
                throw GoatdError.permission(
                    "Camera access is required. Enable Goatd in System Settings → Privacy & Security → Camera."
                )
            }
        }

        if prefs.captureMicrophone {
            let status = CameraRecorderService.microphoneAuthorizationStatus()
            if status == .notDetermined {
                let granted = await CameraRecorderService.requestMicrophoneAccess()
                guard granted else {
                    throw GoatdError.permission(
                        "Microphone access is required. Enable Goatd in System Settings → Privacy & Security → Microphone."
                    )
                }
            } else if status != .authorized {
                throw GoatdError.permission(
                    "Microphone access is required. Enable Goatd in System Settings → Privacy & Security → Microphone. You can also turn Microphone off in Recorder settings to record silently."
                )
            }
        }
    }

    // MARK: - Signals and timers

    private func requestStopSignal() {
        stopRequested = true
        if let continuation = stopContinuation {
            stopContinuation = nil
            continuation.resume()
        }
    }

    private func waitForStopSignal() async {
        if stopRequested { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if stopRequested {
                continuation.resume()
            } else {
                stopContinuation = continuation
            }
        }
    }

    /// Sleeps in short slices so cancel is noticed within 100 ms rather than
    /// waiting out the full countdown second.
    private func pause(seconds: TimeInterval, token sessionToken: UUID) async throws {
        let slices = max(1, Int((seconds * 10).rounded()))
        for _ in 0..<slices {
            guard token == sessionToken, !cancelled, !stopRequested else {
                throw GoatdError.cancelled
            }
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                throw GoatdError.cancelled
            }
        }
        guard token == sessionToken, !cancelled, !stopRequested else {
            throw GoatdError.cancelled
        }
    }

    private func startElapsedClock() {
        elapsed = 0
        elapsedTask?.cancel()
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled, let startedAt = self.startedAt else { return }
                let value = Date().timeIntervalSince(startedAt)
                self.elapsed = value
                self.hud.updateElapsed(value)
            }
        }
    }

    private func stopElapsedClock() {
        elapsedTask?.cancel()
        elapsedTask = nil
        if let startedAt {
            finalElapsed = max(finalElapsed, Date().timeIntervalSince(startedAt))
            elapsed = finalElapsed
            hud.updateElapsed(finalElapsed)
        }
    }

    private func handleUnexpectedFailure(_ error: Error) {
        guard phase == .recording, pendingFailure == nil else { return }
        pendingFailure = error
        stopRecording()
    }

    // MARK: - Camera start/stop helpers

    private func beginCameraRecording(preferences: AppPreferences, url: URL) {
        let sessionToken = token
        cameraStartAttempted = true
        cameraRecordingStarted = false
        cameraResult = nil
        camera.startRecording(
            to: url,
            cameraID: preferences.cameraDeviceID,
            microphoneID: preferences.microphoneDeviceID,
            includeMicrophone: preferences.captureMicrophone,
            mirror: preferences.mirrorCamera
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.token == sessionToken else { return }
                self.cameraResult = result
            }
        }
    }

    private func waitForCameraStart(token sessionToken: UUID) async throws {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            guard token == sessionToken, !cancelled else { throw GoatdError.cancelled }
            if let result = cameraResult {
                cameraResult = nil
                switch result {
                case .failure(let error):
                    throw error
                case .success:
                    throw GoatdError.recordingFailed("The camera stopped before recording began.")
                }
            }
            if camera.isRecording { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw GoatdError.recordingFailed(camera.lastError ?? "The camera did not start recording in time.")
    }

    private func waitForCameraResult() async throws -> URL {
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if let result = cameraResult {
                cameraResult = nil
                switch result {
                case .success(let url): return url
                case .failure(let error): throw error
                }
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        throw GoatdError.recordingFailed(camera.lastError ?? "Timed out waiting for the camera recording to finish.")
    }

    /// Stops a camera take that was requested but never reached the recording
    /// phase, swallowing its outcome. Waits briefly so the shared capture
    /// session is free before a later attempt.
    private func abortCameraStart() async {
        camera.stopRecording()
        let deadline = Date().addingTimeInterval(4)
        while cameraResult == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        cameraResult = nil
        camera.stopPreview()
    }

    /// Best-effort cleanup after any thrown error so streams, the camera and
    /// HUD windows are never left running.
    private func emergencyTeardown() async {
        hud.hideAll()
        screenRecorder.onFailure = nil
        if screenRecorder.isRecording {
            do {
                try await screenRecorder.stop()
            } catch {
                NSLog("Goatd: error while stopping the screen stream after a failure: \(error.localizedDescription)")
            }
        }
        screenRecorder.alwaysExcludedWindowNumbers = []
        if cameraStartAttempted {
            camera.stopRecording()
            let deadline = Date().addingTimeInterval(4)
            while cameraResult == nil, Date() < deadline {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        camera.stopPreview()
    }

    // MARK: - Geometry and files

    private func resolveDisplay(for prefs: AppPreferences, area: RegionSelection?) -> DisplayOption {
        if let area {
            if let match = displays.first(where: { $0.id == area.displayID }) {
                return match
            }
            return DisplayOption(
                id: area.displayID,
                name: "Display",
                pixelSize: CGSize(width: area.displayPointSize.width * 2, height: area.displayPointSize.height * 2),
                pointSize: area.displayPointSize,
                isMain: false
            )
        }
        if let selectedDisplayID, let match = displays.first(where: { $0.id == selectedDisplayID }) {
            return match
        }
        if let first = displays.first { return first }
        return DisplayOption(
            id: CGMainDisplayID(),
            name: "Main display",
            pixelSize: CGSize(width: 1920, height: 1080),
            pointSize: CGSize(width: 1920, height: 1080),
            isMain: true
        )
    }

    /// The live camera bubble sits exactly where CameraBubbleLayout places the
    /// bubble in the exported frame, translated from the display's top-left
    /// points into Cocoa screen coordinates.
    private func bubblePreviewFrame(preferences: AppPreferences, display: DisplayOption, area: RegionSelection?) -> CGRect? {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
        }) ?? NSScreen.main else {
            return nil
        }

        let local: CGRect
        if let area {
            let insideArea = CameraBubbleLayout.rect(
                in: area.rectInDisplay.size,
                position: preferences.cameraBubblePosition,
                diameterFraction: preferences.cameraBubbleSize
            )
            local = insideArea.offsetBy(dx: area.rectInDisplay.minX, dy: area.rectInDisplay.minY)
        } else {
            local = CameraBubbleLayout.rect(
                in: screen.frame.size,
                position: preferences.cameraBubblePosition,
                diameterFraction: preferences.cameraBubbleSize
            )
        }
        return CGRect(
            x: screen.frame.minX + local.minX,
            y: screen.frame.maxY - local.maxY,
            width: local.width,
            height: local.height
        )
    }

    private func cameraOnlyPreviewFrame() -> CGRect {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return CGRect(x: 200, y: 200, width: 520, height: 292)
        }
        let width = min(540, max(320, screen.visibleFrame.width * 0.42))
        let height = (width * 9 / 16).rounded()
        let top = screen.visibleFrame.maxY - 74
        return CGRect(
            x: screen.frame.midX - width / 2,
            y: top - height,
            width: width,
            height: height
        )
    }

    private func makeTempDirectory(for sessionToken: UUID) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Goatd", isDirectory: true)
            .appendingPathComponent(sessionToken.uuidString, isDirectory: true)
        do {
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            throw GoatdError.exportFailed("Could not create a temporary folder: \(error.localizedDescription)")
        }
    }

    private func removeTempDirectory() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    private func moveCapture(from source: URL, to destination: URL) throws {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            throw GoatdError.exportFailed("Could not save the recording: \(error.localizedDescription)")
        }
    }

    private func finishSession() {
        elapsedTask?.cancel()
        elapsedTask = nil
        stopContinuation = nil
        runningTask = nil
        token = nil
        prefsSnapshot = nil
        completion = nil
        stopRequested = false
        cancelled = false
        pendingFailure = nil
        phase = .idle
        activeMode = nil
        activeAreaSize = nil
        startedAt = nil
        elapsed = 0
        finalElapsed = 0
        cameraResult = nil
        cameraStartAttempted = false
        cameraRecordingStarted = false
        exportCompleted = false
        tempDirectory = nil
        finalOutputURL = nil
        currentScreenURL = nil
        cameraTempURL = nil
    }
}
