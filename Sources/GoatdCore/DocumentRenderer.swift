import CoreGraphics
import Foundation

/// Draws an editor document.
///
/// The editor canvas and the exported file both come from here, so what is
/// copied or saved cannot differ from what was on screen.
///
/// Marks are drawn in fixed passes instead of plain creation order: pictures,
/// hidden areas, highlighter, spotlight, then everything else. A blur added last
/// would otherwise smear the arrow pointing at it. The magnifier reads only the
/// first two passes, so it cannot reveal something that was hidden.
public final class DocumentRenderer {
    private struct RedactionKey: Hashable {
        var x, y, width, height: Int
        var style: Annotation.Redaction
        var strength: CGFloat
        var pictures: Int
    }

    /// Hidden areas are expensive to compute and rarely change between frames.
    private var redactions: [RedactionKey: CGImage] = [:]

    /// Whether each picture is mostly dark, by name. A name never gets new pixels.
    private var darkness: [String: Bool] = [:]

    private struct PageKey: Hashable {
        var name: String
        var edges: [CGRect]
        static func == (a: PageKey, b: PageKey) -> Bool { a.name == b.name && a.edges == b.edges }
        func hash(into hasher: inout Hasher) {
            hasher.combine(name)
            for edge in edges { for value in [edge.minX, edge.minY, edge.width, edge.height] { hasher.combine(value) } }
        }
    }

    /// The color each picture has along its edges; empty when it is not plain.
    private var pageColors: [PageKey: String] = [:]

    public init() {}

    /// The finished image, optionally limited to an area of it in base pixels.
    public func image(_ document: EditorDocument, images: [String: CGImage], area: CGRect? = nil) -> CGImage? {
        let extent = document.extent
        let area = area?.integral.intersection(extent) ?? extent
        guard area.width >= 1, area.height >= 1,
              let context = Bitmap.context(width: Int(area.width), height: Int(area.height))
        else { return nil }
        context.translateBy(x: 0, y: area.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        draw(document, images: images, area: area, in: context)
        return context.makeImage()
    }

    /// Draws into a context in output pixels whose y axis points down.
    /// `hidden` leaves out marks being edited in place, such as text in a field.
    public func draw(
        _ document: EditorDocument, images: [String: CGImage], hidden: Set<UUID> = [], in context: CGContext
    ) {
        draw(document, images: images, hidden: hidden, area: document.extent, in: context)
    }

    private func draw(
        _ document: EditorDocument, images: [String: CGImage], hidden: Set<UUID> = [], area: CGRect, in context: CGContext
    ) {
        // The part whose pixels may be read. Not `area`: a magnifier inside it
        // may show a detail that lies outside it.
        let content = document.pictureArea
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: area.size))
        context.translateBy(x: -area.minX, y: -area.minY)
        if document.hasPaper || document.extent != content {
            context.setFillColor(HexColor.cgColor(paper(for: document, images: images)))
            context.addRect(area)
            if abs(context.ctm.a) != 1, !document.hasPaper {
                // Zoomed, the edges of the picture fall between screen pixels, and
                // the fill would shine through as a pale line. Leave it out from
                // under the edges that are also the edge of the image.
                // Beside added space it stays, so no gap shows between the two.
                let left: CGFloat = content.minX == area.minX ? 1 : 0, top: CGFloat = content.minY == area.minY ? 1 : 0
                let right: CGFloat = content.maxX == area.maxX ? 1 : 0, bottom: CGFloat = content.maxY == area.maxY ? 1 : 0
                let outer = CGRect(
                    x: content.minX + 1 - left, y: content.minY + 1 - top,
                    width: max(0, content.width - 2 + left + right), height: max(0, content.height - 2 + top + bottom)
                )
                context.addRect(outer)
                context.addRect(CGRect(
                    x: outer.minX + left, y: outer.minY + top,
                    width: max(0, outer.width - left - right), height: max(0, outer.height - top - bottom)
                ))
            }
            context.fillPath(using: .evenOdd)
        }
        // Text being typed is in a field, but its arrow is still drawn here.
        let marks = document.annotations.compactMap { hidden.contains($0.id) ? $0.pointerArrow : $0 }
        drawPictures(document, marks: marks, images: images, content: content, in: context)
        for mark in marks where mark.kind == .highlighter {
            context.saveGState()
            if let area = document.cutArea(of: mark) { context.clip(to: area) }
            drawHighlighter(mark, in: context)
            context.restoreGState()
        }
        drawSpotlights(marks.filter { $0.kind == .spotlight }, canvas: content, scale: document.scale, in: context)
        for mark in marks {
            context.saveGState()
            defer { context.restoreGState() }
            if let area = document.cutArea(of: mark) { context.clip(to: area) }
            switch mark.kind {
            case .arrow: drawArrow(mark, in: context)
            case .line: drawLine(mark, in: context)
            case .rectangle, .oval: drawShape(mark, scale: document.scale, in: context)
            case .pen: drawPen(mark, in: context)
            case .text: drawText(mark, in: context)
            case .counter: drawCounter(mark, in: context)
            case .ruler: drawRuler(mark, scale: document.scale, in: context)
            case .magnifier: drawMagnifier(mark, document: document, marks: marks, images: images, content: content, in: context)
            case .highlighter, .spotlight, .redact, .image: break
            }
        }
    }

    // MARK: - Space around the pictures

    /// The color of the space added for marks beside the picture. It continues a
    /// plain page background, or else is white, or near black for a dark picture.
    /// A mark that would be hard to see there, such as white text, switches it to
    /// one that shows it.
    private func paper(for document: EditorDocument, images: [String: CGImage]) -> String {
        let base = document.baseCrop ?? CGRect(origin: .zero, size: document.baseSize)
        let colors = document.annotations.filter { mark in
            guard mark.kind != .image, let area = mark.footprint(scale: document.scale)?.area else { return false }
            return !base.contains(area) && (document.cutArea(of: mark).map(area.intersects) ?? true)
        }.map(\.color)
        let light = "#FFFFFF", dark = "#1C1C1E", middle = "#767676"
        let choices = [pageColor(of: document, images: images)].compactMap { $0 }
            + (isDark(document.baseName, images: images) ? [dark, light, middle] : [light, dark, middle])
        let ratios = choices.map { choice in colors.map { HexColor.contrast($0, choice) }.min() ?? 21 }
        let best = ratios.firstIndex { $0 >= 3 } ?? ratios.firstIndex(of: ratios.max() ?? 0) ?? 0
        return choices[best]
    }

    /// The color along the edges with space beside them, when it is one neutral
    /// color. Any other fill would show a seam there.
    private func pageColor(of document: EditorDocument, images: [String: CGImage]) -> String? {
        let base = CGRect(origin: .zero, size: document.baseSize)
        let kept = (document.baseCrop ?? base).intersection(base), extent = document.extent
        guard let image = images[document.baseName], kept.width >= 2, kept.height >= 2 else { return nil }
        var edges: [CGRect] = []
        if extent.minX < kept.minX { edges.append(CGRect(x: kept.minX, y: kept.minY, width: 2, height: kept.height)) }
        if extent.maxX > kept.maxX { edges.append(CGRect(x: kept.maxX - 2, y: kept.minY, width: 2, height: kept.height)) }
        if extent.minY < kept.minY { edges.append(CGRect(x: kept.minX, y: kept.minY, width: kept.width, height: 2)) }
        if extent.maxY > kept.maxY { edges.append(CGRect(x: kept.minX, y: kept.maxY - 2, width: kept.width, height: 2)) }
        let key = PageKey(name: document.baseName, edges: edges)
        if let known = pageColors[key] { return known.isEmpty ? nil : known }
        var counts: [Int: Int] = [:], sampleCount = 0
        for edge in edges {
            // Clear corners of a window capture have no color of their own.
            guard let strip = image.cropping(to: edge), let pixels = PixelBuffer(image: strip) else { continue }
            pixels.bytes.withUnsafeBufferPointer { bytes in
                for index in stride(from: 0, to: bytes.count, by: 4) where bytes[index + 3] == 255 {
                    let key = Int(bytes[index]) << 16 | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2])
                    counts[key, default: 0] += 1
                    sampleCount += 1
                }
            }
        }
        var result = ""
        if sampleCount > 0, let common = counts.max(by: { $0.value < $1.value })?.key {
            let color = PixelBuffer.RGB(red: UInt8(common >> 16), green: UInt8(common >> 8 & 0xFF), blue: UInt8(common & 0xFF))
            let isNeutral = Int(max(color.red, color.green, color.blue)) - Int(min(color.red, color.green, color.blue)) <= 12
            if isNeutral {
                var alike = 0
                for (key, count) in counts {
                    let other = PixelBuffer.RGB(red: UInt8(key >> 16), green: UInt8((key >> 8) & 0xFF), blue: UInt8(key & 0xFF))
                    if other.difference(to: color) <= 4 { alike += count }
                }
                if alike * 10 >= sampleCount * 9 { result = color.hex }
            }
        }
        if pageColors.count >= 48 { pageColors.removeAll() }
        pageColors[key] = result
        return result.isEmpty ? nil : result
    }

    private func isDark(_ name: String, images: [String: CGImage]) -> Bool {
        if let known = darkness[name] { return known }
        guard let image = images[name], let context = Bitmap.context(width: 16, height: 16) else { return false }
        // Window captures have clear corners, which would count as black.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        guard let pixels = context.makeImage().flatMap(PixelBuffer.init(image:)) else { return false }
        var total = 0.0
        for y in 0..<16 {
            for x in 0..<16 {
                guard let color = pixels.color(x: x, y: y) else { continue }
                total += 0.299 * Double(color.red) + 0.587 * Double(color.green) + 0.114 * Double(color.blue)
            }
        }
        let isDark = total / 256 < 90
        darkness[name] = isDark
        return isDark
    }

    // MARK: - Pictures and hidden areas

    private func drawPictures(
        _ document: EditorDocument, marks: [Annotation], images: [String: CGImage], content: CGRect, in context: CGContext
    ) {
        drawImages(document, marks: marks, images: images, in: context)
        for mark in marks where mark.kind == .redact {
            let area = mark.box.integral.intersection(content)
            guard area.width >= 1, area.height >= 1 else { continue }
            let replacement = mark.redaction == .cover
                ? nil : redaction(mark, area: area, document: document, marks: marks, images: images)
            if let replacement {
                context.saveGState()
                context.interpolationQuality = .none
                context.setBlendMode(.copy)
                draw(replacement, in: area, context: context)
                context.restoreGState()
            } else {
                // Also the fallback: a failed effect must still hide the area.
                context.setFillColor(HexColor.cgColor(mark.redaction == .cover ? mark.color : "#000000"))
                context.fill(area)
            }
        }
    }

    private func drawImages(_ document: EditorDocument, marks: [Annotation], images: [String: CGImage], in context: CGContext) {
        if let base = images[document.baseName] {
            context.saveGState()
            if let crop = document.baseCrop { context.clip(to: crop) }
            draw(base, in: CGRect(origin: .zero, size: document.baseSize), context: context)
            context.restoreGState()
        }
        for mark in marks where mark.kind == .image {
            guard let name = mark.imageName, let image = images[name] else { continue }
            context.saveGState()
            // Cropped pixels stay out when the image grows again.
            if let area = document.cutArea(of: mark) { context.clip(to: area) }
            draw(image, in: mark.box, context: context)
            context.restoreGState()
        }
    }

    private func redaction(
        _ mark: Annotation, area: CGRect, document: EditorDocument, marks: [Annotation], images: [String: CGImage]
    ) -> CGImage? {
        var hasher = Hasher()
        hasher.combine(document.baseName)
        hasher.combine(document.baseCrop.map { [$0.minX, $0.minY, $0.width, $0.height] })
        for picture in marks where picture.kind == .image {
            hasher.combine(picture.imageName)
            hasher.combine(picture.box.origin.x)
            hasher.combine(picture.box.origin.y)
            hasher.combine(picture.box.width)
            hasher.combine(document.cutArea(of: picture).map { [$0.minX, $0.minY, $0.width, $0.height] })
        }
        let key = RedactionKey(
            x: Int(area.minX), y: Int(area.minY), width: Int(area.width), height: Int(area.height),
            style: mark.redaction, strength: mark.strength, pictures: hasher.finalize()
        )
        if let cached = redactions[key] { return cached }
        guard let context = Bitmap.context(width: key.width, height: key.height) else { return nil }
        context.translateBy(x: 0, y: area.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -area.minX, y: -area.minY)
        drawImages(document, marks: marks, images: images, in: context)
        guard let below = context.makeImage(),
              let result = Redactor.apply(mark.redaction, to: below, strength: mark.strength)
        else { return nil }
        // Resizing an area creates one entry per step; keep that bounded.
        if redactions.count >= 48 { redactions.removeAll() }
        redactions[key] = result
        return result
    }

    /// CGImages draw upside down in a flipped context, so flip back locally.
    private func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: - Marks

    /// An even body with rounded ends, and a rounded head that ends exactly at
    /// the end point.
    private func drawArrow(_ mark: Annotation, in context: CGContext) {
        let length = zip(0..<24, 1...24).reduce(CGFloat(0)) {
            $0 + mark.curvePoint(CGFloat($1.0) / 24).distance(to: mark.curvePoint(CGFloat($1.1) / 24))
        }
        guard length > 1 else { return }
        // Short arrows shrink as a whole instead of becoming all head.
        let width = min(mark.width, length / (mark.doubleHeaded ? 10 : 5.5))
        let headLength = width * 3.8
        let headWidth = width * 3.6
        let cornerRadius = width * 0.35
        let steps = 64
        // Use a binary search on parameter `t` instead of allocating 101-element arrays
        // per arrow draw, and avoid 64-element allocations for the body polyline.
        let reach = headLength * 0.8
        let tipEnd = mark.points[1]
        let tipStart = mark.points[0]

        func findLastBeforeTip() -> CGFloat {
            // Sample 16 coarse steps from 1 down to 0, then refine with binary search.
            var high: CGFloat = 1
            var low: CGFloat = 0
            for i in stride(from: 16, through: 0, by: -1) {
                let t = CGFloat(i) / 16
                if mark.curvePoint(t).distance(to: tipEnd) >= reach {
                    low = t
                    high = min(1, CGFloat(i + 1) / 16)
                    break
                }
            }
            if low == 0, mark.curvePoint(0).distance(to: tipEnd) < reach { return 0 }
            for _ in 0..<8 {
                let mid = (low + high) / 2
                if mark.curvePoint(mid).distance(to: tipEnd) >= reach { low = mid } else { high = mid }
            }
            return low
        }

        func findFirstAfterStart() -> CGFloat {
            var low: CGFloat = 0
            var high: CGFloat = 1
            for i in 0...16 {
                let t = CGFloat(i) / 16
                if mark.curvePoint(t).distance(to: tipStart) >= reach {
                    high = t
                    low = max(0, CGFloat(i - 1) / 16)
                    break
                }
            }
            if high == 1, mark.curvePoint(1).distance(to: tipStart) < reach { return 1 }
            for _ in 0..<8 {
                let mid = (low + high) / 2
                if mark.curvePoint(mid).distance(to: tipStart) >= reach { high = mid } else { low = mid }
            }
            return high
        }

        let last = findLastBeforeTip()
        let first = mark.doubleHeaded ? findFirstAfterStart() : 0

        let color = HexColor.cgColor(mark.color)
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()

        func joint(tip: CGPoint, from tail: CGPoint) -> CGPoint {
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            return CGPoint(x: tip.x - cos(angle) * reach, y: tip.y - sin(angle) * reach)
        }

        if mark.doubleHeaded {
            context.move(to: joint(tip: tipStart, from: mark.curvePoint(first)))
            for step in 0...steps {
                context.addLine(to: mark.curvePoint(first + (last - first) * CGFloat(step) / CGFloat(steps)))
            }
        } else {
            context.move(to: mark.curvePoint(first))
            for step in 1...steps {
                context.addLine(to: mark.curvePoint(first + (last - first) * CGFloat(step) / CGFloat(steps)))
            }
        }
        context.addLine(to: joint(tip: tipEnd, from: mark.curvePoint(last)))
        context.strokePath()

        // The outline adds the corner radius on every side, so the triangle is
        // inset by that much and its corners come out round.
        context.setLineWidth(cornerRadius * 2)
        func head(tip: CGPoint, from tail: CGPoint) {
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            func corner(back: CGFloat, side: CGFloat) -> CGPoint {
                CGPoint(
                    x: tip.x - cos(angle) * back - sin(angle) * side,
                    y: tip.y - sin(angle) * back + cos(angle) * side
                )
            }
            context.beginPath()
            context.addLines(between: [
                corner(back: cornerRadius, side: 0),
                corner(back: headLength - cornerRadius, side: headWidth / 2 - cornerRadius),
                corner(back: headLength - cornerRadius, side: cornerRadius - headWidth / 2),
            ])
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
        head(tip: mark.points[1], from: mark.curvePoint(last))
        if mark.doubleHeaded { head(tip: mark.points[0], from: mark.curvePoint(first)) }
    }

    private func drawLine(_ mark: Annotation, in context: CGContext) {
        context.setStrokeColor(HexColor.cgColor(mark.color))
        context.setLineWidth(mark.width)
        context.setLineCap(.round)
        context.move(to: mark.points[0])
        if let control = mark.control {
            context.addQuadCurve(to: mark.points[1], control: control)
        } else {
            context.addLine(to: mark.points[1])
        }
        context.strokePath()
    }

    private func drawShape(_ mark: Annotation, scale: CGFloat, in context: CGContext) {
        let box = mark.box
        let radius = min(6 * scale, box.width / 2, box.height / 2)
        let path = mark.kind == .oval
            ? CGPath(ellipseIn: box, transform: nil)
            : CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if mark.fill != .none {
            context.addPath(path)
            context.setFillColor(HexColor.cgColor(mark.color, alpha: mark.fill == .solid ? 1 : 0.22))
            context.fillPath()
        }
        context.addPath(path)
        context.setStrokeColor(HexColor.cgColor(mark.color))
        context.setLineWidth(mark.width)
        context.strokePath()
    }

    private func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            path.addLine(to: points.last ?? first)
            return path
        }
        for index in 1..<(points.count - 1) {
            let middle = CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
            path.addQuadCurve(to: middle, control: points[index])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    private func drawPen(_ mark: Annotation, in context: CGContext) {
        context.addPath(smoothPath(mark.points))
        context.setStrokeColor(HexColor.cgColor(mark.color))
        context.setLineWidth(mark.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }

    /// Multiply darkens like ink, so highlighted text keeps its contrast.
    private func drawHighlighter(_ mark: Annotation, in context: CGContext) {
        context.saveGState()
        context.setBlendMode(.multiply)
        context.addPath(smoothPath(mark.points))
        context.setStrokeColor(HexColor.cgColor(mark.color, alpha: 0.55))
        context.setLineWidth(mark.width * 5)
        context.setLineCap(.butt)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    private func drawText(_ mark: Annotation, in context: CGContext) {
        if let arrow = mark.pointerArrow { drawArrow(arrow, in: context) }
        TextLayout.draw(
            mark.text, at: mark.points[0], fontSize: mark.fontSize, width: mark.wrapWidth, color: HexColor.cgColor(mark.color), in: context
        )
    }

    private func drawCounter(_ mark: Annotation, in context: CGContext) {
        let ring = mark.counterRadius * 0.12
        context.setFillColor(HexColor.contrasting(mark.color))
        context.fillEllipse(in: mark.bounds)
        context.setFillColor(HexColor.cgColor(mark.color))
        context.fillEllipse(in: mark.bounds.insetBy(dx: ring, dy: ring))
        let label = String(mark.number)
        let size = mark.counterRadius * (label.count > 2 ? 0.8 : label.count > 1 ? 1 : 1.2)
        let extent = TextLayout.size(of: label, fontSize: size)
        TextLayout.draw(
            label,
            at: CGPoint(x: mark.points[0].x - extent.width / 2, y: mark.points[0].y - extent.height / 2),
            fontSize: size, color: HexColor.contrasting(mark.color), in: context
        )
    }

    private func drawSpotlights(_ marks: [Annotation], canvas: CGRect, scale: CGFloat, in context: CGContext) {
        guard !marks.isEmpty else { return }
        context.saveGState()
        // Punching holes in a separate layer handles overlapping spotlights.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(CGColor(gray: 0, alpha: 0.58))
        context.fill(canvas)
        context.setBlendMode(.clear)
        for mark in marks {
            let radius = min(8 * scale, mark.box.width / 2, mark.box.height / 2)
            context.addPath(CGPath(roundedRect: mark.box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func drawMagnifier(
        _ mark: Annotation, document: EditorDocument, marks: [Annotation], images: [String: CGImage], content: CGRect, in context: CGContext
    ) {
        let source = mark.box, lens = mark.lens
        guard source.width >= 1, source.height >= 1 else { return }
        let stroke = max(2, mark.width * 0.6)
        context.setStrokeColor(HexColor.cgColor(mark.color))
        context.setLineWidth(stroke)
        if !lens.contains(source) {
            context.strokeEllipse(in: source)
            let angle = atan2(lens.midY - source.midY, lens.midX - source.midX)
            context.move(to: CGPoint(x: source.midX + cos(angle) * source.width / 2, y: source.midY + sin(angle) * source.height / 2))
            context.addLine(to: CGPoint(x: lens.midX - cos(angle) * lens.width / 2, y: lens.midY - sin(angle) * lens.height / 2))
            context.strokePath()
        }
        context.saveGState()
        context.addEllipse(in: lens)
        context.clip()
        context.translateBy(x: lens.midX, y: lens.midY)
        context.scaleBy(x: mark.zoom, y: mark.zoom)
        context.translateBy(x: -source.midX, y: -source.midY)
        // Hidden areas are only computed inside `content`, so read nothing else.
        context.clip(to: content)
        drawPictures(document, marks: marks, images: images, content: content, in: context)
        context.restoreGState()
        context.strokeEllipse(in: lens)
    }

    private func drawRuler(_ mark: Annotation, scale: CGFloat, in context: CGContext) {
        let start = mark.points[0], end = mark.points[1]
        let width = max(1, scale)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let cap = CGPoint(x: -sin(angle) * 5 * scale, y: cos(angle) * 5 * scale)
        context.setStrokeColor(HexColor.cgColor(mark.color))
        context.setLineWidth(width)
        context.setLineCap(.butt)
        for (from, to) in [
            (start, end),
            (CGPoint(x: start.x - cap.x, y: start.y - cap.y), CGPoint(x: start.x + cap.x, y: start.y + cap.y)),
            (CGPoint(x: end.x - cap.x, y: end.y - cap.y), CGPoint(x: end.x + cap.x, y: end.y + cap.y)),
        ] {
            context.move(to: from)
            context.addLine(to: to)
        }
        context.strokePath()

        let label = Self.rulerLabel(length: start.distance(to: end), scale: scale)
        let fontSize = 12 * scale
        let plate = mark.rulerPlate(scale: scale)
        context.setFillColor(HexColor.cgColor(mark.color))
        context.addPath(CGPath(roundedRect: plate, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil))
        context.fillPath()
        TextLayout.draw(
            label, at: CGPoint(x: plate.minX + 5 * scale, y: plate.minY), fontSize: fontSize,
            color: HexColor.contrasting(mark.color), in: context
        )
    }

    /// Points, because that is the unit designs and CSS use.
    public static func rulerLabel(length: CGFloat, scale: CGFloat) -> String {
        let points = length / max(scale, 0.1)
        return points == points.rounded() ? "\(Int(points)) pt" : String(format: "%.1f pt", points)
    }
}
