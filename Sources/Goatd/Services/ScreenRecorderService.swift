import CoreGraphics
import Foundation
import GoatdCore
import ScreenCaptureKit

/// Everything one screen recording needs. The coordinator builds this before
/// the stream starts so ScreenRecorderService never reads UI preferences.
struct ScreenCaptureRequest: Sendable {
    var displayID: UInt32?
    /// Selected area in display-local points with a top-left origin. nil records
    /// the whole display. Area recordings capture at native pixels and crop in
    /// the compositor so the raw capture never depends on sourceRect semantics.
    var areaInDisplayPoints: CGRect?
    var quality: RecordingQuality
    var frameRate: Int
    var captureSystemAudio: Bool
    var captureMicrophone: Bool
    var microphoneDeviceID: String?
    var showCursor: Bool
    var excludeGoatdWindows: Bool
    /// Final container: the recording output writes MPEG-4 directly.
    var outputURL: URL
}

/// Thin wrapper around ScreenCaptureKit's SCRecordingOutput (macOS 15+). It
/// records a display plus system audio and microphone into one MP4, with the
/// microphone mix handled by SCRecordingOutputConfiguration on macOS 27.
@MainActor
final class ScreenRecorderService: NSObject {
    private(set) var isRecording = false

    /// Window numbers that must never appear in a recording (the live bubble
    /// preview and recording controls). Kept separate from the user's
    /// "exclude Goatd windows" preference so the preview never doubles up.
    var alwaysExcludedWindowNumbers: Set<Int> = []

    /// Called when the stream dies unexpectedly mid-recording (display
    /// unplugged, permission revoked). The coordinator stops the other tracks.
    var onFailure: ((Error) -> Void)?

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var finishContinuation: CheckedContinuation<Void, Error>?
    private var finishOutcome: Result<Void, Error>?
    private var pendingFailure: Error?
    private var finishTimeout: Task<Void, Never>?
    private var isStopping = false

    /// Starts recording. Returns once ScreenCaptureKit reports capture started;
    /// the output file is finalized by `stop()`.
    func start(_ request: ScreenCaptureRequest) async throws {
        guard !isRecording else {
            throw GoatdError.recordingFailed("A screen recording is already running.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw GoatdError.permission(
                "Screen Recording access is required. Enable Goatd in System Settings → Privacy & Security → Screen Recording, then relaunch Goatd."
            )
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw GoatdError.permission(
                "ScreenCaptureKit could not list displays. Grant Screen Recording to Goatd in System Settings and relaunch. (\(error.localizedDescription))"
            )
        }

        guard let display = content.displays.first(where: { $0.displayID == request.displayID })
            ?? content.displays.first
        else {
            throw GoatdError.noDisplay
        }

        let pointSize = CGSize(width: display.width, height: display.height)
        // The coordinator crops with the catalog's size, so the stream must use the same one.
        let pixelSize = DisplayCatalog.current().first { $0.id == display.displayID }?.pixelSize ?? pointSize

        let streamSize: CGSize
        if let area = request.areaInDisplayPoints {
            let crop = ScreenshotGeometry.pixelCropRect(
                selection: area,
                displayPointSize: pointSize,
                imagePixelSize: pixelSize
            )
            guard crop.width >= 4, crop.height >= 4 else {
                throw GoatdError.captureFailed("The selected area is too small to record.")
            }
            // Capture native pixels for area recordings; the compositor crops
            // and scales to the requested quality in a later pass.
            streamSize = CGSize(width: evenDimension(pixelSize.width), height: evenDimension(pixelSize.height))
        } else {
            streamSize = request.quality.outputSize(for: pixelSize)
        }

        // ScreenCaptureKit accepts the window objects it handed out; collect
        // the ones belonging to Goatd that should be hidden from the stream.
        let ownPID = getpid()
        let ownBundleID = Bundle.main.bundleIdentifier
        let excluded = content.windows.filter { window in
            if alwaysExcludedWindowNumbers.contains(Int(window.windowID)) { return true }
            guard request.excludeGoatdWindows else { return false }
            let app = window.owningApplication
            if app?.processID == ownPID { return true }
            if let ownBundleID, app?.bundleIdentifier == ownBundleID { return true }
            return false
        }

        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        let configuration = SCStreamConfiguration()
        configuration.width = Int(streamSize.width)
        configuration.height = Int(streamSize.height)
        configuration.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, min(request.frameRate, 120)))
        )
        configuration.queueDepth = 5
        configuration.showsCursor = request.showCursor
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.scalesToFit = false
        configuration.preservesAspectRatio = true
        configuration.capturesAudio = request.captureSystemAudio
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = request.excludeGoatdWindows
        configuration.captureMicrophone = request.captureMicrophone
        if request.captureMicrophone,
           let microphoneID = request.microphoneDeviceID,
           !microphoneID.isEmpty {
            configuration.microphoneCaptureDeviceID = microphoneID
        }

        let outputConfiguration = SCRecordingOutputConfiguration()
        outputConfiguration.outputURL = request.outputURL
        outputConfiguration.outputFileType = .mp4
        if #available(macOS 27.0, *) {
            // One mixed audio track keeps mic and system sound in sync for
            // every player; macOS 15–26 already interleaves into one track.
            outputConfiguration.mixesAudioWithMicrophone = true
        }

        let recorder = SCRecordingOutput(configuration: outputConfiguration, delegate: self)
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)

        finishOutcome = nil
        pendingFailure = nil
        isStopping = false

        do {
            try newStream.addRecordingOutput(recorder)
        } catch {
            throw GoatdError.recordingFailed("Could not attach the recording output: \(error.localizedDescription)")
        }

        stream = newStream
        recordingOutput = recorder
        isRecording = true

        do {
            try await startCapture(newStream)
        } catch {
            cleanup()
            throw GoatdError.recordingFailed(error.localizedDescription)
        }
    }

    /// Stops capture and waits for SCRecordingOutput to finish writing the MP4.
    func stop() async throws {
        guard let stream else {
            if let failure = pendingFailure {
                pendingFailure = nil
                cleanup()
                throw failure
            }
            return
        }
        if let failure = pendingFailure {
            pendingFailure = nil
            cleanup()
            throw failure
        }

        isStopping = true
        do {
            try await stopCapture(stream)
        } catch {
            cleanup()
            throw GoatdError.recordingFailed(error.localizedDescription)
        }

        do {
            try await waitForFinish()
        } catch {
            cleanup()
            throw error
        }

        if let recordingOutput, let currentStream = self.stream {
            _ = try? currentStream.removeRecordingOutput(recordingOutput)
        }
        cleanup()
    }

    // MARK: - Async bridges

    private func startCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.startCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func stopCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.stopCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func waitForFinish() async throws {
        if let outcome = finishOutcome {
            finishOutcome = nil
            try outcome.get()
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finishContinuation = continuation
            // SCRecordingOutput always reports finish after stopCapture on a
            // working stream. The timeout is a last resort so Stop can never
            // hang the coordinator forever on a wedged capture daemon.
            finishTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled else { return }
                self?.resumeFinish(.failure(
                    GoatdError.recordingFailed("Timed out while finishing the screen recording.")
                ))
            }
        }
    }

    private func resumeFinish(_ result: Result<Void, Error>) {
        finishTimeout?.cancel()
        finishTimeout = nil
        if let continuation = finishContinuation {
            finishContinuation = nil
            continuation.resume(with: result)
        } else {
            finishOutcome = result
        }
    }

    // MARK: - Delegate hops

    private func handleFailure(_ error: Error) {
        if isStopping || finishContinuation != nil || stream == nil {
            resumeFinish(.failure(error))
            return
        }
        pendingFailure = error
        onFailure?(error)
    }

    private func handleStreamStopped(_ error: Error) {
        guard stream != nil, !isStopping else { return }
        pendingFailure = error
        onFailure?(error)
    }

    private func handleDidFinish() {
        resumeFinish(.success(()))
    }

    private func cleanup() {
        finishTimeout?.cancel()
        finishTimeout = nil
        if let continuation = finishContinuation {
            finishContinuation = nil
            continuation.resume(throwing: GoatdError.recordingFailed("The screen recording was cancelled."))
        }
        stream = nil
        recordingOutput = nil
        isRecording = false
        isStopping = false
    }

    private func evenDimension(_ value: CGFloat) -> CGFloat {
        let rounded = max(2, Int(value.rounded()))
        return CGFloat(rounded.isMultiple(of: 2) ? rounded : rounded + 1)
    }
}

extension ScreenRecorderService: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.handleStreamStopped(GoatdError.recordingFailed(message))
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.handleFailure(GoatdError.recordingFailed(message))
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in
            self?.handleDidFinish()
        }
    }
}
