import CoreGraphics
import Foundation

/// Timing and shapes for the keep awake mark: lightning when it turns on, an X
/// when it turns off. All times are seconds since the last switch.
public enum ElectricMotion {
    /// The strike when keep awake turns on.
    public static let strike = 1.1
    /// Both strokes of the X, including the shake.
    public static let cross = 0.5
    /// Lightning changes shape at this rate. Faster reads as noise.
    public static let shapesPerSecond = 14.0
    static let frame = 1.0 / 30

    /// When to draw next, or nil when nothing will move again. The mark sits on
    /// screen for hours, so it must not redraw once it is still.
    public static func nextFrame(after time: Double, isOn: Bool) -> Double? {
        let end = isOn ? strike : cross
        return time < end ? min(max(time, 0) + frame, end) : nil
    }

    /// A zigzag between two points. The same seed gives the same line. The corners
    /// alternate sides, because random ones look like a crack and not like lightning.
    public static func bolt(from start: CGPoint, to end: CGPoint, seed: UInt64, segments: Int = 3) -> [CGPoint] {
        var random = SeededRandom(seed: seed)
        let dx = end.x - start.x, dy = end.y - start.y
        let first: CGFloat = random.unit() < 0.5 ? 1 : -1
        return (0...max(segments, 1)).map { index in
            guard index > 0, index < segments else { return index == 0 ? start : end }
            let along = CGFloat(index) / CGFloat(segments)
            let side = index.isMultiple(of: 2) ? -first : first
            let offset = side * CGFloat(0.2 + random.unit() * 0.12)
            return CGPoint(x: start.x + dx * along - dy * offset, y: start.y + dy * along + dx * offset)
        }
    }
}

/// SplitMix64. The system generator cannot be seeded, and redrawing one frame
/// must not change its shape.
public struct SeededRandom {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }

    /// A value from 0 up to 1.
    public mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}
