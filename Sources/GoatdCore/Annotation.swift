import CoreGraphics
import Foundation

/// One editable mark on a screenshot.
///
/// The editor, the renderer and the capture history all share this value. It is
/// one flat struct instead of a type per tool: the inspector, undo and the saved
/// format then need a single code path, and an unused field costs nothing.
/// Coordinates are pixels of the original image, top-left origin, so marks stay
/// put when the canvas is cropped or extended.
public struct Annotation: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case arrow, line, rectangle, oval, pen, highlighter, text, counter
        case redact, spotlight, magnifier, ruler, image
    }

    public enum Fill: String, Codable, CaseIterable, Sendable { case none, tint, solid }
    public enum Redaction: String, Codable, CaseIterable, Sendable { case pixelate, blur, cover, erase }

    public var id = UUID()
    public var kind: Kind
    /// Lines: start and end. Boxes: two opposite corners. Pen: the path.
    /// Text: top-left. Counter: center. Magnifier: two corners of the source,
    /// then the center of the lens.
    public var points: [CGPoint]
    public var color: String
    public var width: CGFloat
    /// A point the line curves through. Nil is straight. New arrows are always
    /// straight with one head; `bend` and `doubleHeaded` only keep arrows in
    /// older captures as they were saved.
    public var bend: CGPoint?
    public var doubleHeaded = false
    public var fill = Fill.none
    public var text = ""
    public var fontSize: CGFloat = 32
    /// The width of the text box once the user has set it. Lines wrap inside it,
    /// and its height follows from the text.
    public var textWidth: CGFloat?
    /// Where lines wrap until then. The box itself stays as narrow as the text.
    /// Nil in older captures, whose text never wraps.
    public var textLimit: CGFloat?
    /// What the text points at. An arrow runs there from the edge of the text.
    public var pointer: CGPoint?
    public var redaction = Redaction.pixelate
    /// Pixelate block or blur radius, in pixels.
    public var strength: CGFloat = 24
    public var number = 1
    public var zoom: CGFloat = 2
    /// Key into the document's images, for pasted pictures.
    public var imageName: String?

    public init(kind: Kind, points: [CGPoint], color: String = "#E0452B", width: CGFloat = 8) {
        self.kind = kind
        self.points = points
        self.color = color
        self.width = width
    }

    // MARK: Shape

    public var isBox: Bool {
        switch kind {
        case .rectangle, .oval, .redact, .spotlight, .image: true
        default: false
        }
    }

    public var isLine: Bool { kind == .arrow || kind == .line || kind == .ruler }

    /// The rectangle spanned by the first two points.
    public var box: CGRect {
        guard points.count >= 2 else { return CGRect(origin: points.first ?? .zero, size: .zero) }
        return ScreenshotGeometry.standardizedRect(from: points[0], to: points[1])
    }

    public var lens: CGRect {
        let size = CGSize(width: box.width * zoom, height: box.height * zoom)
        let center = points.count > 2 ? points[2] : CGPoint(x: box.midX, y: box.midY)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    public var counterRadius: CGFloat { max(10, width * 3.4) }

    /// The bend is where the curve passes, not the Bézier control point,
    /// because that is what a person drags.
    var control: CGPoint? {
        guard let bend, points.count >= 2 else { return nil }
        return CGPoint(
            x: 2 * bend.x - (points[0].x + points[1].x) / 2,
            y: 2 * bend.y - (points[0].y + points[1].y) / 2
        )
    }

    func curvePoint(_ t: CGFloat) -> CGPoint {
        let start = points[0], end = points[1]
        let middle = control ?? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let u = 1 - t
        return CGPoint(
            x: u * u * start.x + 2 * u * t * middle.x + t * t * end.x,
            y: u * u * start.y + 2 * u * t * middle.y + t * t * end.y
        )
    }

    /// Everything the mark covers, used for selecting and redraws.
    public var bounds: CGRect {
        switch kind {
        case .text:
            return textFrame
        case .counter:
            let radius = counterRadius
            return CGRect(x: points[0].x - radius, y: points[0].y - radius, width: radius * 2, height: radius * 2)
        case .magnifier:
            return box.union(lens)
        case .arrow, .line, .ruler:
            return Self.hull((0...12).map { curvePoint(CGFloat($0) / 12) }).insetBy(dx: -width * 2, dy: -width * 2)
        case .pen:
            return Self.hull(points).insetBy(dx: -width / 2, dy: -width / 2)
        case .highlighter:
            return Self.hull(points).insetBy(dx: -width * 2.5, dy: -width * 2.5)
        case .rectangle, .oval, .redact, .spotlight, .image:
            return box
        }
    }

    /// The box the text must fit in.
    public var textFrame: CGRect {
        let letters = lettersFrame
        return CGRect(origin: letters.origin, size: CGSize(width: textWidth == nil ? letters.width : wrapWidth ?? 0, height: letters.height))
    }

    /// Where lines wrap. Never so narrow that words are cut into pieces.
    public var wrapWidth: CGFloat? {
        (textWidth ?? textLimit).map { max($0, TextLayout.narrowestWidth(of: text, fontSize: fontSize)) }
    }

    /// The part of the box that has letters in it.
    private var lettersFrame: CGRect {
        CGRect(origin: points[0], size: TextLayout.size(of: text, fontSize: fontSize, width: wrapWidth))
    }

    /// The arrow from the text to what it points at. It leaves the text on the
    /// side facing the target, so it never crosses the letters. Nil when the
    /// target is under the text or right next to it.
    public var pointerArrow: Annotation? {
        guard kind == .text, let pointer else { return nil }
        let frame = lettersFrame.insetBy(dx: -fontSize * 0.3, dy: -fontSize * 0.2)
        let dx = pointer.x - frame.midX, dy = pointer.y - frame.midY
        // How far along the way from the center to the target the edge is.
        let edge = min(
            dx == 0 ? .infinity : frame.width / 2 / abs(dx),
            dy == 0 ? .infinity : frame.height / 2 / abs(dy)
        )
        guard edge < 1 else { return nil }
        // Lines are not equally long. Start right beside the last letters on the
        // way, not at the empty end of a short line.
        let height = TextLayout.lineHeight(fontSize: fontSize)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let exits = TextLayout.rowWidths(of: text, fontSize: fontSize, width: wrapWidth).enumerated().compactMap { index, width -> CGFloat? in
            guard width > 0 else { return nil }
            let row = CGRect(x: points[0].x, y: points[0].y + CGFloat(index) * height, width: width, height: height)
            return Self.exit(from: row.insetBy(dx: -fontSize * 0.3, dy: -fontSize * 0.2), start: center, dx: dx, dy: dy)
        }
        let leave = exits.max() ?? edge
        let start = CGPoint(x: center.x + dx * leave, y: center.y + dy * leave)
        guard start.distance(to: pointer) >= fontSize * 0.5 else { return nil }
        var arrow = Annotation(kind: .arrow, points: [start, pointer], color: color, width: fontSize * 0.2)
        arrow.id = id
        return arrow
    }

    /// Where a ray leaves a rectangle, as a multiple of its direction. Nil when it misses.
    private static func exit(from rect: CGRect, start: CGPoint, dx: CGFloat, dy: CGFloat) -> CGFloat? {
        var enter: CGFloat = 0, leave = CGFloat.infinity
        for (from, step, low, high) in [(start.x, dx, rect.minX, rect.maxX), (start.y, dy, rect.minY, rect.maxY)] {
            if step == 0 {
                guard from >= low, from <= high else { return nil }
            } else {
                enter = max(enter, min((low - from) / step, (high - from) / step))
                leave = min(leave, max((low - from) / step, (high - from) / step))
            }
        }
        return enter <= leave ? leave : nil
    }

    /// What decides whether the finished image grows: the drawn area, and how far
    /// strokes reach past it. They are apart so that a frame drawn along the very
    /// edge of a picture counts as inside. Nil for effects on the picture itself,
    /// which have nothing to show beyond it.
    func footprint(scale: CGFloat) -> (area: CGRect, stroke: CGFloat)? {
        switch kind {
        case .redact, .spotlight:
            return nil
        case .arrow:
            var corners = (0...24).map { curvePoint(CGFloat($0) / 24) }
            // The head is much wider than the body and short arrows have a smaller one.
            let size = min(width, points[0].distance(to: points[1]) / 5)
            for (tip, tail) in [(points[1], curvePoint(0.9)), (points[0], curvePoint(0.1))].prefix(doubleHeaded ? 2 : 1) {
                let angle = atan2(tip.y - tail.y, tip.x - tail.x)
                for side in [-1.8, 1.8] as [CGFloat] {
                    corners.append(CGPoint(
                        x: tip.x - cos(angle) * size * 3.8 - sin(angle) * size * side,
                        y: tip.y - sin(angle) * size * 3.8 + cos(angle) * size * side
                    ))
                }
            }
            return (Self.hull(corners), width / 2)
        case .line:
            return (Self.hull((0...24).map { curvePoint(CGFloat($0) / 24) }), width / 2)
        case .ruler:
            return (Self.hull(points).union(rulerPlate(scale: scale)), 5 * scale)
        case .pen:
            return (Self.hull(points), width / 2)
        case .highlighter:
            return (Self.hull(points), width * 2.5)
        case .rectangle, .oval:
            return (box, width / 2)
        case .magnifier:
            return (lens, max(2, width * 0.6) / 2)
        case .text:
            guard let arrow = pointerArrow?.footprint(scale: scale) else { return (lettersFrame, 0) }
            return (lettersFrame.union(arrow.area), arrow.stroke)
        case .counter, .image:
            return (bounds, 0)
        }
    }

    /// Where a ruler's label goes: below a level line, right of an upright one.
    func rulerPlate(scale: CGFloat) -> CGRect {
        let start = points[0], end = points[1]
        let size = TextLayout.size(of: DocumentRenderer.rulerLabel(length: start.distance(to: end), scale: scale), fontSize: 12 * scale)
        let isVertical = abs(end.y - start.y) > abs(end.x - start.x)
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        return CGRect(
            x: isVertical ? middle.x + 9 * scale : middle.x - size.width / 2 - 5 * scale,
            y: isVertical ? middle.y - size.height / 2 : middle.y + 9 * scale,
            width: size.width + 10 * scale, height: size.height
        )
    }

    static func hull(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    // MARK: Editing

    /// Grab points, in a fixed order that `movingHandle` understands.
    public var handles: [CGPoint] {
        switch kind {
        case .line: [points[0], points[1], curvePoint(0.5)]
        case .arrow, .ruler: [points[0], points[1]]
        case .rectangle, .oval, .redact, .spotlight: Self.boxHandles(box)
        case .image, .magnifier: Array(Self.boxHandles(box).prefix(4))
        case .text:
            // The corners of the box, then what it points at. Without a target
            // that one waits below the box, ready to be dragged out.
            Self.boxHandles(textFrame).prefix(4) + [pointerArrow?.points[1] ?? CGPoint(x: textFrame.midX, y: textFrame.maxY)]
        case .counter: [CGPoint(x: bounds.maxX, y: points[0].y)]
        case .pen, .highlighter: []
        }
    }

    /// Corners first (clockwise from top left), then edge midpoints.
    public static func boxHandles(_ box: CGRect) -> [CGPoint] {
        [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
            CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.maxX, y: box.midY),
            CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.minX, y: box.midY),
        ]
    }

    public static func movingBoxHandle(_ index: Int, of box: CGRect, to point: CGPoint, square: Bool) -> CGRect {
        switch index {
        case 0...3:
            let anchor = boxHandles(box)[(index + 2) % 4]
            return ScreenshotGeometry.selectionRect(from: anchor, to: point, square: square)
        case 4: return ScreenshotGeometry.standardizedRect(from: point.with(x: box.minX), to: CGPoint(x: box.maxX, y: box.maxY))
        case 5: return ScreenshotGeometry.standardizedRect(from: box.origin, to: point.with(y: box.maxY))
        case 6: return ScreenshotGeometry.standardizedRect(from: box.origin, to: point.with(x: box.maxX))
        default: return ScreenshotGeometry.standardizedRect(from: point.with(y: box.minY), to: CGPoint(x: box.maxX, y: box.maxY))
        }
    }

    public func movingHandle(_ index: Int, to point: CGPoint, constrained: Bool) -> Annotation {
        var copy = self
        switch kind {
        case .arrow, .line, .ruler:
            if index == 2 {
                let middle = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
                // Snapping back to straight keeps a small slip from leaving a
                // barely visible curve.
                copy.bend = middle.distance(to: point) < width * 1.2 ? nil : point
            } else {
                let fixed = points[1 - index]
                let target = constrained ? Self.snapped(point, from: fixed) : point
                if let bend {
                    // Keep the curve's shape relative to its ends.
                    let shift = CGPoint(x: (target.x - points[index].x) / 2, y: (target.y - points[index].y) / 2)
                    copy.bend = CGPoint(x: bend.x + shift.x, y: bend.y + shift.y)
                }
                copy.points[index] = target
            }
        case .rectangle, .oval, .redact, .spotlight:
            copy.setBox(Self.movingBoxHandle(index, of: box, to: point, square: constrained))
        case .magnifier:
            copy.setBox(Self.movingBoxHandle(index, of: box, to: point, square: true))
        case .image:
            let anchor = Self.boxHandles(box)[(index + 2) % 4]
            let ratio = box.height / max(1, box.width)
            let width = max(8, abs(point.x - anchor.x))
            let corner = CGPoint(
                x: anchor.x + (point.x < anchor.x ? -width : width),
                y: anchor.y + (point.y < anchor.y ? -width : width) * ratio
            )
            copy.setBox(ScreenshotGeometry.standardizedRect(from: anchor, to: corner))
        case .text:
            guard index < 4 else {
                copy.pointer = point
                // Dragged back to the text, it is gone.
                if copy.pointerArrow == nil { copy.pointer = nil }
                break
            }
            // The opposite corner stays where it is.
            let frame = textFrame, isLeft = index == 0 || index == 3, isTop = index < 2
            copy.textWidth = max(
                isLeft ? frame.maxX - point.x : point.x - frame.minX, TextLayout.narrowestWidth(of: text, fontSize: fontSize)
            )
            let size = copy.textFrame.size
            copy.points[0] = CGPoint(
                x: isLeft ? frame.maxX - size.width : frame.minX, y: isTop ? frame.maxY - size.height : frame.minY
            )
        case .counter:
            copy.width = max(3, abs(point.x - points[0].x) / 3.4)
        case .pen, .highlighter:
            break
        }
        return copy
    }

    public mutating func setBox(_ rect: CGRect) {
        points[0] = rect.origin
        points[1] = CGPoint(x: rect.maxX, y: rect.maxY)
    }

    public func moved(by delta: CGPoint) -> Annotation {
        transformed { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
    }

    /// Moves text by itself. What it points at stays where it is.
    public func movedKeepingPointer(by delta: CGPoint) -> Annotation {
        var copy = moved(by: delta)
        copy.pointer = pointer
        return copy
    }

    /// Moves a magnifier's lens and leaves the magnified spot where it is.
    public func movingLens(by delta: CGPoint) -> Annotation {
        var copy = self
        let center = CGPoint(x: lens.midX + delta.x, y: lens.midY + delta.y)
        copy.points = Array(points.prefix(2)) + [center]
        return copy
    }

    public func transformed(_ transform: (CGPoint) -> CGPoint) -> Annotation {
        var copy = self
        copy.points = points.map(transform)
        copy.bend = bend.map(transform)
        copy.pointer = pointer.map(transform)
        return copy
    }

    /// Restricts a line to 45 degree steps.
    public static func snapped(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = point.x - origin.x, dy = point.y - origin.y
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = abs(dx * cos(angle) + dy * sin(angle))
        return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
    }

    /// Unfilled boxes react only on their border, so a click inside one still
    /// reaches what it frames.
    public func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let reach = tolerance + width / 2
        switch kind {
        case .arrow, .line, .ruler:
            return Self.distance(point, toPath: (0...24).map { curvePoint(CGFloat($0) / 24) }) <= reach
        case .pen:
            return Self.distance(point, toPath: points) <= reach
        case .highlighter:
            return Self.distance(point, toPath: points) <= tolerance + width * 2.5
        case .rectangle, .oval, .spotlight:
            let outer = box.insetBy(dx: -reach, dy: -reach)
            guard outer.contains(point) else { return false }
            if kind != .spotlight, fill != .none { return true }
            return !box.insetBy(dx: min(reach, box.width / 2), dy: min(reach, box.height / 2)).contains(point)
        case .redact, .image:
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .text:
            return textFrame.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
                || pointerArrow?.contains(point, tolerance: tolerance) == true
        case .counter:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .magnifier:
            return lens.contains(point) || box.contains(point)
        }
    }

    static func distance(_ point: CGPoint, toPath path: [CGPoint]) -> CGFloat {
        guard path.count > 1 else { return path.first.map { $0.distance(to: point) } ?? .infinity }
        return zip(path, path.dropFirst()).map { a, b -> CGFloat in
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / length, 0), 1)
            return point.distance(to: CGPoint(x: a.x + dx * t, y: a.y + dy * t))
        }.min() ?? .infinity
    }

    /// Too small to be deliberate. A click with a shape tool leaves nothing behind.
    public var isDegenerate: Bool {
        switch kind {
        case .arrow, .line, .ruler: points[0].distance(to: points[1]) < 6
        case .rectangle, .oval, .redact, .spotlight, .image, .magnifier: box.width < 5 || box.height < 5
        case .pen, .highlighter: points.isEmpty
        case .text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .counter: false
        }
    }
}

extension CGPoint {
    public func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
    func with(x: CGFloat? = nil, y: CGFloat? = nil) -> CGPoint { CGPoint(x: x ?? self.x, y: y ?? self.y) }
}

extension Annotation {
    /// Tolerates missing and retired fields, so captures in history survive new settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(Kind.self, forKey: .kind), points: try c.decode([CGPoint].self, forKey: .points))
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
        width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? width
        bend = try c.decodeIfPresent(CGPoint.self, forKey: .bend)
        doubleHeaded = try c.decodeIfPresent(Bool.self, forKey: .doubleHeaded) ?? doubleHeaded
        fill = try c.decodeIfPresent(Fill.self, forKey: .fill) ?? fill
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? text
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? fontSize
        textWidth = try c.decodeIfPresent(CGFloat.self, forKey: .textWidth)
        textLimit = try c.decodeIfPresent(CGFloat.self, forKey: .textLimit)
        pointer = try c.decodeIfPresent(CGPoint.self, forKey: .pointer)
        redaction = try c.decodeIfPresent(Redaction.self, forKey: .redaction) ?? redaction
        strength = try c.decodeIfPresent(CGFloat.self, forKey: .strength) ?? strength
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? number
        zoom = try c.decodeIfPresent(CGFloat.self, forKey: .zoom) ?? zoom
        imageName = try c.decodeIfPresent(String.self, forKey: .imageName)
    }
}
