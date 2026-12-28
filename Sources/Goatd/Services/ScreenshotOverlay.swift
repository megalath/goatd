import AppKit
import GoatdCore
import QuartzCore
import ScreenCaptureKit

/// What the user picked in the capture overlay.
enum OverlaySelection {
    case area(RegionSelection, from: FrozenDisplay)
    case window(SCWindow)
    case color(String)
}

/// Selection UI shown over frozen copies of every display.
///
/// Used by every flow that needs the user to point at something: screenshots,
/// text recognition, scrolling capture and recording an area. One overlay
/// handles both areas and windows, so a single shortcut covers both: drag for an
/// area, click for a window.
///
/// Panels are non-activating. Activating Goatd first would close the menu or
/// popover being captured and, on current macOS, can be refused outright.
@MainActor
final class CaptureOverlayController {
    enum Mode { case area, window }

    private let displays: [FrozenDisplay]
    private let windows: [SCWindow]
    private(set) var mode: Mode
    let prompt: String
    private var panels: [CaptureOverlayPanel] = []
    private var views: [CaptureOverlayView] = []
    private var completion: ((Result<OverlaySelection, Error>) -> Void)?

    init(displays: [FrozenDisplay], windows: [SCWindow], mode: Mode, prompt: String) {
        self.displays = displays
        self.windows = windows
        self.mode = mode
        self.prompt = prompt
    }

    /// The completion runs exactly once, after the overlay is off screen.
    func present(completion: @escaping (Result<OverlaySelection, Error>) -> Void) {
        self.completion = completion
        for display in displays {
            let panel = CaptureOverlayPanel(frame: display.frame)
            let view = CaptureOverlayView(display: display, controller: self)
            panel.contentView = view
            panels.append(panel)
            views.append(view)
            panel.orderFrontRegardless()
        }
        let pointer = NSEvent.mouseLocation
        let active = displays.firstIndex { NSMouseInRect(pointer, $0.frame, false) } ?? 0
        panels[active].makeKey()
        panels[active].makeFirstResponder(views[active])
        refreshPointer()
    }

    func cancel() { finish(.failure(GoatdError.cancelled)) }

    func finish(_ result: Result<OverlaySelection, Error>) {
        guard let completion else { return }
        self.completion = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        NSCursor.arrow.set()
        completion(result)
    }

    func toggleMode() {
        mode = mode == .area ? .window : .area
        refreshPointer()
    }

    /// Moves the pointer by whole points for placement a hand cannot do.
    func nudgePointer(dx: CGFloat, dy: CGFloat) {
        let location = NSEvent.mouseLocation
        CGWarpMouseCursorPosition(CGPoint(x: location.x + dx, y: Self.primaryHeight - location.y + dy))
        refreshPointer(at: CGPoint(x: location.x + dx, y: location.y - dy))
    }

    func refreshPointer(at location: CGPoint = NSEvent.mouseLocation) {
        for view in views { view.pointerMoved(toGlobal: location) }
    }

    /// Topmost window at a Cocoa global point.
    func window(at location: CGPoint) -> SCWindow? {
        let flipped = CGPoint(x: location.x, y: Self.primaryHeight - location.y)
        return windows.first { $0.frame.contains(flipped) }
    }

    /// ScreenCaptureKit measures from the top of the primary display, Cocoa
    /// from its bottom.
    static func cocoaFrame(of window: SCWindow) -> CGRect {
        CGRect(
            x: window.frame.minX,
            y: primaryHeight - window.frame.maxY,
            width: window.frame.width,
            height: window.frame.height
        )
    }

    private static var primaryHeight: CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? NSScreen.main?.frame.height ?? 0
    }
}

private final class CaptureOverlayPanel: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(frame, display: false)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
}

/// One display of the overlay.
///
/// Everything is drawn with Core Animation layers. Redrawing a full Retina
/// display on each mouse move drops frames; moving layers does not. The view
/// hosts its own layer tree in bottom-left coordinates, and positions are
/// flipped to top-left only when a selection is reported.
@MainActor
private final class CaptureOverlayView: NSView {
    private let display: FrozenDisplay
    private weak var controller: CaptureOverlayController?

    private let dim = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let crosshair = CAShapeLayer()
    private let sizeLabel = OverlayLabel(size: 12)
    private let hint = OverlayLabel(size: 12.5)

    private var start: CGPoint?
    private var pointer: CGPoint?
    private var isMovingSelection = false
    private var isSquare = false
    private var hovered: SCWindow?
    private var tracking: NSTrackingArea?

    init(display: FrozenDisplay, controller: CaptureOverlayController) {
        self.display = display
        self.controller = controller
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        let root = CALayer()
        root.contents = display.image
        root.contentsGravity = .resize
        layer = root
        wantsLayer = true
        buildLayers(in: root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func buildLayers(in root: CALayer) {
        dim.frame = bounds
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.38)
        outline.frame = bounds
        outline.fillColor = nil
        outline.strokeColor = CGColor(gray: 1, alpha: 1)
        // A dark edge keeps the white line visible on white pages.
        outline.shadowColor = CGColor(gray: 0, alpha: 1)
        outline.shadowOpacity = 0.7
        outline.shadowRadius = 1.5
        outline.shadowOffset = .zero
        outline.lineWidth = 1.5
        crosshair.frame = bounds
        crosshair.strokeColor = CGColor(gray: 1, alpha: 0.65)
        crosshair.lineWidth = 1

        for layer in [dim, outline, crosshair] { root.addSublayer(layer) }
        for label in [sizeLabel, hint] { root.addSublayer(label) }
        hint.set((controller?.prompt ?? "") + "   ·   Space: windows   ·   C: copy color   ·   Esc: cancel")
        hint.position = CGPoint(x: bounds.midX, y: bounds.maxY - 58)
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func updateCursor() {
        (controller?.mode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
    }

    override func mouseMoved(with event: NSEvent) { controller?.refreshPointer() }

    func pointerMoved(toGlobal location: CGPoint) {
        if start != nil {
            // Arrow keys during a drag adjust the corner being dragged.
            pointer = clamped(local(location))
            return render()
        }
        let isInside = NSMouseInRect(location, display.frame, false)
        pointer = isInside ? local(location) : nil
        let picksWindows = controller?.mode == .window
        // Hover follows the pointer across displays, because a window can span two.
        hovered = picksWindows ? controller?.window(at: location) : nil
        if isInside {
            updateCursor()
            if window?.isKeyWindow == false {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
        }
        render()
    }

    private func local(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x - display.frame.minX, y: location.y - display.frame.minY)
    }

    override func mouseDown(with event: NSEvent) {
        let point = clamped(event.locationInWindow)
        pointer = point
        if controller?.mode == .window {
            pickWindow(at: point)
            return
        }
        start = point
        isSquare = event.modifierFlags.contains(.shift)
        render()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let previous = pointer else { return }
        let point = clamped(event.locationInWindow)
        if isMovingSelection {
            self.start = CGPoint(x: start.x + point.x - previous.x, y: start.y + point.y - previous.y)
        }
        pointer = point
        isSquare = event.modifierFlags.contains(.shift)
        render()
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        let rect = selection ?? .zero
        start = nil
        isMovingSelection = false
        if rect.width < 4, rect.height < 4 {
            pickWindow(at: clamped(event.locationInWindow))
        } else if rect.width >= 1, rect.height >= 1 {
            controller?.finish(.success(.area(region(for: rect), from: display)))
        } else {
            render()
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }

    /// Uses the click's own position. The pointer may already have moved on.
    private func pickWindow(at point: CGPoint) {
        let location = CGPoint(x: point.x + display.frame.minX, y: point.y + display.frame.minY)
        guard let window = controller?.window(at: location) else {
            NSSound.beep()
            render()
            return
        }
        controller?.finish(.success(.window(window)))
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    private var selection: CGRect? {
        guard let start, let pointer else { return nil }
        return ScreenshotGeometry.selectionRect(from: start, to: pointer, square: isSquare).intersection(bounds)
    }

    private func region(for rect: CGRect) -> RegionSelection {
        RegionSelection(
            displayID: display.id,
            displayPointSize: bounds.size,
            rectInDisplay: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        )
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: controller?.cancel()
        case 49 where start != nil: isMovingSelection = true
        case 49 where !event.isARepeat: controller?.toggleMode()
        case 123: controller?.nudgePointer(dx: -step, dy: 0)
        case 124: controller?.nudgePointer(dx: step, dy: 0)
        case 125: controller?.nudgePointer(dx: 0, dy: step)
        case 126: controller?.nudgePointer(dx: 0, dy: -step)
        case 8: if let color = pointerColor { controller?.finish(.success(.color(color.hex))) }
        case 36, 76: controller?.finish(.success(.area(region(for: bounds), from: display)))
        default: NSSound.beep()
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { isMovingSelection = false }
    }

    override func flagsChanged(with event: NSEvent) {
        guard start != nil else { return }
        isSquare = event.modifierFlags.contains(.shift)
        render()
    }

    // MARK: Rendering

    private var pointerPixel: CGPoint? {
        pointer.map {
            CGPoint(
                x: min(floor($0.x * display.scale), CGFloat(display.image.width - 1)),
                y: min(max(0, floor((bounds.height - $0.y) * display.scale)), CGFloat(display.image.height - 1))
            )
        }
    }

    private var pointerColor: PixelBuffer.RGB? {
        guard let pixel = pointerPixel,
              let crop = display.image.cropping(to: CGRect(origin: pixel, size: CGSize(width: 1, height: 1)))
        else { return nil }
        return PixelBuffer(image: crop)?.color(x: 0, y: 0)
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let hole = selection ?? hovered.map {
            CaptureOverlayController.cocoaFrame(of: $0).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        let shade = CGMutablePath()
        shade.addRect(bounds)
        if let hole { shade.addRect(hole.intersection(bounds)) }
        dim.path = shade
        outline.path = hole.map { CGPath(rect: $0.insetBy(dx: -0.75, dy: -0.75), transform: nil) }

        let isPicking = controller?.mode == .window
        let lines = CGMutablePath()
        if let pointer, start == nil, !isPicking {
            lines.move(to: CGPoint(x: 0, y: pointer.y))
            lines.addLine(to: CGPoint(x: bounds.width, y: pointer.y))
            lines.move(to: CGPoint(x: pointer.x, y: 0))
            lines.addLine(to: CGPoint(x: pointer.x, y: bounds.height))
        }
        crosshair.path = lines
        hint.isHidden = start != nil || pointer == nil

        sizeLabel.isHidden = hole == nil || pointer == nil
        if let hole {
            let size = "\(Int(hole.width.rounded())) × \(Int(hole.height.rounded()))"
            sizeLabel.set(hovered.map { "\($0.owningApplication?.applicationName ?? "Window")   \(size)" } ?? size)
            // Above the selection if the whole label fits, else inside it, else below.
            let fitsAbove = hole.maxY + 34 <= bounds.height
            let fitsInside = hole.height >= 36
            let y = fitsAbove ? hole.maxY + 18 : fitsInside ? hole.maxY - 18 : hole.minY - 18
            sizeLabel.place(near: CGPoint(x: hole.minX + sizeLabel.bounds.width / 2, y: y), in: bounds)
        }
    }
}

/// Text on a dark rounded background, sized to its content.
private final class OverlayLabel: CALayer {
    private let text = CATextLayer()
    private let font: NSFont

    init(size: CGFloat) {
        font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        super.init()
        backgroundColor = CGColor(gray: 0, alpha: 0.78)
        cornerRadius = 7
        text.font = font
        text.fontSize = size
        text.foregroundColor = CGColor(gray: 1, alpha: 1)
        text.contentsScale = 2
        addSublayer(text)
    }

    override init(layer: Any) {
        font = (layer as? OverlayLabel)?.font ?? .systemFont(ofSize: 12)
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func set(_ string: String) {
        let size = (string as NSString).size(withAttributes: [.font: font])
        text.string = string
        bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 18, height: ceil(size.height) + 9)
        text.frame = CGRect(x: 9, y: 4.5, width: ceil(size.width) + 2, height: ceil(size.height))
    }

    func place(near point: CGPoint, in area: CGRect) {
        let half = bounds.width / 2
        position = CGPoint(
            x: min(max(point.x, area.minX + half + 4), max(area.minX + half + 4, area.maxX - half - 4)),
            y: point.y
        )
    }
}
