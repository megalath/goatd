import CoreGraphics
import CoreText
import Foundation

/// Measures and draws annotation text.
///
/// Uses CoreText so the core library, its checks and the editor agree on the
/// size of a label. The editor's typing field uses the same font from here;
/// otherwise text would jump when editing ends.
public enum TextLayout {
    private static let fontLock = NSLock()
    private static var fontCache: [CGFloat: CTFont] = [:]
    private static var lineHeightCache: [CGFloat: CGFloat] = [:]

    public static func font(size: CGFloat) -> CTFont {
        fontLock.lock()
        if let cached = fontCache[size] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()
        let created = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        fontLock.lock()
        if fontCache.count >= 64 { fontCache.removeAll() }
        fontCache[size] = created
        fontLock.unlock()
        return created
    }

    public static func lineHeight(fontSize: CGFloat) -> CGFloat {
        fontLock.lock()
        if let cached = lineHeightCache[fontSize] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()
        let font = self.font(size: fontSize)
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        fontLock.lock()
        if lineHeightCache.count >= 64 { lineHeightCache.removeAll() }
        lineHeightCache[fontSize] = height
        fontLock.unlock()
        return height
    }

    /// The space the text takes. With a width, longer lines wrap to fit in it.
    public static func size(of text: String, fontSize: CGFloat, width limit: CGFloat? = nil) -> CGSize {
        let lines = rows(text, fontSize: fontSize, width: limit)
        let widest = ceil(lines.map { width(of: $0, fontSize: fontSize) }.max() ?? 0)
        // Spaces at the end of a line may hang over the edge.
        return CGSize(width: min(widest, limit ?? widest), height: lineHeight(fontSize: fontSize) * CGFloat(lines.count))
    }

    /// The narrowest space that keeps every word whole. A very long word, such as
    /// a web address, may still be split.
    public static func narrowestWidth(of text: String, fontSize: CGFloat) -> CGFloat {
        let widest = text.split(whereSeparator: \.isWhitespace).map { width(of: String($0), fontSize: fontSize) }.max() ?? 0
        return min(max(ceil(widest), fontSize), fontSize * 10)
    }

    /// How far the letters of each line reach.
    static func rowWidths(of text: String, fontSize: CGFloat, width limit: CGFloat?) -> [CGFloat] {
        rows(text, fontSize: fontSize, width: limit).map { min(width(of: $0, fontSize: fontSize), limit ?? .infinity) }
    }

    private static func width(of row: String, fontSize: CGFloat) -> CGFloat {
        CTLineGetTypographicBounds(line(row, fontSize: fontSize), nil, nil, nil)
    }

    /// Draws into a context whose y axis points down.
    static func draw(
        _ text: String, at origin: CGPoint, fontSize: CGFloat, width: CGFloat? = nil, color: CGColor, in context: CGContext
    ) {
        let height = lineHeight(fontSize: fontSize)
        let ascent = CTFontGetAscent(font(size: fontSize))
        for (index, row) in rows(text, fontSize: fontSize, width: width).enumerated() {
            let baseline = CGPoint(x: origin.x, y: origin.y + CGFloat(index) * height + ascent)
            context.saveGState()
            context.translateBy(x: baseline.x, y: baseline.y)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.setTextDrawingMode(.fill)
            context.setFillColor(color)
            context.textPosition = .zero
            CTLineDraw(line(String(row), fontSize: fontSize), context)
            context.restoreGState()
        }
    }

    /// The lines as they are drawn: the ones the user typed, wrapped to the width.
    static func rows(_ text: String, fontSize: CGFloat, width: CGFloat?) -> [String] {
        let typed = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let width else { return typed }
        return typed.flatMap { row -> [String] in
            let characters = row as NSString
            guard characters.length > 0 else { return [row] }
            let typesetter = CTTypesetterCreateWithAttributedString(attributed(row, fontSize: fontSize))
            var rows: [String] = [], start = 0
            while start < characters.length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
                rows.append(characters.substring(with: NSRange(location: start, length: min(count, characters.length - start))))
                start += count
            }
            return rows
        }
    }

    private static func line(_ text: String, fontSize: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, fontSize: fontSize))
    }

    private static func attributed(_ text: String, fontSize: CGFloat) -> CFAttributedString {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font(size: fontSize),
            kCTForegroundColorFromContextAttributeName: true,
        ]
        return CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    }
}

/// Hex color strings, the one color format used in preferences and documents.
public enum HexColor {
    public static func components(_ hex: String) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt32(digits, radix: 16) ?? 0xFF4B3E
        return (
            CGFloat((value >> 16) & 0xFF) / 255,
            CGFloat((value >> 8) & 0xFF) / 255,
            CGFloat(value & 0xFF) / 255
        )
    }

    public static func cgColor(_ hex: String, alpha: CGFloat = 1) -> CGColor {
        let c = components(hex)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: alpha)
    }

    /// Contrast ratio of two colors as WCAG defines it, from 1 to 21.
    static func contrast(_ first: String, _ second: String) -> CGFloat {
        func luminance(_ hex: String) -> CGFloat {
            func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            let c = components(hex)
            return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Black or white, whichever reads better on the color.
    public static func contrasting(_ hex: String) -> CGColor {
        let c = components(hex)
        let luminance = 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue
        return luminance > 0.62 ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }
}
