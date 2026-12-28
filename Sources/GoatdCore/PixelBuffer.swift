import CoreGraphics
import Foundation

/// An RGBA8 copy of an image with a top-left origin.
///
/// Scrolling capture, the ruler and the color picker all need to read pixels.
/// CGImage gives no stable layout (byte order, row padding and color space vary
/// by source), so each of them would otherwise need its own decoding. Drawing
/// once into a known sRGB layout keeps the pixel code simple and testable.
public struct PixelBuffer: Sendable {
    public let width: Int
    public let height: Int
    public private(set) var bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4, "RGBA8 buffer size mismatch")
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var storage = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = storage.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.bytes = storage
    }

    public struct RGB: Equatable, Sendable {
        public var red: UInt8
        public var green: UInt8
        public var blue: UInt8

        public init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        public var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

        /// Largest channel difference. Cheaper than a perceptual distance and
        /// enough to tell a UI edge from antialiasing noise.
        public func difference(to other: RGB) -> Int {
            max(
                abs(Int(red) - Int(other.red)),
                abs(Int(green) - Int(other.green)),
                abs(Int(blue) - Int(other.blue))
            )
        }
    }

    public func color(x: Int, y: Int) -> RGB? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let index = (y * width + x) * 4
        return RGB(red: bytes[index], green: bytes[index + 1], blue: bytes[index + 2])
    }

    /// The span of similar pixels through a point, used by the ruler to measure
    /// a gap or element without the user having to find both edges by eye.
    /// Compares with the starting pixel, not the previous one, so a gradient
    /// ends the span instead of creeping across it.
    public func uniformSpan(x: Int, y: Int, vertical: Bool, tolerance: Int = 12) -> ClosedRange<Int>? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let stride = width * 4
        return bytes.withUnsafeBufferPointer { ptr in
            let originIndex = y * stride + x * 4
            let r0 = Int(ptr[originIndex])
            let g0 = Int(ptr[originIndex + 1])
            let b0 = Int(ptr[originIndex + 2])
            let step = vertical ? stride : 4
            let limit = vertical ? height : width
            let position = vertical ? y : x

            @inline(__always) func matches(_ index: Int) -> Bool {
                let offset = vertical ? index * stride + x * 4 : y * stride + index * 4
                let dr = abs(Int(ptr[offset]) - r0)
                if dr > tolerance { return false }
                let dg = abs(Int(ptr[offset + 1]) - g0)
                if dg > tolerance { return false }
                let db = abs(Int(ptr[offset + 2]) - b0)
                return db <= tolerance
            }
            _ = step
            var low = position
            while low > 0, matches(low - 1) { low -= 1 }
            var high = position
            while high < limit - 1, matches(high + 1) { high += 1 }
            return low...high
        }
    }
}
