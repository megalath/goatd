import CoreGraphics
import Foundation

/// Everything needed to rebuild an edited screenshot from its original pixels.
///
/// The editor changes this value and never the image, so undo is a copy of it
/// and a capture reopened from history is still fully editable. Images are named
/// here and held separately, which keeps those copies cheap.
public struct EditorDocument: Codable, Equatable, Sendable {
    public var baseName: String
    public var baseSize: CGSize
    /// The area the user chose to keep, in base pixels: the whole base picture
    /// until a crop. Pictures and marks outside it are not in here. `extent` adds
    /// them, so the image shrinks again by itself when they move or go away.
    public var canvas: CGRect
    /// What is left of the base picture after a crop. Nil means all of it. Kept
    /// apart from `canvas`, because a canvas that grows again for another picture
    /// must not bring back pixels the user cropped away.
    public private(set) var baseCrop: CGRect?
    public var annotations: [Annotation] = []
    /// Marks a crop cut through or removed, and the area each may still show in.
    /// They stay cut until they are moved; otherwise a crop would grow straight
    /// back to its old size.
    private var cuts: [UUID: CGRect] = [:]
    /// Empty parts of the canvas are filled, because it includes some of the
    /// space added around the picture.
    public var hasPaper = false
    /// Room kept around a mark that reaches past the pictures, in pixels.
    public private(set) var markMargin: CGFloat
    /// Pixels per point of the display the capture came from.
    public var scale: CGFloat

    public init(baseName: String, baseSize: CGSize, scale: CGFloat) {
        self.baseName = baseName
        self.baseSize = baseSize
        self.canvas = CGRect(origin: .zero, size: baseSize)
        self.scale = max(0.5, scale)
        self.markMargin = 24 * self.scale
    }

    /// The canvas and every picture, without the space added for other marks.
    public var pictureArea: CGRect {
        annotations.filter { $0.kind == .image && cuts[$0.id] == nil }.reduce(canvas) { $0.union($1.box) }.integral
    }

    /// The finished image, in base pixels. It reaches past the pictures only on
    /// the sides where a mark does, and then just far enough to show that mark.
    public var extent: CGRect {
        let pictures = pictureArea
        var left = pictures.minX, top = pictures.minY, right = pictures.maxX, bottom = pictures.maxY
        for mark in annotations where mark.kind != .image && cuts[mark.id] == nil {
            guard let (area, stroke) = mark.footprint(scale: scale), !area.isNull else { continue }
            let reach = area.insetBy(dx: -stroke - markMargin, dy: -stroke - markMargin)
            if area.minX < pictures.minX - 1 { left = min(left, reach.minX) }
            if area.minY < pictures.minY - 1 { top = min(top, reach.minY) }
            if area.maxX > pictures.maxX + 1 { right = max(right, reach.maxX) }
            if area.maxY > pictures.maxY + 1 { bottom = max(bottom, reach.maxY) }
        }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).integral
    }

    /// Size of the finished image in pixels.
    public var outputSize: CGSize { extent.size }

    /// The only area a cut mark is drawn in. Nil for every other mark.
    func cutArea(of mark: Annotation) -> CGRect? { cuts[mark.id] }

    /// False for a hidden area or spotlight beside the pictures. It would be a
    /// mark that nobody can see.
    public func isVisible(_ mark: Annotation) -> Bool {
        mark.footprint(scale: scale) != nil || mark.box.intersects(pictureArea)
    }

    public var imageNames: Set<String> { Set([baseName] + annotations.compactMap(\.imageName)) }

    public mutating func crop(to rect: CGRect) {
        let target = rect.integral.intersection(extent)
        guard target.width >= 1, target.height >= 1 else { return }
        if !pictureArea.contains(target) { hasPaper = true }
        canvas = target
        // An earlier cut stays, even when the new area reaches that mark again.
        // Zero instead of null when nothing is left: null cannot be saved.
        cuts = cuts.mapValues { $0.intersects(target) ? $0.intersection(target) : .zero }.merging(marks(outside: target).map { ($0, target) }) { old, _ in old }
        let base = CGRect(origin: .zero, size: baseSize)
        let left = (baseCrop ?? base).intersection(target)
        baseCrop = left == base ? nil : (left.isNull ? .zero : left)
    }

    private func marks(outside area: CGRect) -> Set<UUID> {
        let limit = area.insetBy(dx: -1, dy: -1)
        return Set(annotations.filter { mark in
            mark.footprint(scale: scale).map { !limit.contains($0.area) } ?? false
        }.map(\.id))
    }

    /// The canvas as it is without any crop. Canvases saved by earlier versions
    /// include pictures added beside the base.
    private var uncroppedCanvas: CGRect {
        let base = CGRect(origin: .zero, size: baseSize)
        return hasPaper ? base : canvas.union(base)
    }

    public var isCropped: Bool { baseCrop != nil || !cuts.isEmpty || canvas != uncroppedCanvas }

    public mutating func resetCrop() {
        baseCrop = nil
        cuts = [:]
        canvas = uncroppedCanvas
        // Added pictures can have space between them that was filled before.
        if !annotations.contains(where: { $0.kind == .image }) { hasPaper = false }
    }

    /// Puts a moved or resized mark in place of the one with the same id.
    public mutating func replace(_ mark: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == mark.id }), annotations[index] != mark else { return }
        annotations[index] = mark
        cuts[mark.id] = nil
    }

    /// Counters stay consecutive: a gap after deleting one would mislabel steps.
    public mutating func remove(_ ids: Set<UUID>) {
        annotations.removeAll { ids.contains($0.id) }
        for id in ids { cuts[id] = nil }
        let order = annotations.indices
            .filter { annotations[$0].kind == .counter }
            .sorted { annotations[$0].number < annotations[$1].number }
        guard let first = order.first else { return }
        var next = min(annotations[first].number, 1)
        for index in order {
            annotations[index].number = next
            next += 1
        }
    }

    public var nextCounter: Int { (annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1 }

    /// Quarter turn clockwise. Marks turn with the picture and stay editable;
    /// text and counters keep reading left to right. The caller supplies turned
    /// copies of the images under new names.
    public func rotatedClockwise(renaming names: [String: String]) -> EditorDocument {
        var copy = self
        let height = baseSize.height
        let turn: (CGPoint) -> CGPoint = { CGPoint(x: height - $0.y, y: $0.x) }
        copy.baseName = names[baseName] ?? baseName
        copy.baseSize = CGSize(width: baseSize.height, height: baseSize.width)
        copy.canvas = ScreenshotGeometry.standardizedRect(
            from: turn(canvas.origin), to: turn(CGPoint(x: canvas.maxX, y: canvas.maxY))
        )
        copy.baseCrop = baseCrop.map {
            ScreenshotGeometry.standardizedRect(from: turn($0.origin), to: turn(CGPoint(x: $0.maxX, y: $0.maxY)))
        }
        copy.cuts = cuts.mapValues { area in
            ScreenshotGeometry.standardizedRect(from: turn(area.origin), to: turn(CGPoint(x: area.maxX, y: area.maxY)))
        }
        copy.annotations = annotations.map { mark in
            var turned = mark.transformed(turn)
            turned.imageName = mark.imageName.map { names[$0] ?? $0 }
            if mark.kind == .text {
                let frame = mark.textFrame
                let center = turn(CGPoint(x: frame.midX, y: frame.midY))
                turned.points[0] = CGPoint(x: center.x - frame.width / 2, y: center.y - frame.height / 2)
            } else if mark.isBox {
                turned.setBox(turned.box)
            }
            return turned
        }
        return copy
    }

    /// Scales the picture and every mark together.
    public func resized(by factor: CGFloat, baseSize newBase: CGSize, renaming names: [String: String]) -> EditorDocument {
        var copy = self
        copy.baseName = names[baseName] ?? baseName
        copy.baseSize = newBase
        copy.markMargin = markMargin * factor
        copy.cuts = cuts.mapValues { $0.applying(CGAffineTransform(scaleX: factor, y: factor)).integral }
        copy.canvas = canvas.applying(CGAffineTransform(scaleX: factor, y: factor)).integral
        copy.baseCrop = baseCrop?.applying(CGAffineTransform(scaleX: factor, y: factor)).integral
        copy.annotations = annotations.map { mark in
            var scaled = mark.transformed { CGPoint(x: $0.x * factor, y: $0.y * factor) }
            scaled.width *= factor
            scaled.fontSize *= factor
            scaled.textWidth = mark.textWidth.map { $0 * factor }
            scaled.textLimit = mark.textLimit.map { $0 * factor }
            scaled.strength *= factor
            return scaled
        }
        return copy
    }
}

// Captures stay in history for months. Synthesized decoding throws when a field
// is missing even if it has a default, so adding one setting would make every
// older capture unreadable. These read whatever is there and default the rest.
extension EditorDocument {
    private enum EarlierKeys: CodingKey { case cut }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            baseName: try c.decode(String.self, forKey: .baseName),
            baseSize: try c.decode(CGSize.self, forKey: .baseSize),
            scale: try c.decode(CGFloat.self, forKey: .scale)
        )
        canvas = try c.decodeIfPresent(CGRect.self, forKey: .canvas) ?? canvas
        baseCrop = try c.decodeIfPresent(CGRect.self, forKey: .baseCrop)
        annotations = try c.decodeIfPresent([Annotation].self, forKey: .annotations) ?? []
        markMargin = try c.decodeIfPresent(CGFloat.self, forKey: .markMargin) ?? markMargin
        hasPaper = try c.decodeIfPresent(Bool.self, forKey: .hasPaper) ?? hasPaper
        // The first version with cut marks saved only their ids. Before that,
        // every mark was cut at the edge, and those captures keep their size.
        let ids = try decoder.container(keyedBy: EarlierKeys.self).decodeIfPresent(Set<UUID>.self, forKey: .cut)
        cuts = try c.decodeIfPresent([UUID: CGRect].self, forKey: .cuts)
            ?? Dictionary(uniqueKeysWithValues: (ids ?? marks(outside: canvas)).map { ($0, canvas) })
    }
}
