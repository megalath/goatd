import AppKit
import CoreGraphics
import GoatdCore
import ScreenCaptureKit

/// One display's pixels at the moment a capture started.
struct FrozenDisplay {
    let id: CGDirectDisplayID
    /// Cocoa global frame, bottom-left origin.
    let frame: CGRect
    let image: CGImage

    /// Image pixels per point, taken from the image instead of assuming 2x.
    var scale: CGFloat { CGFloat(image.width) / max(1, frame.width) }
}

/// The only code that talks to ScreenCaptureKit for still images.
///
/// Every screenshot flow and scrolling capture go through here, so the Retina
/// size rule, color space and permission wording exist once. SCDisplay reports
/// its size in points: passing that size to the capture gives a half-resolution
/// image on Retina screens, so sizes always come from the filter's pixel scale.
@MainActor
enum ScreenCapturer {
    static let permissionMessage = """
    Goatd needs Screen Recording permission. Turn on Goatd in System Settings → \
    Privacy & Security → Screen & System Audio Recording, then relaunch Goatd.
    """

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func screenUnderPointer() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Nil when capture is allowed. Checked before any overlay appears, because
    /// a system prompt behind a full-screen overlay looks like a hang.
    static func permissionError() -> GoatdError? {
        if CGPreflightScreenCaptureAccess() { return nil }
        requestAccess()
        return .permission(permissionMessage)
    }

    /// Captures every display at once, so a selection can start on any of them
    /// and menus or hover states stay in the picture.
    static func freezeDisplays(includeCursor: Bool) async throws -> (displays: [FrozenDisplay], windows: [SCWindow]) {
        try await FloatingHUD.clearForCapture()
        let content = try await shareableContent()
        var frozen: [FrozenDisplay] = []
        for screen in NSScreen.screens {
            guard let id = displayID(for: screen),
                  let display = content.displays.first(where: { $0.displayID == id })
            else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let image = try await capture(filter: filter, region: nil, includeCursor: includeCursor)
            frozen.append(FrozenDisplay(id: id, frame: screen.frame, image: image))
        }
        guard !frozen.isEmpty else { throw GoatdError.noDisplay }
        return (frozen, selectableWindows(in: content))
    }

    static func captureDisplay(_ id: CGDirectDisplayID, includeCursor: Bool) async throws -> CGImage {
        try await FloatingHUD.clearForCapture()
        let content = try await shareableContent()
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw GoatdError.noDisplay }
        return try await capture(
            filter: SCContentFilter(display: display, excludingWindows: []),
            region: nil,
            includeCursor: includeCursor
        )
    }

    static func captureWindow(_ window: SCWindow) async throws -> (image: CGImage, scale: CGFloat) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await capture(filter: filter, region: nil, includeCursor: false)
        return (image, pixelScale(of: filter))
    }

    /// A reusable filter for repeated captures of one display that leaves out
    /// Goatd's own windows. Scrolling capture shows controls while it runs.
    static func filterExcludingOwnWindows(display id: CGDirectDisplayID) async throws -> SCContentFilter {
        let content = try await shareableContent()
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw GoatdError.noDisplay }
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = content.windows.filter { $0.owningApplication?.processID == pid }
        return SCContentFilter(display: display, excludingWindows: own)
    }

    /// `region` is in display points with a top-left origin.
    static func capture(filter: SCContentFilter, region: CGRect?, includeCursor: Bool) async throws -> CGImage {
        let scale = pixelScale(of: filter)
        let size = region?.size ?? filter.contentRect.size
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((size.width * scale).rounded()))
        configuration.height = max(1, Int((size.height * scale).rounded()))
        if let region { configuration.sourceRect = region }
        configuration.showsCursor = includeCursor
        configuration.captureResolution = .best
        configuration.scalesToFit = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.colorSpaceName = CGColorSpace.sRGB
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw readable(error)
        }
    }

    // MARK: - Helpers

    private static func pixelScale(of filter: SCContentFilter) -> CGFloat {
        let scale = CGFloat(filter.pointPixelScale)
        return scale > 0 ? scale : 2
    }

    private static func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw readable(error)
        }
    }

    /// Windows a user can point at, front to back. SCShareableContent does not
    /// promise an order, so the window server's list supplies it.
    private static func selectableWindows(in content: SCShareableContent) -> [SCWindow] {
        var order: [CGWindowID: Int] = [:]
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        for (index, entry) in ((info as? [[String: Any]]) ?? []).enumerated() {
            if let number = entry[kCGWindowNumber as String] as? NSNumber { order[number.uint32Value] = index }
        }
        return content.windows
            .filter { window in
                // Up to, not including, the Dock. Always-on-top windows count:
                // skipping one would capture whatever is behind it instead.
                window.isOnScreen && (0..<Int(CGWindowLevelForKey(.dockWindow))).contains(window.windowLayer)
                    && window.frame.width >= 40 && window.frame.height >= 40
                    && order[window.windowID] != nil
            }
            .sorted { order[$0.windowID, default: .max] < order[$1.windowID, default: .max] }
    }

    /// Denied permission arrives as a generic stream error. Translate it so the
    /// message says what to do.
    private static func readable(_ error: Error) -> Error {
        if (error as NSError).code == SCStreamError.userDeclined.rawValue || !CGPreflightScreenCaptureAccess() {
            requestAccess()
            return GoatdError.permission(permissionMessage)
        }
        return GoatdError.captureFailed(error.localizedDescription)
    }

    /// The request call blocks until the prompt is answered, so it runs off the
    /// main thread.
    private static func requestAccess() {
        DispatchQueue.global(qos: .userInitiated).async { _ = CGRequestScreenCaptureAccess() }
    }
}
