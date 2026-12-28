import AppKit
import Combine
import GoatdCore

/// The drawing surface of the editor.
///
/// An AppKit view, because precise dragging, cursors, magnification and in-place
/// text need events that SwiftUI gestures do not expose. It turns events into
/// session changes and draws the result with the same renderer as the export.
/// View coordinates are points at 100% zoom; the scroll view magnifies them.
/// The view is larger than the image: marks can go in the space around it.
@MainActor
final class EditorCanvas: NSView {
    private enum Drag {
        case none
        case drawing(Annotation)
        case moving([Annotation], from: CGPoint)
        /// Pressed text. A click edits it, a drag moves it.
        case text(UUID, from: CGPoint)
        case lens(Annotation, from: CGPoint)
        case handle(Int, Annotation, from: CGPoint, offset: CGPoint)
        case region(from: CGPoint)
        case regionHandle(Int, CGRect)
        case regionMove(CGRect, from: CGPoint)
    }

    /// Space kept free on every side of the image, in points on screen.
    static let room: CGFloat = 72

    private let session: EditorSession
    /// The area this view covers, in image pixels: the image and the space around it.
    private var stage: CGRect
    /// The canvas and picture the stage was laid out for.
    private var stagedCanvas: CGRect
    private var stagedBase: String
    private var drag = Drag.none
    private var hover: CGPoint?
    private var field: CanvasTextView?
    private var subscriptions: Set<AnyCancellable> = []
    var onEscape: () -> Void = {}

    init(session: EditorSession) {
        self.session = session
        stage = session.document.extent
        stagedCanvas = session.document.canvas
        stagedBase = session.document.baseName
        super.init(frame: CGRect(origin: .zero, size: Self.size(of: session.document)))
        registerForDraggedTypes([.fileURL, .png, .tiff])
        // objectWillChange fires before the change, so read on the next turn.
        // Not on RunLoop.main: it waits while a slider is held, so the picture
        // would only change once the mouse is released.
        session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.sync() }.store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func size(of document: EditorDocument) -> CGSize {
        CGSize(width: document.outputSize.width / document.scale, height: document.outputSize.height / document.scale)
    }

    private var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }
    /// Image pixels covered by one screen point at the current zoom.
    private var reach: CGFloat { session.scale / magnification }

    private func sync() {
        layoutStage()
        syncTextField()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Space around the image

    /// Keeps room to draw on every side without moving the picture on screen.
    ///
    /// An edit that still leaves enough room changes nothing. `fresh` starts over,
    /// for when the zoom or the window changed. During a drag the stage holds
    /// still, because the drag measures from it.
    func layoutStage(fresh: Bool = false) {
        guard case .none = drag, let clip = enclosingScrollView?.contentView else { return }
        let document = session.document, image = document.extent
        let least = Self.room * reach
        let isSamePicture = document.canvas == stagedCanvas && document.baseName == stagedBase
        // One pixel of slack, since zooming to fit leaves exactly the least room.
        let isLaidOut = !fresh && isSamePicture
        if isLaidOut, stage.insetBy(dx: least - 1, dy: least - 1).contains(image) { return }
        stagedCanvas = document.canvas
        stagedBase = document.baseName
        // Reach at least to the edges of the window, so all of it can be drawn on.
        var next = image.insetBy(
            dx: -max(least, (clip.bounds.width * session.scale - image.width) / 2).rounded(.down),
            dy: -max(least, (clip.bounds.height * session.scale - image.height) / 2).rounded(.down)
        )
        // Only add space here. Laying it out evenly again would shift the picture.
        if isLaidOut { next = stage.union(image.insetBy(dx: -least, dy: -least)).integral }
        guard next != stage else { return }
        let origin = CGPoint(
            x: clip.bounds.minX + (stage.minX - next.minX) / session.scale,
            y: clip.bounds.minY + (stage.minY - next.minY) / session.scale
        )
        stage = next
        setFrameSize(CGSize(width: next.width / session.scale, height: next.height / session.scale))
        show(origin)
        needsDisplay = true
    }

    /// Centers the image in the window. A tall one starts at its top instead.
    func centerImage(atTop: Bool = false) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let image = viewRect(session.document.extent)
        show(CGPoint(
            x: image.midX - clip.bounds.width / 2,
            y: atTop ? image.minY - Self.room / magnification : image.midY - clip.bounds.height / 2
        ))
    }

    private func show(_ origin: CGPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: - Coordinates

    private func imagePoint(_ event: NSEvent) -> CGPoint { imagePoint(convert(event.locationInWindow, from: nil)) }

    private func imagePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * session.scale + stage.minX, y: point.y * session.scale + stage.minY)
    }

    func viewPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - stage.minX) / session.scale, y: (point.y - stage.minY) / session.scale)
    }

    private func viewRect(_ rect: CGRect) -> CGRect {
        CGRect(origin: viewPoint(rect.origin), size: CGSize(width: rect.width / session.scale, height: rect.height / session.scale))
    }

    /// Keeps an area inside the image. Its edges catch on the edges of the
    /// picture, which are hard to hit exactly once there is space beside them.
    private func clampedToImage(_ point: CGPoint) -> CGPoint {
        let image = session.document.extent, picture = session.document.pictureArea
        var point = point
        if let x = [picture.minX, picture.maxX].first(where: { abs($0 - point.x) < 5 * reach }) { point.x = x }
        if let y = [picture.minY, picture.maxY].first(where: { abs($0 - point.y) < 5 * reach }) { point.y = y }
        return CGPoint(x: min(max(point.x, image.minX), image.maxX), y: min(max(point.y, image.minY), image.maxY))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: 1 / session.scale, y: 1 / session.scale)
        let image = session.document.extent
        context.translateBy(x: image.minX - stage.minX, y: image.minY - stage.minY)
        // Above 200% people are checking pixels, so do not smooth them.
        context.interpolationQuality = magnification >= 2 ? .none : .high
        session.draw(in: context)
        context.restoreGState()
        drawEdge(in: context)
        drawRegion(in: context)
        drawSelection(in: context)
        drawHover(in: context)
    }

    /// A hairline just outside the image. White space added to a white page would
    /// otherwise blend into the window. It is never part of the export.
    private func drawEdge(in context: CGContext) {
        let line = 1 / (magnification * (window?.backingScaleFactor ?? 2))
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        context.setStrokeColor(CGColor(gray: isDark ? 1 : 0, alpha: isDark ? 0.18 : 0.14))
        context.setLineWidth(line)
        context.stroke(viewRect(session.document.extent).insetBy(dx: -line / 2, dy: -line / 2))
    }

    private func drawRegion(in context: CGContext) {
        guard let region = session.region else { return }
        let rect = viewRect(region)
        context.saveGState()
        context.addRect(viewRect(session.document.extent))
        context.addRect(rect)
        context.setFillColor(CGColor(gray: 0, alpha: 0.42))
        context.fillPath(using: .evenOdd)
        context.setStrokeColor(.white)
        context.setLineWidth(1 / magnification)
        context.stroke(rect)
        context.restoreGState()
        drawHandles(Annotation.boxHandles(region), in: context)
        label("\(Int((region.width / session.scale).rounded())) × \(Int((region.height / session.scale).rounded()))",
              at: CGPoint(x: rect.minX, y: rect.minY - 24 / magnification))
    }

    private func drawSelection(in context: CGContext) {
        guard session.editingText == nil else { return }
        // Dots only, no outline: a box around the mark hides what is being marked.
        for mark in session.selected { drawHandles(selectionDots(mark), in: context) }
    }

    /// Where a selected mark shows dots. Freehand strokes have nothing to resize,
    /// so they show their two ends, once drawn. There is no other sign that they are selected.
    private func selectionDots(_ mark: Annotation) -> [CGPoint] {
        if mark.kind == .text {
            // A little away from the letters, so the dots do not cover small text.
            // The lines have some empty height of their own, so less is added there.
            var dots: [CGPoint] = Annotation.boxHandles(mark.textFrame.insetBy(dx: -8 * reach, dy: -4 * reach)).prefix(4) + [mark.handles[4]]
            if let arrow = mark.pointerArrow {
                // Just past the tip, which would otherwise be hidden under the dot.
                let start = arrow.points[0], tip = arrow.points[1], length = start.distance(to: tip)
                dots[4].x += (tip.x - start.x) / length * 10 * reach
                dots[4].y += (tip.y - start.y) / length * 10 * reach
            } else {
                dots[4].y += 22 * reach
            }
            return dots
        }
        guard mark.kind == .pen || mark.kind == .highlighter else { return mark.handles }
        if case .drawing = drag { return [] }
        return [mark.points.first, mark.points.last].compactMap { $0 }
    }

    private func drawHandles(_ points: [CGPoint], in context: CGContext) {
        let radius = 4.5 / magnification
        for point in points.map(viewPoint) {
            let dot = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(.white)
            context.fillEllipse(in: dot)
            context.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
            context.setLineWidth(1.5 / magnification)
            context.strokeEllipse(in: dot)
        }
    }

    /// Live readout for the ruler and the color picker.
    private func drawHover(in context: CGContext) {
        guard let hover, case .none = drag, session.document.extent.contains(hover) else { return }
        let spot = viewPoint(hover)
        let gap = 14 / magnification
        if session.tool == .picker, let color = session.color(at: hover) {
            let swatch = CGRect(x: spot.x + gap, y: spot.y + gap, width: 22 / magnification, height: 22 / magnification)
            context.setFillColor(HexColor.cgColor(color.hex))
            context.fill(swatch)
            context.setStrokeColor(.white)
            context.setLineWidth(1.5 / magnification)
            context.stroke(swatch)
            label(color.hex, at: CGPoint(x: swatch.maxX + 5 / magnification, y: swatch.minY))
        }
        if session.tool == .ruler, let spans = spans(at: hover) {
            context.setStrokeColor(HexColor.cgColor(session.style.color))
            context.setLineWidth(1 / magnification)
            for span in [spans.horizontal, spans.vertical] {
                context.move(to: viewPoint(span.0))
                context.addLine(to: viewPoint(span.1))
            }
            context.strokePath()
            let width = DocumentRenderer.rulerLabel(length: spans.horizontal.0.distance(to: spans.horizontal.1), scale: session.scale)
            let height = DocumentRenderer.rulerLabel(length: spans.vertical.0.distance(to: spans.vertical.1), scale: session.scale)
            label("↔ \(width)   ↕ \(height)", at: CGPoint(x: spot.x + gap, y: spot.y + gap))
        }
    }

    private func label(_ text: String, at origin: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5 / magnification, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let pad = 6 / magnification
        let visible = visibleRect
        var plate = CGRect(x: origin.x, y: origin.y, width: size.width + pad * 2, height: size.height + pad)
        plate.origin.x = max(visible.minX, min(plate.minX, visible.maxX - plate.width))
        plate.origin.y = max(visible.minY, min(plate.minY, visible.maxY - plate.height))
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: plate, xRadius: pad, yRadius: pad).fill()
        (text as NSString).draw(at: CGPoint(x: plate.minX + pad, y: plate.minY + pad / 2), withAttributes: attributes)
    }

    /// The even-colored stretch through a point, across and down.
    private func spans(at point: CGPoint) -> (horizontal: (CGPoint, CGPoint), vertical: (CGPoint, CGPoint))? {
        guard let (buffer, origin) = session.pixelBuffer() else { return nil }
        let x = Int(point.x - origin.x), y = Int(point.y - origin.y)
        guard let across = buffer.uniformSpan(x: x, y: y, vertical: false),
              let down = buffer.uniformSpan(x: x, y: y, vertical: true)
        else { return nil }
        let row = origin.y + CGFloat(y) + 0.5, column = origin.x + CGFloat(x) + 0.5
        return (
            (CGPoint(x: origin.x + CGFloat(across.lowerBound), y: row), CGPoint(x: origin.x + CGFloat(across.upperBound + 1), y: row)),
            (CGPoint(x: column, y: origin.y + CGFloat(down.lowerBound)), CGPoint(x: column, y: origin.y + CGFloat(down.upperBound + 1)))
        )
    }

    // MARK: - Mouse

    /// The canvas also takes the mouse over text being typed, so that text can
    /// be dragged without finishing it first.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let field, let hit, hit.isDescendant(of: field) else { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = imagePoint(event)
        if let id = session.editingText {
            if let field, field.frame.contains(convert(event.locationInWindow, from: nil)) {
                // The window gave the focus to the canvas. Typing must go on after a click.
                window?.makeFirstResponder(field)
                drag = .text(id, from: point)
                return
            }
            session.finishText()
            window?.makeFirstResponder(self)
            return
        }
        window?.makeFirstResponder(self)
        let tolerance = 6 * reach

        if let region = session.region {
            if let index = nearest(Annotation.boxHandles(region), to: point, within: tolerance * 1.5) {
                drag = .regionHandle(index, region)
                return
            }
            if region.contains(point) {
                drag = .regionMove(region, from: point)
                return
            }
            session.region = nil
        }

        // Handles of the selected mark work with every tool, so a mark can be
        // corrected right after it was drawn.
        if session.selection.count == 1, let mark = session.selected.first {
            // On the letters only a visible dot resizes, so small text can
            // be dragged from anywhere.
            let isOnText = mark.kind == .text && mark.textFrame.contains(point)
            if let tip = mark.pointerArrow?.points[1], tip.distance(to: point) <= tolerance {
                session.beginGesture()
                drag = .handle(4, mark, from: point, offset: CGPoint(x: tip.x - point.x, y: tip.y - point.y))
                return
            }
            let dots = mark.kind == .text ? selectionDots(mark) : mark.handles
            if let index = nearest(dots, to: point, within: isOnText ? 4.5 * reach : tolerance * 1.4) {
                session.beginGesture()
                // The dots of text are not exactly on its corners. Without this
                // the box would jump by that distance.
                let handle = mark.handles[index]
                drag = .handle(index, mark, from: point, offset: CGPoint(x: handle.x - dots[index].x, y: handle.y - dots[index].y))
                return
            }
        }

        let hit = session.document.annotations.last { $0.contains(point, tolerance: tolerance) }
        if event.clickCount == 2, let hit, hit.kind == .text {
            reopenText(hit, with: event)
            return
        }

        switch session.tool {
        case .select:
            beginSelect(hit, at: point, extending: event.modifierFlags.contains(.shift))
        case .crop:
            drag = .region(from: clampedToImage(point))
        case .picker:
            pickColor(at: point)
        case .text:
            if let hit, hit.kind == .text {
                session.selection = [hit.id]
                drag = .text(hit.id, from: point)
            } else {
                var mark = session.newMark(.text, with: .text, at: point)
                mark.points[0].y -= TextLayout.lineHeight(fontSize: mark.fontSize) / 2
                session.beginText(mark)
            }
        default:
            if let hit, session.selection.contains(hit.id) {
                beginMove(hit, at: point)
            } else if let kind = session.tool.kind {
                let mark = session.newMark(kind, with: session.tool, at: point)
                session.beginGesture()
                session.updateGesture { $0.annotations.append(mark) }
                session.selection = [mark.id]
                drag = .drawing(mark)
            }
        }
    }

    private func beginSelect(_ hit: Annotation?, at point: CGPoint, extending: Bool) {
        guard let hit else {
            if !extending { session.selection = [] }
            drag = .region(from: clampedToImage(point))
            return
        }
        if extending {
            session.selection.formSymmetricDifference([hit.id])
            return
        }
        if !session.selection.contains(hit.id) { session.selection = [hit.id] }
        beginMove(hit, at: point)
    }

    private func beginMove(_ hit: Annotation, at point: CGPoint) {
        session.beginGesture()
        drag = hit.kind == .magnifier && hit.lens.contains(point) ? .lens(hit, from: point) : .moving(session.selected, from: point)
    }

    private func nearest(_ handles: [CGPoint], to point: CGPoint, within distance: CGFloat) -> Int? {
        handles.indices
            .filter { handles[$0].distance(to: point) <= distance }
            .min { handles[$0].distance(to: point) < handles[$1].distance(to: point) }
    }

    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        let point = imagePoint(event)
        let constrained = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            break
        case .drawing(let mark):
            replace([Self.drawn(mark, to: point, constrained: constrained, current: session.document.annotations.last)])
        case .moving(let marks, let start):
            var delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            if constrained { if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 } }
            replace(marks.count == 1 ? [marks[0].movedKeepingPointer(by: delta)] : marks.map { $0.moved(by: delta) })
        case .text(let id, let start):
            guard point.distance(to: start) > 3 * reach,
                  let mark = session.document.annotations.first(where: { $0.id == id }), !mark.isDegenerate else { break }
            session.finishText()
            window?.makeFirstResponder(self)
            session.selection = [id]
            beginMove(mark, at: start)
            return mouseDragged(with: event)
        case .lens(let mark, let start):
            replace([mark.movingLens(by: CGPoint(x: point.x - start.x, y: point.y - start.y))])
        case .handle(let index, let mark, let start, let offset):
            if mark.kind == .text, index == 4 {
                // A click on the dot must not leave a tiny arrow. A new arrow goes to the mouse itself.
                let point = mark.pointerArrow == nil ? point : CGPoint(x: point.x + offset.x, y: point.y + offset.y)
                let isDrag = imagePoint(event).distance(to: start) > 3 * reach || session.document.annotations.first { $0.id == mark.id } != mark
                if isDrag { replace([mark.movingHandle(index, to: point, constrained: false)]) }
            } else {
                replace([mark.movingHandle(index, to: CGPoint(x: point.x + offset.x, y: point.y + offset.y), constrained: constrained)])
            }
        case .region(let start):
            session.region = ScreenshotGeometry.selectionRect(from: start, to: clampedToImage(point), square: constrained)
                .integral.intersection(session.document.extent)
        case .regionHandle(let index, let region):
            session.region = Annotation.movingBoxHandle(index, of: region, to: clampedToImage(point), square: constrained).integral
        case .regionMove(let region, let start):
            let image = session.document.extent
            let x = min(max(region.minX + point.x - start.x, image.minX), image.maxX - region.width)
            let y = min(max(region.minY + point.y - start.y, image.minY), image.maxY - region.height)
            session.region = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: region.size)
        }
        needsDisplay = true
    }

    private static func drawn(_ mark: Annotation, to point: CGPoint, constrained: Bool, current: Annotation?) -> Annotation {
        var mark = mark
        let start = mark.points[0]
        switch mark.kind {
        case .pen, .highlighter:
            if constrained {
                mark.points = [start, Annotation.snapped(point, from: start)]
            } else {
                mark.points = (current?.points ?? [start]) + [point]
            }
        case .arrow, .line, .ruler:
            mark.points[1] = constrained ? Annotation.snapped(point, from: start) : point
        case .counter, .text:
            mark.points[0] = point
        case .rectangle, .oval, .redact, .spotlight, .image, .magnifier:
            mark.setBox(ScreenshotGeometry.selectionRect(from: start, to: point, square: constrained || mark.kind == .magnifier))
        }
        return mark
    }

    private func replace(_ marks: [Annotation]) {
        session.updateGesture { document in
            for mark in marks { document.replace(mark) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        switch finished {
        case .none:
            break
        case .drawing:
            finishDrawing(at: imagePoint(event), vertical: event.modifierFlags.contains(.option))
        case .text(let id, _):
            if session.editingText == id {
                field?.click(event)
            } else if let mark = session.document.annotations.first(where: { $0.id == id }) {
                reopenText(mark, with: event)
            }
        case .moving, .lens, .handle:
            session.endGesture()
            session.tool = .select
        case .region, .regionHandle, .regionMove:
            if let region = session.region, region.width < 4 || region.height < 4 { session.region = nil }
        }
        needsDisplay = true
    }

    private func finishDrawing(at point: CGPoint, vertical: Bool) {
        guard let mark = session.document.annotations.last else { return session.endGesture() }
        guard mark.isDegenerate || !session.document.isVisible(mark) else {
            session.endGesture()
            session.tool = .select
            return
        }
        // A click with the ruler keeps the stretch shown under the pointer.
        if mark.kind == .ruler, let spans = spans(at: point) {
            let span = vertical ? spans.vertical : spans.horizontal
            var measured = mark
            measured.points = [span.0, span.1]
            replace([measured])
            session.endGesture()
            session.tool = .select
            return
        }
        session.selection = []
        session.endGesture(keep: false)
        // A plain click on an existing mark selects it with any tool. On an empty
        // spot nothing was done, so the tool stays.
        if let hit = session.document.annotations.last(where: { $0.contains(point, tolerance: 6 * reach) }) {
            session.tool = .select
            session.selection = [hit.id]
        }
    }

    private func pickColor(at point: CGPoint) {
        guard let color = session.color(at: point) else { return }
        session.setStyle("color", { $0.color = color.hex }, mark: { $0.color = color.hex })
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(color.hex, forType: .string)
        FloatingHUD.show("\(color.hex) copied", symbol: "eyedropper")
        session.tool = .select
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        guard session.tool == .ruler || session.tool == .picker else {
            if hover != nil { hover = nil; needsDisplay = true }
            return
        }
        hover = imagePoint(event)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
    }

    override func resetCursorRects() {
        let cursor: NSCursor = switch session.tool {
        case .select: .arrow
        case .text: .iBeam
        default: .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let scroll = enclosingScrollView else { return super.scrollWheel(with: event) }
        let factor = 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        scroll.setMagnification(scroll.magnification * max(0.5, min(2, factor)), centeredAt: convert(event.locationInWindow, from: nil))
        session.zoom = scroll.magnification
        layoutStage(fresh: true)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * session.scale
        switch event.keyCode {
        case 53:
            if case .none = drag {} else {
                drag = .none
                session.endGesture(keep: false)
                return
            }
            if session.region != nil { session.region = nil } else { onEscape() }
        case 36, 76:
            if session.region != nil { session.applyCrop() }
        case 51, 117: session.deleteSelection()
        case 123: session.nudgeSelection(dx: -step, dy: 0)
        case 124: session.nudgeSelection(dx: step, dy: 0)
        case 125: session.nudgeSelection(dx: 0, dy: step)
        case 126: session.nudgeSelection(dx: 0, dy: -step)
        default:
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let key = event.charactersIgnoringModifiers?.lowercased().first, handle(key)
            else { return super.keyDown(with: event) }
        }
    }

    private func handle(_ key: Character) -> Bool {
        switch key {
        case "[", "]":
            if (session.selected.first?.kind ?? session.tool.kind) == .text {
                session.setFontSize { min(max($0.rounded() + (key == "]" ? 2 : -2), 10), 96) }
                return true
            }
            let width = EditorStyle.width(for: session.selected.first?.kind ?? session.tool.kind)
            session.setStyle("width", { $0[keyPath: width] = Self.stepped($0[keyPath: width], up: key == "]") }) { [scale = session.scale] in
                $0.width = Self.stepped($0.width / scale, up: key == "]") * scale
            }
        case "1", "2":
            session.tool = .ruler
        default:
            guard let tool = EditorTool.allCases.first(where: { $0.key == key }) else { return false }
            if tool.kind == .redact, session.region != nil { hideRegion(with: tool) } else { session.tool = tool }
        }
        return true
    }

    private static func stepped(_ width: CGFloat, up: Bool) -> CGFloat { min(max(width.rounded() + (up ? 1 : -1), 1), 24) }

    /// Marking an area first and then pressing B, K or E hides it.
    private func hideRegion(with tool: EditorTool) {
        // The space around the picture has nothing to hide.
        guard let region = session.region?.intersection(session.document.pictureArea), region.width >= 1, region.height >= 1 else { return }
        var mark = session.newMark(.redact, with: tool, at: region.origin)
        mark.setBox(region)
        session.tool = .select
        session.edit { $0.annotations.append(mark) }
        session.selection = [mark.id]
    }

    // MARK: - Text field

    /// Puts the cursor where the user clicked. Selecting everything would put
    /// the highlight color behind the text, and the next key would replace it.
    private func reopenText(_ mark: Annotation, with event: NSEvent) {
        session.beginText(mark)
        syncTextField()
        field?.placeCaret(at: event.locationInWindow)
    }

    private func syncTextField() {
        guard let id = session.editingText, let mark = session.document.annotations.first(where: { $0.id == id }) else {
            if let field {
                self.field = nil
                let wasFocused = window?.firstResponder === field
                field.removeFromSuperview()
                if wasFocused { window?.makeFirstResponder(self) }
            }
            return
        }
        let created = field == nil
        let field = self.field ?? CanvasTextView(text: mark.text)
        if created {
            field.onChange = { [weak self] in self?.session.updateText($0) }
            field.onFinish = { [weak self] in self?.session.finishText() }
            addSubview(field)
            self.field = field
        }
        var shown = mark
        if shown.text.isEmpty { shown.text = " " }
        field.apply(mark, scale: session.scale, frame: viewRect(shown.textFrame))
        if created {
            window?.makeFirstResponder(field)
        }
    }

    // MARK: - Dropping images

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource is DragHandle ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let dropped = ImageFile.fromPasteboard(sender.draggingPasteboard) else { return false }
        let point = imagePoint(convert(sender.draggingLocation, from: nil))
        session.addImage(dropped.image, scale: dropped.scale, placement: .inside(point))
        return true
    }
}

/// The field shown while typing an annotation. It works in image pixels and is
/// scaled down as a whole. The system font has other letter widths at other
/// sizes, so a smaller font would wrap at different words than the final text.
private final class CanvasTextView: NSTextView {
    var onChange: (String) -> Void = { _ in }
    var onFinish: () -> Void = {}

    convenience init(text: String) {
        let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let layout = NSLayoutManager()
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        // The canvas sets the size.
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        drawsBackground = false
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        string = text
    }

    func apply(_ mark: Annotation, scale: CGFloat, frame: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = TextLayout.lineHeight(fontSize: mark.fontSize)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        let color = NSColor(cgColor: HexColor.cgColor(mark.color)) ?? .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: TextLayout.font(size: mark.fontSize) as NSFont, .foregroundColor: color, .paragraphStyle: paragraph,
        ]
        typingAttributes = attributes
        textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: (string as NSString).length))
        insertionPointColor = color
        textContainer?.size = CGSize(width: mark.wrapWidth ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // Room for the next character, so the text does not scroll while typing.
        self.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width + mark.fontSize / scale * 1.5, height: frame.height)
        setBoundsSize(CGSize(width: self.frame.width * scale, height: self.frame.height * scale))
    }

    /// The text view resizes itself with this after a layout. Only `apply` may.
    override func setConstrainedFrameSize(_ desiredSize: NSSize) {}

    func placeCaret(at windowPoint: CGPoint) {
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(windowPoint, from: nil)), length: 0))
    }

    /// The canvas takes the mouse, so the usual clicks in text are handled here.
    func click(_ event: NSEvent) {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let clicked = NSRange(location: index, length: 0)
        switch event.clickCount {
        case 2: setSelectedRange(selectionRange(forProposedRange: clicked, granularity: .selectByWord))
        case 3...: setSelectedRange(selectionRange(forProposedRange: clicked, granularity: .selectByParagraph))
        default: setSelectedRange(event.modifierFlags.contains(.shift) ? selectedRange().union(clicked) : clicked)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        onChange(string)
    }

    override func cancelOperation(_ sender: Any?) { onFinish() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || (event.keyCode == 36 && event.modifierFlags.contains(.command)) { return onFinish() }
        super.keyDown(with: event)
    }
}

/// Keeps an image smaller than the window centered.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let content = documentView?.frame else { return rect }
        if rect.width > content.width { rect.origin.x = (content.width - rect.width) / 2 }
        if rect.height > content.height { rect.origin.y = (content.height - rect.height) / 2 }
        return rect
    }
}
