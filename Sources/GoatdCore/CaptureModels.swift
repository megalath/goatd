import CoreGraphics
import Foundation

/// What a Goatd recording contains.
public enum RecordingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case camera
    case screen
    case screenAndCamera

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .camera: "Camera only"
        case .screen: "Screen only"
        case .screenAndCamera: "Screen + camera"
        }
    }

    public var subtitle: String {
        switch self {
        case .camera: "Record yourself with your Mac's camera and microphone."
        case .screen: "Record a display or a selected area with system audio and microphone."
        case .screenAndCamera: "Record your screen with your camera in a circular bubble."
        }
    }

    public var symbolName: String {
        switch self {
        case .camera: "person.crop.circle"
        case .screen: "rectangle.inset.filled.and.person.filled"
        case .screenAndCamera: "person.and.background.dotted"
        }
    }

    public var recordsScreen: Bool { self != .camera }
    public var recordsCamera: Bool { self != .screen }
}

/// Where the circular camera bubble sits in a screen recording.
public enum CameraBubblePosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        }
    }
}

/// Upper bound applied to the recording height. Native keeps the source size.
public enum RecordingQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case p720
    case p1080
    case native

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .p720: "720p"
        case .p1080: "1080p"
        case .native: "Native"
        }
    }

    public var maxHeight: CGFloat? {
        switch self {
        case .p720: 720
        case .p1080: 1080
        case .native: nil
        }
    }

    /// Returns an even-sized output that fits inside the quality's height cap
    /// without upscaling the source. Video encoders require even dimensions.
    public func outputSize(for source: CGSize) -> CGSize {
        let width = max(2, source.width)
        let height = max(2, source.height)
        let scale: CGFloat
        if let maxHeight, height > maxHeight {
            scale = maxHeight / height
        } else {
            scale = 1
        }
        return CGSize(
            width: Self.even(max(2, (width * scale).rounded())),
            height: Self.even(max(2, (height * scale).rounded()))
        )
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        let integer = Int(value.rounded())
        return CGFloat(max(2, integer.isMultiple(of: 2) ? integer : integer + 1))
    }
}

/// A screenshot flow started from a shortcut or the menu bar.
public enum ScreenshotFlow: String, Codable, CaseIterable, Identifiable, Sendable {
    case area
    case fullScreen
    case window
    /// Joins frames of a scrolling region into one tall image.
    case scrolling
    /// Recognizes text and QR codes in an area and copies them. Makes no image.
    case text
    /// Captures the same rectangle as the previous area capture.
    case repeatArea

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .area: "Area"
        case .fullScreen: "Full screen"
        case .window: "Window"
        case .scrolling: "Scrolling page"
        case .text: "Copy text"
        case .repeatArea: "Repeat area"
        }
    }
}

/// UI appearance override. System follows macOS.
public enum AppAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Actions Goatd can bind to a global shortcut.
public enum HotKeyAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case shootArea
    case shootText
    case shootFullScreen
    case shootWindow
    case shootScrolling
    case repeatArea
    case reopenLast
    case openClipboard
    case toggleRecording
    case toggleKeepAwake
    case switchMac

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .toggleRecording: "Start / stop recording"
        case .shootArea: "Capture area"
        case .shootFullScreen: "Capture full screen"
        case .shootWindow: "Capture window"
        case .shootScrolling: "Capture scrolling page"
        case .shootText: "Copy text from screen"
        case .repeatArea: "Repeat last area"
        case .reopenLast: "Reopen last screenshot"
        case .openClipboard: "Edit image from clipboard"
        case .toggleKeepAwake: "Toggle keep awake"
        case .switchMac: "Switch mouse and keyboard to the other Mac"
        }
    }

    public var groupTitle: String {
        switch self {
        case .toggleRecording: "Recording"
        case .shootArea, .shootFullScreen, .shootWindow, .shootScrolling, .shootText,
             .repeatArea, .reopenLast, .openClipboard: "Screenshots"
        case .toggleKeepAwake: "Keep awake"
        case .switchMac: "Mouse & keyboard"
        }
    }
}

/// A user-drawn selection on one display. Coordinates use the display's local
/// top-left origin in points, matching overlay and SCStream source rectangles.
public struct RegionSelection: Equatable, Sendable {
    public var displayID: UInt32
    public var displayPointSize: CGSize
    public var rectInDisplay: CGRect

    public init(displayID: UInt32, displayPointSize: CGSize, rectInDisplay: CGRect) {
        self.displayID = displayID
        self.displayPointSize = displayPointSize
        self.rectInDisplay = rectInDisplay
    }
}

/// A display option shown in recording and screenshot settings.
public struct DisplayOption: Identifiable, Hashable, Sendable {
    public var id: UInt32
    public var name: String
    public var pixelSize: CGSize
    public var pointSize: CGSize
    public var isMain: Bool

    public init(id: UInt32, name: String, pixelSize: CGSize, pointSize: CGSize, isMain: Bool) {
        self.id = id
        self.name = name
        self.pixelSize = pixelSize
        self.pointSize = pointSize
        self.isMain = isMain
    }
}

/// A camera or microphone option. `id` is AVFoundation's unique device ID.
public struct MediaDeviceOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Math used by the camera bubble overlay. Rectangles from this helper use a
/// top-left origin, matching bitmap and SwiftUI preview coordinates.
public enum CameraBubbleLayout {
    public static func rect(
        in outputSize: CGSize,
        position: CameraBubblePosition,
        diameterFraction: Double,
        marginFraction: Double = 0.035
    ) -> CGRect {
        let fraction = min(max(diameterFraction, 0.08), 0.6)
        let diameter = max(2, outputSize.height * CGFloat(fraction))
        let margin = outputSize.height * CGFloat(min(max(marginFraction, 0), 0.2))
        let x: CGFloat
        switch position {
        case .bottomLeft, .topLeft:
            x = margin
        case .bottomRight, .topRight:
            x = outputSize.width - margin - diameter
        }
        let y: CGFloat
        switch position {
        case .topLeft, .topRight:
            y = margin
        case .bottomLeft, .bottomRight:
            y = outputSize.height - margin - diameter
        }
        return CGRect(x: x, y: y, width: diameter, height: diameter)
    }
}

/// Screenshot selection math. Overlay selections and CGImage crops share a
/// top-left pixel origin; display metadata arrives in points, so scale is
/// derived from the captured image's pixel size rather than assumed to be 2x.
public enum ScreenshotGeometry {
    public static func standardizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    /// Selection rectangle for a drag, optionally locked to a square. The
    /// square grows toward the pointer so it never flips away from the drag.
    public static func selectionRect(from start: CGPoint, to end: CGPoint, square: Bool) -> CGRect {
        guard square else { return standardizedRect(from: start, to: end) }
        let side = max(abs(end.x - start.x), abs(end.y - start.y))
        return standardizedRect(
            from: start,
            to: CGPoint(
                x: start.x + (end.x < start.x ? -side : side),
                y: start.y + (end.y < start.y ? -side : side)
            )
        )
    }

    /// Converts a selection measured in display points (top-left origin) into
    /// a pixel crop rect for the captured CGImage, clamped to the image.
    public static func pixelCropRect(
        selection: CGRect,
        displayPointSize: CGSize,
        imagePixelSize: CGSize
    ) -> CGRect {
        guard displayPointSize.width > 0, displayPointSize.height > 0 else {
            return .zero
        }
        let standardized = selection.standardized
        let scaleX = imagePixelSize.width / displayPointSize.width
        let scaleY = imagePixelSize.height / displayPointSize.height
        let raw = CGRect(
            x: standardized.minX * scaleX,
            y: standardized.minY * scaleY,
            width: standardized.width * scaleX,
            height: standardized.height * scaleY
        ).integral
        return raw.intersection(CGRect(origin: .zero, size: imagePixelSize)).standardized
    }

    /// Converts a crop rectangle in captured pixel coordinates back into the
    /// display-point rectangle used by the annotation canvas.
    public static func displayPoints(
        forPixelCrop crop: CGRect,
        imagePixelSize: CGSize,
        displayPointSize: CGSize
    ) -> CGRect {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else { return .zero }
        let scaleX = displayPointSize.width / imagePixelSize.width
        let scaleY = displayPointSize.height / imagePixelSize.height
        return CGRect(
            x: crop.minX * scaleX,
            y: crop.minY * scaleY,
            width: crop.width * scaleX,
            height: crop.height * scaleY
        )
    }
}
