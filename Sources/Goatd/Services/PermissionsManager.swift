import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation

/// Tracks the four macOS privacy grants Goatd depends on and routes users to
/// the exact System Settings pane when a grant is missing. TCC answers are
/// cached by the system, so `refresh()` is called after every request and
/// whenever the app becomes active again after a trip to System Settings.
@MainActor
final class PermissionsManager: ObservableObject {
    @Published private(set) var screenRecording = false
    @Published private(set) var camera: AVAuthorizationStatus = .notDetermined
    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    @Published private(set) var accessibility = false
    @Published private(set) var clipboard = false

    init() {
        refresh()
    }

    var cameraGranted: Bool { camera == .authorized }
    var microphoneGranted: Bool { microphone == .authorized }

    func refresh() {
        screenRecording = CGPreflightScreenCaptureAccess()
        camera = CameraRecorderService.cameraAuthorizationStatus()
        microphone = CameraRecorderService.microphoneAuthorizationStatus()
        accessibility = AXIsProcessTrusted()
        clipboard = ClipboardCarrier.isAllowed
    }

    /// Triggers the system screen-recording prompt. macOS only applies a new
    /// grant after the app relaunches, so callers tell the user to reopen Goatd.
    func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        refresh()
    }

    func requestCamera() async {
        _ = await CameraRecorderService.requestCameraAccess()
        refresh()
    }

    func requestMicrophone() async {
        _ = await CameraRecorderService.requestMicrophoneAccess()
        refresh()
    }

    /// Accessibility is only needed to act in other apps: automatic scrolling,
    /// pasting saved text, and sharing the mouse and keyboard.
    func requestAccessibility() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    func openSettings(for pane: PrivacyPane) {
        guard let url = URL(string: pane.settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    enum PrivacyPane {
        case screenRecording
        case camera
        case microphone
        case accessibility
        case clipboard

        var settingsURL: String {
            switch self {
            case .screenRecording:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            case .camera:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
            case .microphone:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            case .accessibility:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            case .clipboard:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard"
            }
        }
    }
}
