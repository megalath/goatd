import CoreGraphics
import Foundation

/// Joins successive captures of one scrolling region into a single tall image.
///
/// Used by scrolling capture. The stitcher only looks at pixels: it is not told
/// how far the page moved, because neither a user's trackpad nor a synthetic
/// scroll event moves every app by a predictable amount.
///
/// Sticky headers and footers are why frames are not simply cropped and
/// stacked. Rows that stay identical in place are left out of the comparison,
/// and new rows are taken from above the sticky footer. The footer is added once,
/// from the last frame.
public struct ScrollStitcher {
    public enum Outcome: Equatable, Sendable {
        /// First frame, or the page moved by this many pixel rows.
        case appended(rows: Int)
        /// The page did not move.
        case unchanged
        /// No reliable overlap: scrolled too far, scrolled up, or the content
        /// changed. The frame is ignored, so scrolling back resumes the capture.
        case noOverlap
    }

    /// Row slices to draw top to bottom.
    public struct Slice: Equatable, Sendable {
        public var frame: Int
        public var rows: Range<Int>
    }

    public private(set) var slices: [Slice] = []
    public private(set) var width = 0
    public private(set) var frameHeight = 0

    private var last: RowSignatures?
    private var lastFrame = -1
    /// Document row at the top of the most recent accepted frame.
    private var offset = 0
    /// Document rows already covered by slices.
    private var covered = 0

    public init() {}

    /// Height of the image if the capture ended now.
    public var totalHeight: Int { last == nil ? 0 : offset + frameHeight }

    /// Adds a captured frame. `frame` is the caller's identifier, returned in slices.
    public mutating func add(_ buffer: PixelBuffer, frame: Int) -> Outcome {
        let current = RowSignatures(buffer)
        guard let previous = last else {
            width = buffer.width
            frameHeight = buffer.height
            last = current
            lastFrame = frame
            return .appended(rows: buffer.height)
        }
        guard buffer.width == width, buffer.height == frameHeight else { return .noOverlap }

        let header = previous.matchingRows(with: current, fromTop: true)
        if header == frameHeight { return .unchanged }
        let footer = previous.matchingRows(with: current, fromTop: false)

        guard let shift = previous.shift(to: current, header: header, footer: footer) else {
            return .noOverlap
        }
        append(from: lastFrame, upTo: offset + frameHeight - footer)
        offset += shift
        append(from: frame, upTo: offset + frameHeight - footer)
        last = current
        lastFrame = frame
        return .appended(rows: shift)
    }

    /// Adds the rest of the last frame, including any sticky footer.
    public mutating func finish() -> [Slice] {
        append(from: lastFrame, upTo: offset + frameHeight)
        return slices
    }

    /// Frames that are still needed. Everything else can be released, which
    /// keeps a long capture from holding hundreds of full frames in memory.
    public var liveFrames: Set<Int> {
        var frames = Set(slices.map(\.frame))
        if lastFrame >= 0 { frames.insert(lastFrame) }
        return frames
    }

    private mutating func append(from frame: Int, upTo end: Int) {
        guard end > covered else { return }
        slices.append(Slice(frame: frame, rows: (covered - offset)..<(end - offset)))
        covered = end
    }
}

/// Average brightness of a few columns per row. Comparing 48 numbers per row
/// instead of thousands of pixels makes a full shift search fast enough to run
/// between frames, and averaging absorbs subpixel text differences.
private struct RowSignatures {
    static let columns = 48
    let height: Int
    private let values: [Float]
    /// Rows with visible detail. Blank rows match everywhere, so only detailed
    /// rows can prove how far the page moved.
    private let detailed: [Bool]

    init(_ buffer: PixelBuffer) {
        height = buffer.height
        let columns = Self.columns
        // The right edge holds the scroll bar, which moves the opposite way.
        let usable = max(1, buffer.width - max(16, buffer.width / 50))
        var values = [Float](repeating: 0, count: buffer.height * columns)
        var detailed = [Bool](repeating: false, count: buffer.height)
        let width = buffer.width
        let stride = width * 4
        // Precompute column bounds once instead of recomputing per row.
        var colBounds = [(startByte: Int, endByte: Int, invWeight: Float)]()
        colBounds.reserveCapacity(columns)
        for column in 0..<columns {
            let start = column * usable / columns
            let end = min(width, max(start + 1, (column + 1) * usable / columns))
            colBounds.append((start * 4, end * 4, 1.0 / Float(10 * max(1, end - start))))
        }

        buffer.bytes.withUnsafeBufferPointer { bytes in
            values.withUnsafeMutableBufferPointer { valPtr in
                for y in 0..<buffer.height {
                    var low = Float.greatestFiniteMagnitude
                    var high = -Float.greatestFiniteMagnitude
                    let rowByte = y * stride
                    let valRow = y * columns
                    for column in 0..<columns {
                        let bound = colBounds[column]
                        var sum = 0
                        var idx = rowByte + bound.startByte
                        let endIdx = rowByte + bound.endByte
                        while idx < endIdx {
                            sum += Int(bytes[idx]) &* 3 &+ Int(bytes[idx + 1]) &* 6 &+ Int(bytes[idx + 2])
                            idx &+= 4
                        }
                        let value = Float(sum) * bound.invWeight
                        valPtr[valRow + column] = value
                        if value < low { low = value }
                        if value > high { high = value }
                    }
                    detailed[y] = high - low > 6
                }
            }
        }
        self.values = values
        self.detailed = detailed
    }

    private func difference(row: Int, to other: RowSignatures, row otherRow: Int) -> Float {
        let columns = Self.columns
        return values.withUnsafeBufferPointer { lhs in
            other.values.withUnsafeBufferPointer { rhs in
                var total: Float = 0
                let a = row * columns
                let b = otherRow * columns
                for index in 0..<columns { total += abs(lhs[a + index] - rhs[b + index]) }
                return total * (1.0 / Float(columns))
            }
        }
    }

    /// Rows identical at the same position, counted in from one edge.
    func matchingRows(with other: RowSignatures, fromTop: Bool) -> Int {
        var count = 0
        while count < height {
            let row = fromTop ? count : height - 1 - count
            guard difference(row: row, to: other, row: row) < 0.6 else { break }
            count += 1
        }
        return count
    }

    /// How many rows the content moved up between the two frames.
    func shift(to other: RowSignatures, header: Int, footer: Int) -> Int? {
        let top = header
        let bottom = height - footer
        let content = bottom - top
        guard content >= 24 else { return nil }
        let minimumOverlap = max(16, content / 10)
        let columns = Self.columns
        let invColumns = 1.0 / Float(columns)

        return values.withUnsafeBufferPointer { lhs in
            other.values.withUnsafeBufferPointer { rhs in
                var best: (shift: Int, score: Float)?
                for shift in 1...(content - minimumOverlap) {
                    let overlap = content - shift
                    let stride = max(1, overlap / 160)
                    var total: Float = 0
                    var samples = 0
                    var informative = 0
                    var row = top
                    let limit = bottom - shift
                    let earlyLimit = best.map { max($0.score * 4, 12) * Float(columns) } ?? Float.greatestFiniteMagnitude
                    while row < limit {
                        let a = (row + shift) * columns
                        let b = row * columns
                        var rowDiff: Float = 0
                        for index in 0..<columns { rowDiff += abs(lhs[a + index] - rhs[b + index]) }
                        total += rowDiff
                        if other.detailed[row] { informative += 1 }
                        samples += 1
                        row += stride
                        if samples >= 24, total > earlyLimit * Float(samples) { break }
                    }
                    guard samples > 0, informative >= 4 else { continue }
                    let score = (total * invColumns) / Float(samples)
                    if best == nil || score < best!.score { best = (shift, score) }
                }
                guard let best, best.score < 3 else { return nil }
                return best.shift
            }
        }
    }
}
