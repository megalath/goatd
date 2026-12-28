// Draws Resources/AppIcon.icns. Run by hand after changing the design:
//   swift scripts/make_icon.swift
// Kept as code so the icon can be adjusted without a design tool or source file.
import AppKit

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

/// A closed shape. Each curve is two control points and an end point.
func shape(from start: NSPoint, _ curves: [(NSPoint, NSPoint, NSPoint)]) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: start)
    for (first, second, end) in curves { path.curve(to: end, controlPoint1: first, controlPoint2: second) }
    path.close()
    return path
}

// The left half of the goat, on a 1024 grid with y pointing down. It is mirrored,
// and parts sit about 24 apart.
let horn = shape(from: point(500, 390), [
    (point(494, 280), point(424, 196), point(326, 200)),
    (point(236, 204), point(192, 290), point(222, 384)),
    (point(240, 326), point(276, 296), point(322, 300)),
    (point(378, 306), point(408, 346), point(414, 402)),
    (point(440, 392), point(470, 390), point(500, 390)),
])
let ear = shape(from: point(376, 462), [
    (point(318, 450), point(250, 484), point(214, 566)),
    (point(284, 574), point(356, 556), point(380, 516)),
])
// Runs 1 past the middle so the two halves leave no seam.
let face = shape(from: point(513, 414), [
    (point(460, 414), point(411, 424), point(404, 470)),
    (point(396, 524), point(434, 590), point(450, 640)),
    (point(464, 684), point(484, 700), point(513, 700)),
])

// The goat for 32 pixels and below, on an 18 grid. The gaps above would blur to
// gray there, so the horns join the head and the ears sit further out.
// The halves overlap so no seam shows. Same shape as
// `Sources/Goatd/UI/GoatMark.swift`: change both together.
let smallHead = shape(from: point(9.3, 6), [
    (point(8.7, 6), point(8.3, 6), point(8, 6)),
    (point(7.6, 3.2), point(6.2, 1), point(3.9, 1)),
    (point(1.7, 1), point(0.5, 3.2), point(1.3, 6)),
    (point(1.7, 4.4), point(2.7, 3.6), point(3.8, 3.7)),
    (point(5.2, 3.8), point(6, 5.4), point(6, 7.6)),
    (point(6, 9.6), point(6.7, 11.2), point(7.2, 12.8)),
    (point(7.5, 13.76), point(8.2, 14), point(9.3, 14)),
])
let smallEar = shape(from: point(5, 8), [
    (point(3.4, 7.6), point(1.7, 8.6), point(1, 11)),
    (point(2.8, 11.2), point(4.6, 10.8), point(5, 9.4)),
])

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ink = NSColor(srgbRed: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)

    // Turn the context into the 1024 grid with y pointing down.
    let grid = NSAffineTransform()
    grid.translateX(by: 0, yBy: CGFloat(pixels))
    grid.scaleX(by: CGFloat(pixels) / 1024, yBy: -CGFloat(pixels) / 1024)
    grid.concat()
    // Land the plate on whole pixels at the small sizes.
    let inset: CGFloat = pixels == 16 ? 64 : pixels == 32 ? 96 : 100
    let side = 1024 - inset * 2
    let radius = side * 0.2257
    ink.setFill()
    NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: side, height: side), xRadius: radius, yRadius: radius).fill()

    let small = pixels <= 32
    // The horns carry the weight, so the goat sits a little below center.
    let middle = small ? point(9, 7) : point(512, 436)
    let scale: CGFloat = pixels == 16 ? 42 : small ? 36 : 1
    let fit = NSAffineTransform()
    fit.translateX(by: 512, yBy: 512)
    fit.scale(by: scale)
    fit.translateX(by: -middle.x, yBy: -middle.y)
    fit.concat()

    NSColor.white.setFill()
    let left = small ? [smallHead, smallEar] : [horn, ear, face]
    left.forEach { $0.fill() }
    let mirror = NSAffineTransform()
    mirror.translateX(by: middle.x * 2, yBy: 0)
    mirror.scaleX(by: -1, yBy: 1)
    mirror.concat()
    left.forEach { $0.fill() }
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let convert = Process()
convert.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
convert.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try convert.run()
convert.waitUntilExit()
exit(convert.terminationStatus)
