import AppKit
import SwiftUI

/// The goat from the app icon as a one-color symbol, for the menu bar and the logo
/// inside the app.
///
/// Drawn on an 18 point grid: the horns join the head and the ears sit a whole
/// pixel away, so the gaps stay clear on a non-Retina display. Same shape as the
/// small goat in `scripts/make_icon.swift`, which cannot import app code.
enum GoatMark {
    static let menuBarImage = image(side: 18)

    /// A template image, so its color comes from where it is shown. It is drawn at
    /// the size asked for, because scaling the 18 point one up would blur it.
    static func image(side: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            NSColor.black.setFill()
            let grid = NSAffineTransform()
            grid.scale(by: side / 18)
            // The goat is 13 tall. A whole step down centers it and keeps it sharp.
            grid.translateX(by: 0, yBy: 2)
            grid.concat()
            let left = [head, ear]
            left.forEach { $0.fill() }
            let mirror = NSAffineTransform()
            mirror.translateX(by: 18, yBy: 0)
            mirror.scaleX(by: -1, yBy: 1)
            mirror.concat()
            left.forEach { $0.fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Goatd"
        return image
    }

    /// A menu bar icon with a dot in the corner, for a waiting update. The gap around
    /// the dot keeps it readable, because the menu bar draws both in one color.
    static func withDot(_ icon: NSImage) -> NSImage {
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            icon.draw(in: NSRect(x: (side - icon.size.width) / 2, y: (side - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
            let dot = NSRect(x: 12, y: 0, width: 6, height: 6)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Goatd, update available"
        return image
    }

    private static var head: NSBezierPath {
        shape(from: (9.3, 6), [
            ((8.7, 6), (8.3, 6), (8, 6)),
            ((7.6, 3.2), (6.2, 1), (3.9, 1)),
            ((1.7, 1), (0.5, 3.2), (1.3, 6)),
            ((1.7, 4.4), (2.7, 3.6), (3.8, 3.7)),
            ((5.2, 3.8), (6, 5.4), (6, 7.6)),
            ((6, 9.6), (6.7, 11.2), (7.2, 12.8)),
            ((7.5, 13.76), (8.2, 14), (9.3, 14)),
        ])
    }

    private static var ear: NSBezierPath {
        shape(from: (5, 8), [
            ((3.4, 7.6), (1.7, 8.6), (1, 11)),
            ((2.8, 11.2), (4.6, 10.8), (5, 9.4)),
        ])
    }

    private typealias Point = (x: CGFloat, y: CGFloat)

    /// A closed shape. Each curve is two control points and an end point.
    private static func shape(from start: Point, _ curves: [(Point, Point, Point)]) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: start.x, y: start.y))
        for (first, second, end) in curves {
            path.curve(
                to: NSPoint(x: end.x, y: end.y),
                controlPoint1: NSPoint(x: first.x, y: first.y),
                controlPoint2: NSPoint(x: second.x, y: second.y)
            )
        }
        path.close()
        return path
    }
}

/// The app icon as a small tile, for places that show Goatd's own logo.
struct GoatLogo: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: GoatMark.image(side: size * 0.75))
            .renderingMode(.template)
            .foregroundStyle(GoatTheme.paper)
            .frame(width: size, height: size)
            .background(GoatTheme.ink, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}
