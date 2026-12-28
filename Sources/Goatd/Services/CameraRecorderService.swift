import AVFoundation
import Combine
import Foundation
import GoatdCore

/// Owns the one camera capture session used for both the live preview and
/// camera recordings.
///
/// Why a single long-lived session: `AVCaptureVideoPreviewLayer` binds to a
/// specific `AVCaptureSession` instance. Tearing the session down between
/// takes would blank the preview and invalidate every attached layer, so each
/// start instead reconfigures inputs on the same session and only toggles
/// `startRunning`/`stopRunning`.
///
/// Threading: `AVCaptureSession` configuration and `startRunning` block for
/// tens of milliseconds, and `startRunning` must never run on the main thread.
/// All of it happens on `sessionQueue`; every `@Published` mutation hops back
/// to the main actor first.
@MainActor
final class CameraRecorderService: NSObject, ObservableObject {
    @Published private(set) var authorizationStatus: AVAuthorizationStatus
    @Published private(set) var cameraDevices: [MediaDeviceOption] = []
    @Published private(set) var microphoneDevices: [MediaDeviceOption] = []
    @Published private(set) var isPreviewRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var lastError: String?

    /// Mirroring the preview should use. The preview view applies this to its
    /// own layer connection; recordings apply it to the movie output's video
    /// connection so the file matches what the user saw on screen.
    private(set) var previewMirror = false

    /// The session the preview layer attaches to. Exposed because a preview
    /// layer needs the session object itself, not a copy.
    var captureSession: AVCaptureSession { session }

    private let session = AVCaptureSession()
    private let movieFileOutput = AVCaptureMovieFileOutput()
    private let sessionQueue = DispatchQueue(label: "com.goatd.camera.session")

    /// Non-nil only while a recording is in flight. The recording completion
    /// is the app's signal that the file is fully written, so it is stored
    /// here and called exactly once from the delegate path.
    private var pendingRecordingCompletion: ((Result<URL, Error>) -> Void)?
    private var elapsedTask: Task<Void, Never>?

    /// Weak so a dismissed preview view is released without the service
    /// holding its layer (and session) alive.
    private let previewLayers = NSHashTable<AVCaptureVideoPreviewLayer>.weakObjects()

    override init() {
        authorizationStatus = Self.cameraAuthorizationStatus()
        super.init()
        refreshDevices()
    }

    // MARK: - Devices

    /// Populates the camera and microphone pickers. Discovery is synchronous
    /// but only inspects the device list, which is cheap enough for the main
    /// actor and keeps `init` deterministic for the UI.
    func refreshDevices() {
        authorizationStatus = Self.cameraAuthorizationStatus()
        cameraDevices = Self.discoveredCameras().map {
            MediaDeviceOption(id: $0.uniqueID, name: $0.localizedName)
        }
        microphoneDevices = Self.discoveredMicrophones().map {
            MediaDeviceOption(id: $0.uniqueID, name: $0.localizedName)
        }
    }

    // MARK: - Permissions

    nonisolated static func cameraAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    nonisolated static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// Requests camera access. The completion-handler API is wrapped in a
    /// continuation because it is available on every macOS 15 SDK, while the
    /// async overload is not.
    nonisolated static func requestCameraAccess() async -> Bool {
        await requestAccess(for: .video)
    }

    nonisolated static func requestMicrophoneAccess() async -> Bool {
        await requestAccess(for: .audio)
    }

    private nonisolated static func requestAccess(for mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: mediaType) { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    // MARK: - Preview

    /// Configures the requested camera and starts the session if needed.
    /// Mirroring is stored so views that attach later pick it up.
    func startPreview(cameraID: String?, mirror: Bool, completion: ((Error?) -> Void)? = nil) {
        previewMirror = mirror
        let status = Self.cameraAuthorizationStatus()
        authorizationStatus = status
        guard status == .authorized else {
            let error = GoatdError.permission(
                "Camera access is required. Enable Goatd in System Settings → Privacy & Security → Camera."
            )
            lastError = error.localizedDescription
            completion?(error)
            return
        }

        // Reconfiguring inputs mid-recording would drop frames or fail the
        // take, so only the mirroring changes while a recording is active.
        guard !isRecording, !movieFileOutput.isRecording, pendingRecordingCompletion == nil else {
            applyPreviewMirroring()
            completion?(nil)
            return
        }

        if cameraDevices.isEmpty {
            refreshDevices()
        }

        let session = self.session
        let output = self.movieFileOutput
        let queue = sessionQueue
        // Preview only needs audio when the user already granted it; adding an
        // input would otherwise trigger a microphone prompt just for a preview.
        let includeMicrophone = Self.microphoneAuthorizationStatus() == .authorized

        queue.async { [weak self] in
            let configuration = Self.configureSession(
                session,
                output: output,
                cameraID: cameraID,
                microphoneID: nil,
                includeMicrophone: includeMicrophone
            )

            switch configuration {
            case .success:
                if !session.isRunning {
                    session.startRunning()
                }
                let running = session.isRunning
                Task { @MainActor in
                    guard let self else { return }
                    self.isPreviewRunning = running
                    self.applyPreviewMirroring()
                    completion?(nil)
                }
            case .failure(let error):
                let running = session.isRunning
                Task { @MainActor in
                    guard let self else { return }
                    self.isPreviewRunning = running
                    self.lastError = error.localizedDescription
                    completion?(error)
                }
            }
        }
    }

    /// Stops the session unless a recording is in flight. The coordinator
    /// stops the preview after a recording finishes, so a stop request during
    /// recording is deliberately ignored instead of truncating the take.
    func stopPreview() {
        guard !isRecording, !movieFileOutput.isRecording, pendingRecordingCompletion == nil else {
            NSLog("Goatd: ignoring stopPreview while a camera recording is in progress.")
            return
        }
        isPreviewRunning = false
        let session = self.session
        sessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    /// Updates mirroring for the live preview layers and for the recorded
    /// file's connection, which keeps "what you see" and "what you get" aligned.
    /// A take already in flight keeps the mirroring it started with, because
    /// written frames cannot change retroactively.
    func updatePreviewMirror(_ mirrored: Bool) {
        previewMirror = mirrored
        applyPreviewMirroring()

        guard !isRecording, !movieFileOutput.isRecording, pendingRecordingCompletion == nil else {
            return
        }
        let output = movieFileOutput
        sessionQueue.async {
            guard let connection = output.connection(with: .video),
                  connection.isVideoMirroringSupported
            else { return }
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    /// Called by `CameraPreviewView` when its layer is created.
    func registerPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayers.add(layer)
        applyMirroring(to: layer)
    }

    /// Called by `CameraPreviewView` when its layer is dismantled. Weak
    /// storage already handles deallocation; this just trims the table early.
    func unregisterPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayers.remove(layer)
    }

    private func applyPreviewMirroring() {
        for layer in previewLayers.allObjects {
            applyMirroring(to: layer)
        }
    }

    private func applyMirroring(to layer: AVCaptureVideoPreviewLayer) {
        // The connection does not exist until the session has a video input,
        // so a nil connection here is expected and the next update retries.
        guard let connection = layer.connection,
              connection.isVideoMirroringSupported
        else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = previewMirror
    }

    // MARK: - Recording

    /// Records camera (and optionally microphone) to `url`, which must be a
    /// `.mov` because `AVCaptureMovieFileOutput` writes QuickTime. The lead's
    /// exporter remuxes that file into the final `.mp4`.
    ///
    /// The completion fires when the file output has finished writing, not
    /// when recording starts, because only then is the file usable. Start
    /// failures are reported immediately instead.
    func startRecording(
        to url: URL,
        cameraID: String?,
        microphoneID: String?,
        includeMicrophone: Bool,
        mirror: Bool,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        guard url.pathExtension.lowercased() == "mov" else {
            let error = GoatdError.recordingFailed(
                "Camera recordings must be written to a .mov file so they can be exported to MP4."
            )
            lastError = error.localizedDescription
            completion(.failure(error))
            return
        }

        guard pendingRecordingCompletion == nil, !movieFileOutput.isRecording else {
            let error = GoatdError.recordingFailed("A camera recording is already in progress.")
            lastError = error.localizedDescription
            completion(.failure(error))
            return
        }

        let status = Self.cameraAuthorizationStatus()
        authorizationStatus = status
        guard status == .authorized else {
            let error = GoatdError.permission(
                "Camera access is required. Enable Goatd in System Settings → Privacy & Security → Camera."
            )
            lastError = error.localizedDescription
            completion(.failure(error))
            return
        }

        // Fail before the take starts rather than silently producing a
        // video-only file the user did not ask for.
        if includeMicrophone, Self.microphoneAuthorizationStatus() != .authorized {
            let error = GoatdError.permission(
                "Microphone access is required. Enable Goatd in System Settings → Privacy & Security → Microphone."
            )
            lastError = error.localizedDescription
            completion(.failure(error))
            return
        }

        if cameraDevices.isEmpty {
            refreshDevices()
        }

        pendingRecordingCompletion = completion
        previewMirror = mirror
        applyPreviewMirroring()

        let session = self.session
        let output = self.movieFileOutput
        let queue = sessionQueue

        queue.async { [weak self] in
            guard let self else { return }

            let configuration = Self.configureSession(
                session,
                output: output,
                cameraID: cameraID,
                microphoneID: microphoneID,
                includeMicrophone: includeMicrophone
            )

            switch configuration {
            case .failure(let error):
                Task { @MainActor in
                    self.failPendingRecording(error)
                }
            case .success:
                if !session.isRunning {
                    session.startRunning()
                }

                if let connection = output.connection(with: .video),
                   connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = mirror
                }

                // A stale file at the destination makes the output refuse the
                // take; the caller hands us a fresh temp URL, so anything
                // there is a leftover.
                try? FileManager.default.removeItem(at: url)
                output.startRecording(to: url, recordingDelegate: self)
            }
        }
    }

    /// Asks the file output to finish the current take. `isRecording` stays
    /// true until the delegate reports the file is written, so the UI does not
    /// claim a completed recording before it exists on disk.
    ///
    /// The stop is queued instead of called directly because a user can stop
    /// in the window between `startRecording(to:...)` returning and the output
    /// reporting `isRecording`. Running the stop after the queued start closes
    /// that gap; on a session with no active take it is a no-op.
    func stopRecording() {
        guard isRecording || movieFileOutput.isRecording || pendingRecordingCompletion != nil else {
            return
        }
        let output = movieFileOutput
        sessionQueue.async {
            if output.isRecording {
                output.stopRecording()
            }
        }
    }

    private func failPendingRecording(_ error: Error) {
        finishRecording(.failure(error))
    }

    /// Single exit point for a take, which guarantees the completion runs once
    /// even if the delegate reports both a start error and a finish error.
    private func finishRecording(_ result: Result<URL, Error>) {
        stopElapsedTimer()
        isRecording = false
        if case .failure(let error) = result {
            lastError = error.localizedDescription
        }
        guard let completion = pendingRecordingCompletion else { return }
        pendingRecordingCompletion = nil
        completion(result)
    }

    // MARK: - Elapsed time

    private func startElapsedTimer() {
        stopElapsedTimer()
        elapsed = 0
        let start = Date()
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled else { return }
                self.elapsed = Date().timeIntervalSince(start)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTask?.cancel()
        elapsedTask = nil
    }

    // MARK: - Session configuration (session queue only)

    /// Builds and applies inputs and the movie output on the shared session.
    /// Reuses the existing input when the device is unchanged so preview
    /// layers keep their connection and the camera is not reopened.
    private nonisolated static func configureSession(
        _ session: AVCaptureSession,
        output: AVCaptureMovieFileOutput,
        cameraID: String?,
        microphoneID: String?,
        includeMicrophone: Bool
    ) -> Result<Void, Error> {
        guard let camera = resolvedCamera(id: cameraID) else {
            return .failure(GoatdError.noCamera)
        }

        let existingVideo = videoInput(in: session)
        var newVideoInput: AVCaptureDeviceInput?
        if existingVideo?.device.uniqueID != camera.uniqueID {
            do {
                newVideoInput = try AVCaptureDeviceInput(device: camera)
            } catch {
                return .failure(GoatdError.message(
                    "The camera \(camera.localizedName) could not be opened: \(error.localizedDescription)"
                ))
            }
        }

        let existingAudio = audioInput(in: session)
        var newAudioInput: AVCaptureDeviceInput?
        if includeMicrophone {
            guard let microphone = resolvedMicrophone(id: microphoneID) else {
                return .failure(GoatdError.noMicrophone)
            }
            if existingAudio?.device.uniqueID != microphone.uniqueID {
                do {
                    newAudioInput = try AVCaptureDeviceInput(device: microphone)
                } catch {
                    return .failure(GoatdError.message(
                        "The microphone \(microphone.localizedName) could not be opened: \(error.localizedDescription)"
                    ))
                }
            }
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // `.high` gives 1080p, the resolution this app records at. `.photo`
        // is for still capture and stalls video recording.
        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }

        if let newVideoInput {
            if let existingVideo {
                session.removeInput(existingVideo)
            }
            guard session.canAddInput(newVideoInput) else {
                return .failure(GoatdError.message(
                    "The camera \(camera.localizedName) cannot be used for recording."
                ))
            }
            session.addInput(newVideoInput)
        }

        if includeMicrophone, let newAudioInput {
            if let existingAudio {
                session.removeInput(existingAudio)
            }
            guard session.canAddInput(newAudioInput) else {
                return .failure(GoatdError.message("The selected microphone cannot be used for recording."))
            }
            session.addInput(newAudioInput)
        } else if !includeMicrophone, let existingAudio {
            session.removeInput(existingAudio)
        }

        if !session.outputs.contains(where: { $0 === output }) {
            guard session.canAddOutput(output) else {
                return .failure(GoatdError.recordingFailed(
                    "The camera output could not be added to the capture session."
                ))
            }
            session.addOutput(output)
        }

        return .success(())
    }

    private nonisolated static func discoveredCameras() -> [AVCaptureDevice] {
        // `.external` supersedes the deprecated `.externalUnknown` on macOS 14+,
        // and `.continuityCamera` covers iPhone cameras when the system exposes
        // them as that type.
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .external,
            .continuityCamera,
        ]
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    private nonisolated static func discoveredMicrophones() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [.microphone, .external]
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .audio,
            position: .unspecified
        ).devices
    }

    /// Resolves the requested camera. A nil ID means the system default; a
    /// preferred device that has disappeared falls back to the first available
    /// camera with a log, never a crash.
    private nonisolated static func resolvedCamera(id: String?) -> AVCaptureDevice? {
        let devices = discoveredCameras()
        if let id, let match = devices.first(where: { $0.uniqueID == id }) {
            return match
        }
        if let id {
            NSLog("Goatd: camera %@ is unavailable; falling back to the default camera.", id)
        }
        return AVCaptureDevice.default(for: .video) ?? devices.first
    }

    private nonisolated static func resolvedMicrophone(id: String?) -> AVCaptureDevice? {
        let devices = discoveredMicrophones()
        if let id, let match = devices.first(where: { $0.uniqueID == id }) {
            return match
        }
        if let id {
            NSLog("Goatd: microphone %@ is unavailable; falling back to the default microphone.", id)
        }
        return AVCaptureDevice.default(for: .audio) ?? devices.first
    }

    private nonisolated static func videoInput(in session: AVCaptureSession) -> AVCaptureDeviceInput? {
        session.inputs
            .compactMap { $0 as? AVCaptureDeviceInput }
            .first { $0.device.hasMediaType(.video) }
    }

    private nonisolated static func audioInput(in session: AVCaptureSession) -> AVCaptureDeviceInput? {
        session.inputs
            .compactMap { $0 as? AVCaptureDeviceInput }
            .first { $0.device.hasMediaType(.audio) }
    }

    // MARK: - Recording delegate (main actor)

    private func didStartRecording(to url: URL) {
        guard pendingRecordingCompletion != nil else {
            // A finish already resolved the take; stop anything still running.
            movieFileOutput.stopRecording()
            return
        }
        lastError = nil
        isRecording = true
        elapsed = 0
        startElapsedTimer()
    }

    private func didFinishRecording(to url: URL, error: Error?) {
        if let failure = Self.recordingFailure(error: error, url: url) {
            finishRecording(.failure(failure))
        } else {
            finishRecording(.success(url))
        }
    }

    /// Interprets the file output's result. AVFoundation reports some usable
    /// recordings as errors, so `AVErrorRecordingSuccessfullyFinishedKey`
    /// decides whether the file is playable.
    private nonisolated static func recordingFailure(error: Error?, url: URL) -> Error? {
        if let error = error as NSError? {
            let finished = error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
            if !finished {
                return GoatdError.recordingFailed(error.localizedDescription)
            }
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        guard (size?.intValue ?? 0) > 0 else {
            return GoatdError.recordingFailed("The camera recording finished without writing a file.")
        }
        return nil
    }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

/// The file output calls these on its own queue, so every path hops to the
/// main actor before touching published state.
extension CameraRecorderService: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        Task { @MainActor in
            self.didStartRecording(to: fileURL)
        }
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        Task { @MainActor in
            self.didFinishRecording(to: outputFileURL, error: error)
        }
    }
}
