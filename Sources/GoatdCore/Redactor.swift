import CoreGraphics
import CoreImage
import Foundation

/// Produces the replacement pixels for a hidden area.
///
/// The renderer calls this for pixelate, blur and erase; a cover is just a
/// filled box. The input is the picture under the mark, already flattened, so
/// the result never depends on what the area showed at another zoom level.
enum Redactor {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ style: Annotation.Redaction, to image: CGImage, strength: CGFloat) -> CGImage? {
        switch style {
        case .pixelate: pixelate(image, block: strength)
        case .blur: blur(image, radius: strength)
        case .erase: erase(image)
        case .cover: nil
        }
    }

    private static func pixelate(_ image: CGImage, block: CGFloat) -> CGImage? {
        let block = max(4, block)
        let columns = max(1, Int((CGFloat(image.width) / block).rounded(.up)))
        let rows = max(1, Int((CGFloat(image.height) / block).rounded(.up)))
        // Averaging down and enlarging without smoothing gives flat blocks.
        guard let small = redraw(image, width: columns, height: rows, quality: .high) else { return nil }
        return redraw(small, width: image.width, height: image.height, quality: .none)
    }

    private static func blur(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(max(3, radius * 0.6)))
            .cropped(to: input.extent)
        if let cg = context.createCGImage(output, from: input.extent) {
            return cg
        }
        return boxBlur(image, radius: radius)
    }

    /// Fast separable box blur fallback when CoreImage Metal/GPU rendering is
    /// unavailable (e.g. headless or restricted environments).
    private static func boxBlur(_ image: CGImage, radius: CGFloat) -> CGImage? {
        guard let source = PixelBuffer(image: image) else { return nil }
        let width = source.width, height = source.height
        let r = max(2, min(Int(radius.rounded()), max(width, height)))
        var temp = [UInt8](repeating: 0, count: width * height * 4)
        var dest = [UInt8](repeating: 0, count: width * height * 4)
        source.bytes.withUnsafeBufferPointer { src in
            temp.withUnsafeMutableBufferPointer { tmp in
                for y in 0..<height {
                    var sumR = 0, sumG = 0, sumB = 0, sumA = 0
                    let row = y * width * 4
                    for dx in -r...r {
                        let cx = min(max(dx, 0), width - 1)
                        let idx = row + cx * 4
                        sumR += Int(src[idx]); sumG += Int(src[idx + 1]); sumB += Int(src[idx + 2]); sumA += Int(src[idx + 3])
                    }
                    let count = r * 2 + 1
                    for x in 0..<width {
                        let out = row + x * 4
                        tmp[out] = UInt8(sumR / count)
                        tmp[out + 1] = UInt8(sumG / count)
                        tmp[out + 2] = UInt8(sumB / count)
                        tmp[out + 3] = UInt8(sumA / count)
                        let rem = row + max(0, x - r) * 4
                        let add = row + min(width - 1, x + r + 1) * 4
                        sumR += Int(src[add]) - Int(src[rem])
                        sumG += Int(src[add + 1]) - Int(src[rem + 1])
                        sumB += Int(src[add + 2]) - Int(src[rem + 2])
                        sumA += Int(src[add + 3]) - Int(src[rem + 3])
                    }
                }
            }
        }
        temp.withUnsafeBufferPointer { tmp in
            dest.withUnsafeMutableBufferPointer { dst in
                for x in 0..<width {
                    var sumR = 0, sumG = 0, sumB = 0, sumA = 0
                    for dy in -r...r {
                        let cy = min(max(dy, 0), height - 1)
                        let idx = (cy * width + x) * 4
                        sumR += Int(tmp[idx]); sumG += Int(tmp[idx + 1]); sumB += Int(tmp[idx + 2]); sumA += Int(tmp[idx + 3])
                    }
                    let count = r * 2 + 1
                    for y in 0..<height {
                        let out = (y * width + x) * 4
                        dst[out] = UInt8(sumR / count)
                        dst[out + 1] = UInt8(sumG / count)
                        dst[out + 2] = UInt8(sumB / count)
                        dst[out + 3] = UInt8(sumA / count)
                        let rem = (max(0, y - r) * width + x) * 4
                        let add = (min(height - 1, y + r + 1) * width + x) * 4
                        sumR += Int(tmp[add]) - Int(tmp[rem])
                        sumG += Int(tmp[add + 1]) - Int(tmp[rem + 1])
                        sumB += Int(tmp[add + 2]) - Int(tmp[rem + 2])
                        sumA += Int(tmp[add + 3]) - Int(tmp[rem + 3])
                    }
                }
            }
        }
        return dest.withUnsafeMutableBytes { raw in
            Bitmap.context(width: width, height: height, data: raw.baseAddress)?.makeImage()
        }
    }

    /// Fills the area from its own border. A plain background gives one flat
    /// color; a gradient or photo gives a blend of the four edges.
    private static func erase(_ image: CGImage) -> CGImage? {
        guard let source = PixelBuffer(image: image) else { return nil }
        let width = source.width, height = source.height
        let stride = width * 4
        return source.bytes.withUnsafeBufferPointer { src in
            let borderCount = (width + height) * 2
            var reds = [UInt8](), greens = [UInt8](), blues = [UInt8]()
            reds.reserveCapacity(borderCount)
            greens.reserveCapacity(borderCount)
            blues.reserveCapacity(borderCount)

            @inline(__always) func appendBorder(_ x: Int, _ y: Int) {
                let idx = y * stride + x * 4
                reds.append(src[idx]); greens.append(src[idx + 1]); blues.append(src[idx + 2])
            }
            for x in 0..<width { appendBorder(x, 0); appendBorder(x, height - 1) }
            for y in 0..<height { appendBorder(0, y); appendBorder(width - 1, y) }

            let middle = borderCount / 2
            let median = PixelBuffer.RGB(
                red: reds.sorted()[middle],
                green: greens.sorted()[middle],
                blue: blues.sorted()[middle]
            )
            var alikeCount = 0
            for i in 0..<borderCount {
                let diff = max(
                    abs(Int(reds[i]) - Int(median.red)),
                    abs(Int(greens[i]) - Int(median.green)),
                    abs(Int(blues[i]) - Int(median.blue))
                )
                if diff <= 10 { alikeCount += 1 }
            }
            let uniform = alikeCount * 10 >= borderCount * 6

            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            if uniform {
                bytes.withUnsafeMutableBufferPointer { dst in
                    for i in Swift.stride(from: 0, to: dst.count, by: 4) {
                        dst[i] = median.red
                        dst[i + 1] = median.green
                        dst[i + 2] = median.blue
                    }
                }
            } else {
                // Precompute 1/distance weights per x and y instead of per-pixel allocations.
                let wxLeft = (0..<width).map { 1.0 / Double($0 + 1) }
                let wxRight = (0..<width).map { 1.0 / Double(width - $0) }
                let wyTop = (0..<height).map { 1.0 / Double($0 + 1) }
                let wyBottom = (0..<height).map { 1.0 / Double(height - $0) }
                let bottomRow = (height - 1) * stride
                let rightCol = (width - 1) * 4

                bytes.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<height {
                        let rowOffset = y * stride
                        let leftIdx = rowOffset
                        let rightIdx = rowOffset + rightCol
                        let lR = Double(src[leftIdx]), lG = Double(src[leftIdx + 1]), lB = Double(src[leftIdx + 2])
                        let rR = Double(src[rightIdx]), rG = Double(src[rightIdx + 1]), rB = Double(src[rightIdx + 2])
                        let wt = wyTop[y], wb = wyBottom[y]
                        for x in 0..<width {
                            let topIdx = x * 4
                            let botIdx = bottomRow + topIdx
                            let wl = wxLeft[x], wr = wxRight[x]
                            let total = wl + wr + wt + wb
                            let out = rowOffset + topIdx
                            dst[out] = UInt8((lR * wl + rR * wr + Double(src[topIdx]) * wt + Double(src[botIdx]) * wb) / total)
                            dst[out + 1] = UInt8((lG * wl + rG * wr + Double(src[topIdx + 1]) * wt + Double(src[botIdx + 1]) * wb) / total)
                            dst[out + 2] = UInt8((lB * wl + rB * wr + Double(src[topIdx + 2]) * wt + Double(src[botIdx + 2]) * wb) / total)
                        }
                    }
                }
            }
            return bytes.withUnsafeMutableBytes { raw in
                Bitmap.context(width: width, height: height, data: raw.baseAddress)?.makeImage()
            }
        }
    }

    private static func redraw(_ image: CGImage, width: Int, height: Int, quality: CGInterpolationQuality) -> CGImage? {
        guard let context = Bitmap.context(width: width, height: height) else { return nil }
        context.interpolationQuality = quality
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Bitmap helpers with one fixed sRGB layout.
public enum Bitmap {
    public static func context(width: Int, height: Int, data: UnsafeMutableRawPointer? = nil) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        return CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: data == nil ? 0 : width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    public static func rotatedClockwise(_ image: CGImage) -> CGImage? {
        guard let context = context(width: image.height, height: image.width) else { return nil }
        context.translateBy(x: 0, y: CGFloat(image.width))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    public static func resized(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let context = context(width: Int(size.width.rounded()), height: Int(size.height.rounded())) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }
}
