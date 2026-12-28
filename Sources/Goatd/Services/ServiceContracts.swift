import Foundation
import GoatdCore

/// Shared errors across capture, recording and editing services. Each case
/// carries a message that is safe to show directly in a toast or alert.
enum GoatdError: LocalizedError, Equatable {
    case message(String)
    case permission(String)
    case cancelled
    case noDisplay
    case noWindow
    case noCamera
    case noMicrophone
    case recordingFailed(String)
    case captureFailed(String)
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .permission(let text): text
        case .cancelled: "Cancelled."
        case .noDisplay: "No display is available to capture."
        case .noWindow: "That window is no longer available."
        case .noCamera: "No camera is available."
        case .noMicrophone: "No microphone is available."
        case .recordingFailed(let text): "Recording failed: \(text)"
        case .captureFailed(let text): "Capture failed: \(text)"
        case .exportFailed(let text): "Export failed: \(text)"
        }
    }
}

/// Result handed back after a screenshot flow. `url` is nil unless the capture
/// was saved to the screenshots folder.
struct ScreenshotOutcome: Equatable, Sendable {
    var url: URL?
    var openedEditor: Bool
}

/// A recording written to disk, handed to the app library after all
/// post-processing (such as camera bubble composition) has finished.
struct RecordingOutcome: Equatable, Sendable {
    var url: URL
    var mode: RecordingMode
    var duration: TimeInterval
}

/// Central notification names used when services finish work on a background
/// queue and the app shell needs to refresh.
extension Notification.Name {
    static let goatdScreenshotSaved = Notification.Name("GoatdScreenshotSaved")
    static let goatdRecordingFinished = Notification.Name("GoatdRecordingFinished")
}
