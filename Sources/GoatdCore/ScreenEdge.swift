import CoreGraphics
import Foundation

/// The side of this Mac's screens where the other Mac is.
public enum ScreenEdge: String, Codable, CaseIterable, Sendable {
    case bottom, left, right, top

    public var opposite: ScreenEdge {
        switch self {
        case .bottom: .top
        case .top: .bottom
        case .left: .right
        case .right: .left
        }
    }

    /// Movement towards the other Mac. Negative means away from it.
    func outward(dx: CGFloat, dy: CGFloat) -> CGFloat {
        switch self {
        case .bottom: dy
        case .top: -dy
        case .left: -dx
        case .right: dx
        }
    }
}

/// How much of the edge leads to the other Mac. A laptop beside a wide monitor
/// covers only a part of it, and the rest can then keep the Dock.
public enum EdgeSpan: String, Codable, CaseIterable, Sendable {
    case whole, first, middle, last

    var range: ClosedRange<CGFloat> {
        switch self {
        case .whole: 0...1
        case .first: 0...(1 / 3)
        case .middle: (1 / 3)...(2 / 3)
        case .last: (2 / 3)...1
        }
    }
}

/// Where the pointer leaves and enters. Points use the global coordinates of
/// Quartz events: the origin is the top left of the main display and y goes down.
public struct ScreenLayout: Equatable, Sendable {
    /// The main display comes first.
    public var displays: [CGRect]

    public init(displays: [CGRect]) { self.displays = displays }

    public struct Exit: Equatable, Sendable {
        public var display: CGRect
        /// Position along the part of the edge that is in use, from 0 to 1.
        public var fraction: CGFloat
    }

    /// Nil unless `point` touches the edge, in the span, with no display beyond it.
    public func exit(at point: CGPoint, edge: ScreenEdge, span: EdgeSpan) -> Exit? {
        guard let display = displays.first(where: { $0.contains(point) }) ?? nearest(to: point) else { return nil }
        // The pointer stops a fraction of a point before the far edges.
        let distance: CGFloat = switch edge {
        case .bottom: display.maxY - point.y
        case .top: point.y - display.minY
        case .left: point.x - display.minX
        case .right: display.maxX - point.x
        }
        guard distance < 2, isOpen(point, on: display, edge: edge) else { return nil }
        let along = isHorizontal(edge) ? (point.x - display.minX) / display.width : (point.y - display.minY) / display.height
        let range = span.range
        guard range.contains(along) else { return nil }
        return Exit(display: display, fraction: (along - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    /// The point just inside the edge for a pointer that arrives there.
    public func entry(fraction: CGFloat, edge: ScreenEdge, span: EdgeSpan, preferring preferred: CGRect? = nil) -> CGPoint? {
        let candidates = (preferred.map { [$0] } ?? []).filter(displays.contains) + displays
        let points = candidates.map { ($0, point(on: $0, fraction: fraction, edge: edge, span: span)) }
        return (points.first { isOpen($0.1, on: $0.0, edge: edge) } ?? points.first)?.1
    }

    /// Moves like the real pointer: across displays that touch, never outside them.
    public func moved(_ point: CGPoint, dx: CGFloat, dy: CGFloat) -> CGPoint {
        let target = CGPoint(x: point.x + dx, y: point.y + dy)
        if displays.contains(where: { $0.contains(target) }) { return target }
        guard let display = displays.first(where: { $0.contains(point) }) ?? nearest(to: point) else { return point }
        return Self.clamp(target, to: display)
    }

    private func point(on display: CGRect, fraction: CGFloat, edge: ScreenEdge, span: EdgeSpan) -> CGPoint {
        let range = span.range
        let along = range.lowerBound + min(max(fraction, 0), 1) * (range.upperBound - range.lowerBound)
        // Inside the 2 points that count as touching, so arriving never sends it back.
        let inset: CGFloat = 4
        let raw = switch edge {
        case .bottom: CGPoint(x: display.minX + along * display.width, y: display.maxY - inset)
        case .top: CGPoint(x: display.minX + along * display.width, y: display.minY + inset)
        case .left: CGPoint(x: display.minX + inset, y: display.minY + along * display.height)
        case .right: CGPoint(x: display.maxX - inset, y: display.minY + along * display.height)
        }
        return Self.clamp(raw, to: display)
    }

    private func isOpen(_ point: CGPoint, on display: CGRect, edge: ScreenEdge) -> Bool {
        let beyond = switch edge {
        case .bottom: CGPoint(x: point.x, y: display.maxY + 2)
        case .top: CGPoint(x: point.x, y: display.minY - 2)
        case .left: CGPoint(x: display.minX - 2, y: point.y)
        case .right: CGPoint(x: display.maxX + 2, y: point.y)
        }
        return !displays.contains { $0.contains(beyond) }
    }

    private func isHorizontal(_ edge: ScreenEdge) -> Bool { edge == .bottom || edge == .top }

    private func nearest(to point: CGPoint) -> CGRect? {
        displays.min { Self.distance(point, $0) < Self.distance(point, $1) }
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let inside = clamp(point, to: rect)
        return hypot(point.x - inside.x, point.y - inside.y)
    }

    private static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1), y: min(max(point.y, rect.minY), rect.maxY - 1))
    }
}

/// Decides when a pointer at the edge really means to leave.
///
/// The Dock and the menu bar are at the same edges. A quick flick to them
/// overshoots, so touching the edge is not enough: the push must go on.
struct EdgePush {
    static let distance: CGFloat = 80
    static let duration: TimeInterval = 0.15
    static let pause: TimeInterval = 0.3

    private var startedAt: TimeInterval?
    private var lastAt: TimeInterval = 0
    private var total: CGFloat = 0

    mutating func reset() { self = EdgePush() }

    mutating func push(outward: CGFloat, at time: TimeInterval, needsForce: Bool) -> Bool {
        if outward < 0 || time - lastAt > Self.pause { reset() }
        guard outward > 0 else { return false }
        if !needsForce { return true }
        let start = startedAt ?? time
        startedAt = start
        lastAt = time
        total += outward
        return total >= Self.distance && time - start >= Self.duration
    }
}
