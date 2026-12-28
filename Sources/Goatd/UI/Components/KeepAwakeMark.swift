import GoatdCore
import SwiftUI

/// Shows whether the Mac is being kept awake. Lightning strikes when it turns on,
/// then the mark is still. A red X is drawn when it turns off.
struct KeepAwakeMark: View {
    let isOn: Bool
    /// When it was last switched. The strike and the X play from here.
    let since: Date
    var size: CGFloat = 28
    var ink = GoatTheme.ink
    var off = GoatTheme.off
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var clock = MotionClock()

    var body: some View {
        // Reduce Motion shows how each state looks at rest.
        let time = reduceMotion ? (isOn ? ElectricMotion.strike : ElectricMotion.cross) : clock.time(for: motion)
        Canvas { canvas, area in
            let center = CGPoint(x: area.width / 2, y: area.height / 2)
            if isOn {
                drawLightning(in: &canvas, center: center, time: time)
            } else {
                drawCross(in: &canvas, center: center, time: time)
            }
        }
        .frame(width: size, height: size)
        .task(id: reduceMotion ? nil : motion) {
            if !reduceMotion { await clock.run(motion) }
        }
        .id("\(isOn)\(since.timeIntervalSinceReferenceDate)")
        .accessibilityElement()
        .accessibilityLabel(isOn ? "Keep awake is on" : "Keep awake is off")
    }

    private var motion: MotionClock.Motion { .init(isOn: isOn, since: since) }

    private var line: CGFloat { max(1.2, size * 0.035) }

    private func drawLightning(in canvas: inout GraphicsContext, center: CGPoint, time: Double) {
        let radius = size * 0.38
        let shape = UInt64(time * ElectricMotion.shapesPerSecond)
        let striking = time < ElectricMotion.strike

        // Four bolts strike first, on the diagonals to stay clear of the tall glyph.
        // They are gone before the ring closes, because lines across it look like cracks.
        let glow = 1 - min(1, max(0, (time - 0.2) / 0.17))
        if glow > 0 {
            for index in 0..<4 {
                let angle = (Double(index) + 0.5) / 2 * .pi
                canvas.stroke(path(ElectricMotion.bolt(from: point(center, angle, size * 0.22), to: point(center, angle, size * 0.48), seed: shape &* 31 &+ UInt64(index))),
                              with: .color(ink.opacity(glow)), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .miter))
            }
        }

        let closed = min(1, max(0, (time - 0.35) / 0.4))
        if closed > 0 {
            canvas.stroke(
                Path { $0.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * closed), clockwise: false) },
                with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round)
            )
        }

        // The glyph lands slightly too big, then settles.
        let grown = min(1, time / 0.22)
        let settle = striking ? 1 + 0.22 * sin(min(1, time / 0.45) * .pi) : 1
        let symbol = canvas.resolve(Text(Image(systemName: "bolt.fill")).font(.system(size: size * 0.36 * (0.5 + 0.5 * grown) * settle, weight: .bold)).foregroundColor(ink))
        canvas.draw(symbol, at: center)
    }

    private func drawCross(in canvas: inout GraphicsContext, center: CGPoint, time: Double) {
        let left = 1 - min(1, time / ElectricMotion.cross)
        let shake = sin(time * 48) * left * size * 0.05
        let arm = size * 0.3
        let middle = CGPoint(x: center.x + shake, y: center.y)
        let style = StrokeStyle(lineWidth: max(2, size * 0.055), lineCap: .round)
        let strokes: [(start: Double, from: CGPoint, to: CGPoint)] = [
            (0, CGPoint(x: middle.x - arm, y: middle.y - arm), CGPoint(x: middle.x + arm, y: middle.y + arm)),
            (0.13, CGPoint(x: middle.x + arm, y: middle.y - arm), CGPoint(x: middle.x - arm, y: middle.y + arm)),
        ]
        for stroke in strokes {
            let drawn = min(1, (time - stroke.start) / 0.15)
            guard drawn > 0 else { continue }
            let end = CGPoint(x: stroke.from.x + (stroke.to.x - stroke.from.x) * drawn, y: stroke.from.y + (stroke.to.y - stroke.from.y) * drawn)
            canvas.stroke(path([stroke.from, end]), with: .color(off), style: style)
        }
    }

    private func point(_ center: CGPoint, _ angle: Double, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: center.x + CGFloat(cos(angle)) * distance, y: center.y + CGFloat(sin(angle)) * distance)
    }

    private func path(_ points: [CGPoint]) -> Path { Path { $0.addLines(points) } }
}

/// Redraws the mark while it moves, then stops.
///
/// Not a TimelineView: that kept the main window updating at the screen's rate
/// after its last date, about 7% CPU for as long as Goatd ran.
@MainActor
private final class MotionClock: ObservableObject {
    struct Motion: Equatable {
        let isOn: Bool
        let since: Date
    }

    @Published private var frame: (motion: Motion, time: Double)?

    func time(for motion: Motion) -> Double {
        if let frame, frame.motion == motion { return frame.time }
        return max(0, Date().timeIntervalSince(motion.since))
    }

    func run(_ motion: Motion) async {
        while !Task.isCancelled {
            let time = max(0, Date().timeIntervalSince(motion.since))
            frame = (motion, time)
            guard let next = ElectricMotion.nextFrame(after: time, isOn: motion.isOn) else { return }
            try? await Task.sleep(for: .seconds(next - time))
        }
    }
}
