import CoreGraphics
import Foundation
import GoatdCore

/// Tools in the editor, with the single-key shortcuts Shottr users know.
enum EditorTool: String, CaseIterable, Identifiable, Codable {
    case select, crop
    case arrow, line, rectangle, oval, pen, highlighter, text, counter
    case blur, block, erase, spotlight, magnifier
    case ruler, picker

    var id: String { rawValue }

    /// Toolbar groups, in order.
    static let groups: [[EditorTool]] = [
        [.select, .crop],
        [.arrow, .line, .rectangle, .oval, .pen, .highlighter, .text, .counter],
        [.blur, .block, .erase, .spotlight, .magnifier],
        [.ruler, .picker],
    ]

    var title: String {
        switch self {
        case .select: "Select"
        case .crop: "Crop"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .oval: "Oval"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .counter: "Counter"
        case .blur: "Blur"
        case .block: "Block"
        case .erase: "Erase"
        case .spotlight: "Spotlight"
        case .magnifier: "Magnifier"
        case .ruler: "Ruler"
        case .picker: "Pick color"
        }
    }

    /// What the tool is for, for the label on hover.
    var explanation: String {
        switch self {
        case .select: "Move or change marks"
        case .crop: "Keep only part of the image"
        case .arrow: "Point at something"
        case .line: "Draw a straight line"
        case .rectangle: "Draw a box around something"
        case .oval: "Draw a circle or oval"
        case .pen: "Draw freehand"
        case .highlighter: "Mark text with a see-through color"
        case .text: "Type on the image"
        case .counter: "Number things in order: 1, 2, 3"
        case .blur: "Make something private unreadable"
        case .block: "Cover something with a solid color"
        case .erase: "Remove something and fill in the background"
        case .spotlight: "Dim everything except one area"
        case .magnifier: "Show a detail enlarged"
        case .ruler: "Measure a width or height"
        case .picker: "Copy the color of a pixel"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .oval: "oval"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .blur: "drop"
        case .block: "rectangle.fill"
        case .erase: "eraser"
        case .spotlight: "sun.max"
        case .magnifier: "plus.magnifyingglass"
        case .ruler: "ruler"
        case .picker: "eyedropper"
        }
    }

    var key: Character {
        switch self {
        case .select: "v"
        case .crop: "x"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .oval: "o"
        case .pen: "d"
        case .highlighter: "h"
        case .text: "t"
        case .counter: "c"
        case .blur: "b"
        case .block: "k"
        case .erase: "e"
        case .spotlight: "s"
        case .magnifier: "m"
        case .ruler: "u"
        case .picker: "i"
        }
    }

    /// The mark a drag with this tool creates.
    var kind: Annotation.Kind? {
        switch self {
        case .select, .crop, .picker: nil
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .oval: .oval
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .counter: .counter
        case .blur, .block, .erase: .redact
        case .spotlight: .spotlight
        case .magnifier: .magnifier
        case .ruler: .ruler
        }
    }
}

/// Settings for the next mark. Remembered between captures, because most people
/// reuse one color and size. Sizes are in points, so they look the same on
/// Retina and standard captures.
struct EditorStyle: Codable, Equatable {
    var tool = EditorTool.arrow
    var color = "#E0452B"
    var highlighterColor = "#F5D547"
    var width: CGFloat = 4
    /// Arrows are bold, so they do not share the thinner width of other marks.
    var arrowWidth: CGFloat = 14
    var fill = Annotation.Fill.none
    var fontSize: CGFloat = 20
    /// How Blur hides: `blur` or `pixelate`. Block and Erase have one way each.
    var blurStyle = Annotation.Redaction.blur
    var strength: CGFloat = 12
    var zoom: CGFloat = 2

    /// Vermilion, signal yellow, pine, ink blue, white and black. A short set
    /// chosen to stay apart on screenshots; the color well covers the rest.
    static let colors = ["#E0452B", "#F5D547", "#2F7355", "#2B5C94", "#FFFFFF", "#141414"]
    static let colorNames = [
        "#E0452B": "Red", "#F5D547": "Yellow", "#2F7355": "Green", "#2B5C94": "Blue", "#FFFFFF": "White", "#141414": "Black",
    ]

    static func width(for kind: Annotation.Kind?) -> WritableKeyPath<EditorStyle, CGFloat> {
        kind == .arrow ? \.arrowWidth : \.width
    }

    func redaction(for tool: EditorTool) -> Annotation.Redaction {
        switch tool {
        case .block: .cover
        case .erase: .erase
        default: blurStyle
        }
    }

    private static let defaultsKey = "editorStyle"

    static func load() -> EditorStyle {
        UserDefaults.standard.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(EditorStyle.self, from: $0) } ?? EditorStyle()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }
}

extension EditorStyle {
    /// Settings saved by an older version miss newer keys. Those take their
    /// defaults, so one new setting does not reset all the others.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // An older version may have saved a tool that is gone.
        tool = (try? c.decodeIfPresent(EditorTool.self, forKey: .tool)) ?? tool
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
        highlighterColor = try c.decodeIfPresent(String.self, forKey: .highlighterColor) ?? highlighterColor
        width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? width
        arrowWidth = try c.decodeIfPresent(CGFloat.self, forKey: .arrowWidth) ?? arrowWidth
        fill = try c.decodeIfPresent(Annotation.Fill.self, forKey: .fill) ?? fill
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? fontSize
        blurStyle = try c.decodeIfPresent(Annotation.Redaction.self, forKey: .blurStyle) ?? blurStyle
        strength = try c.decodeIfPresent(CGFloat.self, forKey: .strength) ?? strength
        zoom = try c.decodeIfPresent(CGFloat.self, forKey: .zoom) ?? zoom
    }
}
