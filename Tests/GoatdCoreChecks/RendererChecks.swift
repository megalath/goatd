import CoreGraphics
import Foundation
import GoatdCore
import ImageIO

/// Checks for the annotation renderer and the editor document.
///
/// The renderer is checked by reading pixels. A drawing bug (a flipped image, a
/// redaction that misses) compiles and runs without error, so nothing else
/// would report it. Set GOATD_RENDER_DIR to also write the images for viewing.
func runEditorChecks(_ c: inout Checker) {
    // A 400 x 300 base: red left half, blue right half, green top strip.
    guard let context = Bitmap.context(width: 400, height: 300) else { return c.expect(false, "bitmap context") }
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
    context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 280, width: 400, height: 20))
    guard let base = context.makeImage() else { return c.expect(false, "base image") }
    let blank = EditorDocument(baseName: "base", baseSize: CGSize(width: 400, height: 300), scale: 2)
    var images = ["base": base]
    let renderer = DocumentRenderer()

    func render(_ name: String, _ document: EditorDocument) -> PixelBuffer {
        guard let image = renderer.image(document, images: images), let buffer = PixelBuffer(image: image) else {
            print("FAIL \(name) did not render") // The pixel check that follows then fails.
            return PixelBuffer(width: 1, height: 1, bytes: [0, 0, 0, 0])
        }
        if let folder = ProcessInfo.processInfo.environment["GOATD_RENDER_DIR"] {
            write(image, to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        return buffer
    }
    func with(_ marks: Annotation...) -> EditorDocument {
        var document = blank
        document.annotations = marks
        return document
    }
    func box(_ kind: Annotation.Kind, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, color: String = "#FFFFFF") -> Annotation {
        Annotation(kind: kind, points: [CGPoint(x: x, y: y), CGPoint(x: x + width, y: y + height)], color: color, width: 4)
    }

    let plain = render("plain", blank)
    c.equal(plain.color(x: 10, y: 5)?.hex, "#00FF00", "top strip stays on top")
    c.equal(plain.color(x: 10, y: 150)?.hex, "#FF0000", "left half")
    c.equal(plain.color(x: 390, y: 290)?.hex, "#0000FF", "right half")

    // Arrow ends at its end point and not past it.
    let arrow = Annotation(kind: .arrow, points: [CGPoint(x: 40, y: 150), CGPoint(x: 160, y: 150)], color: "#FFFFFF", width: 10)
    let arrowPixels = render("arrow", with(arrow))
    c.equal(arrowPixels.color(x: 150, y: 150)?.hex, "#FFFFFF", "arrow head")
    c.equal(arrowPixels.color(x: 90, y: 150)?.hex, "#FFFFFF", "arrow body")
    c.equal(arrowPixels.color(x: 162, y: 150)?.hex, "#FF0000", "arrow stops at its tip")
    for x in [45, 80, 115] {
        c.equal(arrowPixels.color(x: x, y: 147)?.hex, "#FFFFFF", "arrow body is full width at \(x)")
        c.equal(arrowPixels.color(x: x, y: 157)?.hex, "#FF0000", "arrow body is no wider at \(x)")
    }
    c.equal(arrowPixels.color(x: 122, y: 132)?.hex, "#FF0000", "arrow head corners are round")
    c.equal(arrow.handles.count, 2, "arrows have no bend handle")
    var double = arrow
    double.doubleHeaded = true
    c.equal(arrowPixels.color(x: 70, y: 138)?.hex, "#FF0000", "arrow has one head")
    c.equal(render("arrow-double", with(double)).color(x: 70, y: 138)?.hex, "#FFFFFF", "a saved double arrow keeps its second head")
    let long = Annotation(kind: .arrow, points: [CGPoint(x: 20, y: 150.5), CGPoint(x: 320, y: 150.5)], color: "#FFFFFF", width: 1)
    c.equal(render("arrow-long", with(long)).color(x: 315, y: 150)?.hex, "#FFFFFF", "long thin arrow has no gap before its head")
    var bent = arrow
    bent.bend = CGPoint(x: 100, y: 80)
    let bentPixels = render("arrow-bent", with(bent))
    c.equal(bentPixels.color(x: 100, y: 80)?.hex, "#FFFFFF", "bent arrow passes through its handle")
    c.equal(bentPixels.color(x: 100, y: 150)?.hex, "#FF0000", "bent arrow leaves the straight line")

    // Shapes
    var filled = box(.rectangle, 50, 100, 60, 60)
    filled.fill = .solid
    c.equal(render("rectangle", with(filled)).color(x: 80, y: 130)?.hex, "#FFFFFF", "solid rectangle")
    c.equal(render("oval", with(box(.oval, 50, 100, 60, 60))).color(x: 80, y: 130)?.hex, "#FF0000", "outlined oval is empty")

    // Hidden areas
    var cover = box(.redact, 150, 100, 100, 100, color: "#000000")
    cover.redaction = .cover
    c.equal(render("cover", with(cover)).color(x: 200, y: 150)?.hex, "#000000", "cover")
    var pixelate = box(.redact, 150, 100, 100, 100)
    pixelate.strength = 40
    let pixelated = render("pixelate", with(pixelate))
    let mixed = pixelated.color(x: 200, y: 150)
    c.expect((mixed?.red ?? 0) > 40 && (mixed?.blue ?? 0) > 40, "pixelate mixes colors, got \(mixed?.hex ?? "nil")")
    c.equal(pixelated.color(x: 100, y: 150)?.hex, "#FF0000", "pixelate stays inside its box")
    var blur = box(.redact, 150, 100, 100, 100)
    blur.redaction = .blur
    let blurred = render("blur", with(blur)).color(x: 200, y: 150)
    c.expect((blurred?.red ?? 0) > 40 && (blurred?.blue ?? 0) > 40, "blur mixes colors, got \(blurred?.hex ?? "nil")")
    var erase = box(.redact, 40, 100, 60, 60)
    erase.redaction = .erase
    c.equal(render("erase", with(erase)).color(x: 70, y: 130)?.hex, "#FF0000", "erase fills with the background")

    // The magnifier must show the hidden version.
    var secret = box(.redact, 40, 100, 40, 40, color: "#000000")
    secret.redaction = .cover
    var magnifier = box(.magnifier, 40, 100, 40, 40)
    magnifier.points.append(CGPoint(x: 300, y: 200))
    c.equal(render("magnifier", with(secret, magnifier)).color(x: 300, y: 200)?.hex, "#000000", "magnifier respects hidden areas")

    // Spotlight, highlighter, text and counter
    let spotlight = render("spotlight", with(box(.spotlight, 50, 100, 60, 60), box(.spotlight, 80, 120, 60, 60)))
    c.equal(spotlight.color(x: 95, y: 140)?.hex, "#FF0000", "overlapping spotlights stay bright")
    c.expect((spotlight.color(x: 20, y: 250)?.red ?? 255) < 130, "spotlight dims the rest")
    let ink = Annotation(kind: .highlighter, points: [CGPoint(x: 220, y: 150), CGPoint(x: 300, y: 150)], color: "#FFDC2C", width: 8)
    c.expect((render("highlighter", with(ink)).color(x: 260, y: 150)?.red ?? 255) < 20, "highlighter multiplies")
    var label = Annotation(kind: .text, points: [CGPoint(x: 60, y: 60)], color: "#FFFFFF")
    label.text = "Two\nlines"
    let lettering = render("text", with(label))
    let area = label.textFrame.insetBy(dx: -8, dy: -8)
    var inked = 0, darker = 0
    for y in Int(area.minY)..<Int(area.maxY) {
        for x in Int(area.minX)..<Int(area.maxX) {
            guard let pixel = lettering.color(x: x, y: y) else { continue }
            if pixel.green > 0 { inked += 1 }
            if pixel.red < 250 { darker += 1 }
        }
    }
    c.expect(inked > 0 && inked < Int(area.width * area.height) / 2, "text draws letters and no background")
    c.equal(darker, 0, "text has no shadow or outline")
    // Captures saved when text could have a background or an outline.
    for style in ["background", "outline"] {
        let saved = ##"{"kind":"text","points":[[60,60]],"color":"#FFFFFF","text":"Two\nlines","textStyle":"\##(style)"}"##
        let opened = try? JSONDecoder().decode(Annotation.self, from: Data(saved.utf8))
        c.equal(opened?.text, label.text, "saved \(style) text keeps its words")
        c.equal(opened?.textFrame, label.textFrame, "saved \(style) text stays in place")
    }
    c.expect(label.textFrame.height > 70, "text covers two lines")

    // The text box and its pointer
    var note = Annotation(kind: .text, points: [CGPoint(x: 100, y: 40)], color: "#FFFFFF")
    note.text = "Some words that wrap inside a box"
    let single = note.textFrame
    let narrow = note.movingHandle(2, to: CGPoint(x: 250, y: 200), constrained: false)
    c.equal(narrow.textFrame.width, 150, "a corner sets the width of the text box")
    c.expect(narrow.textFrame.height >= single.height * 3 && narrow.fontSize == note.fontSize, "narrow text wraps and keeps its size")
    let left = narrow.movingHandle(0, to: CGPoint(x: 60, y: 0), constrained: false)
    c.expect(abs(left.textFrame.maxX - narrow.textFrame.maxX) < 0.01 && abs(left.textFrame.maxY - narrow.textFrame.maxY) < 0.01
        && abs(left.textFrame.minX - 60) < 0.01, "the opposite corner stays")
    let least = narrow.movingHandle(1, to: CGPoint(x: 0, y: 0), constrained: false)
    c.expect(least.textFrame.width > 32 && least.textFrame.height >= single.height * 5 && least.textFrame.height <= single.height * 7, "the narrowest box splits no words")
    c.expect(note.movingHandle(2, to: CGPoint(x: 2000, y: 0), constrained: false).textFrame.height == single.height, "a wide box puts it on one line")
    var growing = note
    growing.textLimit = 5000
    c.equal(growing.textFrame, single, "new text takes only the room it needs")
    growing.textLimit = 200
    c.expect(growing.textFrame.width <= 200 && growing.textFrame.height > single.height, "new text wraps at its limit")

    let target = CGPoint(x: 175, y: 280)
    let pointing = narrow.movingHandle(4, to: target, constrained: false)
    c.equal(pointing.pointerArrow?.points[1], target, "the fifth dot drags out an arrow")
    c.expect((pointing.pointerArrow?.points[0].y ?? 0) > narrow.textFrame.maxY - single.height, "the arrow starts below the last letters above its target")
    var uneven = Annotation(kind: .text, points: [CGPoint(x: 0, y: 0)])
    uneven.text = "A long first line\nshort"
    uneven.pointer = CGPoint(x: uneven.textFrame.midX + 60, y: 300)
    c.expect((uneven.pointerArrow?.points[0].y ?? 999) < uneven.textFrame.maxY, "the arrow starts beside letters, not below the empty end of a line")
    c.expect(render("text box", with(pointing)).color(x: 175, y: 272)?.hex == "#FFFFFF", "the arrow is drawn")
    c.expect(pointing.contains(CGPoint(x: 175, y: 262), tolerance: 2), "the arrow belongs to the text")
    c.equal(pointing.movedKeepingPointer(by: CGPoint(x: 9, y: 0)).pointer, target, "moving the text keeps its target")
    c.equal(pointing.moved(by: CGPoint(x: 9, y: 0)).pointer, CGPoint(x: 184, y: 280), "a copy moves with its target")
    c.expect(pointing.movingHandle(4, to: CGPoint(x: 170, y: 90), constrained: false).pointer == nil, "dragging the arrow back removes it")
    let farther = narrow.movingHandle(4, to: CGPoint(x: 175, y: 500), constrained: false)
    c.expect(with(farther).extent.maxY > 500, "the image grows to show the arrow")
    let stored = (try? JSONEncoder().encode(pointing)).flatMap { try? JSONDecoder().decode(Annotation.self, from: $0) }
    c.equal(stored, pointing, "the box and arrow are saved")
    let half = with(pointing).resized(by: 0.5, baseSize: CGSize(width: 200, height: 150), renaming: [:]).annotations[0]
    c.expect(half.textWidth == 75 && half.pointer == CGPoint(x: 87.5, y: 140), "resizing scales the box and arrow")
    c.equal(render("counter", with(Annotation(kind: .counter, points: [CGPoint(x: 100, y: 150)], color: "#FFFFFF", width: 10)))
        .color(x: 80, y: 150)?.hex, "#FFFFFF", "counter")

    // Canvas and transforms
    var cropped = with(filled)
    cropped.crop(to: CGRect(x: 40, y: 90, width: 100, height: 100))
    var extended = cropped
    var pasted = Annotation(kind: .image, points: [.zero, .zero])
    pasted.setBox(CGRect(x: 140, y: 90, width: 100, height: 200))
    pasted.imageName = "missing"
    extended.annotations = [pasted]
    extended.canvas = extended.canvas.union(pasted.box)
    c.equal(render("crop-extended", extended).color(x: 50, y: 150)?.hex, "#000000", "cropped pixels stay out when the canvas grows")
    c.equal(render("crop-extended", extended).color(x: 5, y: 50)?.hex, "#FF0000", "the kept part is still there")
    var peek = Annotation(kind: .magnifier, points: [CGPoint(x: 200, y: 200), CGPoint(x: 230, y: 230), CGPoint(x: 90, y: 140)], color: "#00FF00")
    peek.zoom = 2
    var peeking = cropped
    peeking.annotations = [peek]
    c.expect(render("crop-magnifier", peeking).color(x: 65, y: 50)?.hex != "#0000FF", "magnifier cannot show cropped pixels")
    extended.resetCrop()
    c.expect(!extended.isCropped, "undoing a crop restores everything")
    let old = #"{"baseName":"a","baseSize":[10,10],"scale":2,"annotations":[{"kind":"arrow","points":[[1,1],[5,5]]}]}"#
    c.equal((try? JSONDecoder().decode(EditorDocument.self, from: Data(old.utf8)))?.annotations.first?.zoom, 2, "documents with missing fields still open")
    // Earlier versions could add a backdrop and cover private text by themselves.
    let earlier = ##"{"baseName":"base","baseSize":[400,300],"scale":2,"backdrop":{"style":{"gradient":{"_0":1}},"padding":20,"cornerRadius":12,"hasShadow":true},"annotations":[{"kind":"redact","points":[[150,100],[250,200]],"color":"#1C1C1E","redaction":"cover"}]}"##
    if let opened = try? JSONDecoder().decode(EditorDocument.self, from: Data(earlier.utf8)) {
        let pixels = render("earlier", opened)
        c.equal(opened.outputSize, blank.baseSize, "a saved backdrop is left out")
        c.equal(pixels.color(x: 200, y: 150)?.hex, "#1C1C1E", "text covered by an earlier version stays covered")
        c.equal(pixels.color(x: 10, y: 150)?.hex, "#FF0000", "the picture around it is unchanged")
    } else {
        c.expect(false, "captures saved with a backdrop still open")
    }
    c.equal(render("crop", cropped).color(x: 40, y: 40)?.hex, "#FFFFFF", "marks stay in place after a crop")
    c.equal(render("crop", cropped).width, 100, "crop size")

    // Marks beside the picture
    func text(_ x: CGFloat, _ y: CGFloat, color: String = "#E0452B") -> Annotation {
        var mark = Annotation(kind: .text, points: [CGPoint(x: x, y: y)], color: color)
        mark.text = "Note"
        return mark
    }
    c.equal(with(text(100, 100)).outputSize, blank.baseSize, "a mark inside leaves the size alone")
    let beside = with(text(420, 100))
    let label2 = beside.annotations[0].textFrame
    c.equal(beside.extent, CGRect(x: 0, y: 0, width: (label2.maxX + 48).rounded(.up), height: 300), "text on the right grows only the right")
    let besidePixels = render("beside", beside)
    c.equal(besidePixels.color(x: 10, y: 150)?.hex, "#FF0000", "the picture stays where it was")
    // Red and blue count as a dark picture, so a white one is needed as well.
    if let paper = Bitmap.context(width: 400, height: 300) {
        paper.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        paper.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        images["white"] = paper.makeImage()
    }
    for (picture, color, space) in [
        ("base", "#E0452B", "#1C1C1E"), ("base", "#141414", "#FFFFFF"), ("white", "#E0452B", "#FFFFFF"), ("white", "#FFFFFF", "#1C1C1E"),
    ] {
        var document = beside
        document.baseName = picture
        document.annotations[0].color = color
        c.equal(render("beside-\(picture)-\(color.dropFirst())", document).color(x: besidePixels.width - 4, y: 290)?.hex, space, "space for \(color) beside \(picture)")
    }
    if let page = Bitmap.context(width: 400, height: 300) {
        page.setFillColor(CGColor(srgbRed: 0x25 / 255, green: 0x25 / 255, blue: 0x26 / 255, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        images["page"] = page.makeImage()
        var document = beside
        document.baseName = "page"
        c.equal(render("beside-page", document).color(x: besidePixels.width - 4, y: 290)?.hex, "#252526", "a plain page continues into the added space")
        document.annotations[0].color = "#141414"
        c.equal(render("beside-page-black", document).color(x: besidePixels.width - 4, y: 290)?.hex, "#FFFFFF", "unless the mark would be hard to see on it")
    }
    let halved = beside.resized(by: 0.5, baseSize: CGSize(width: 200, height: 150), renaming: [:])
    c.expect(abs(halved.outputSize.width - beside.outputSize.width / 2) <= 2, "resizing scales the added space too, got \(halved.outputSize.width) of \(beside.outputSize.width)")
    let above = with(text(100, -80))
    c.expect(above.extent.minY < -80 && above.extent.minX == 0 && above.extent.maxY == 300, "text above grows only the top")
    let abovePixels = render("above", above)
    c.equal(abovePixels.color(x: 10, y: Int(-above.extent.minY) + 5)?.hex, "#00FF00", "the picture moves down whole")
    var emptied = beside
    emptied.remove([beside.annotations[0].id])
    c.equal(emptied, blank, "deleting it restores the original")
    var movedIn = beside
    movedIn.replace(beside.annotations[0].moved(by: CGPoint(x: -300, y: 0)))
    c.equal(movedIn.outputSize, blank.baseSize, "moving it inside restores the size")
    c.equal(with(box(.rectangle, 0, 0, 400, 300)).outputSize, blank.baseSize, "a frame along the edge is inside")
    c.equal(with(box(.redact, 350, 250, 100, 100)).outputSize, blank.baseSize, "hiding past the edge adds nothing")
    let level = Annotation(kind: .arrow, points: [CGPoint(x: 100, y: 150), CGPoint(x: 396, y: 150)], width: 16)
    c.equal(with(level).outputSize, blank.baseSize, "an arrow pointing at the edge from inside is inside")
    var recropped = beside
    recropped.crop(to: CGRect(x: 0, y: 0, width: 400, height: 300))
    c.equal(recropped.outputSize, blank.baseSize, "cropping the note away does not grow back")
    c.expect(recropped.isCropped, "and can be undone")
    var again = recropped
    var lower = text(420, 220)
    lower.text = "Wider note"
    again.annotations.append(lower)
    let wide = again.extent
    again.crop(to: wide)
    let againPixels = render("recropped", again)
    let space = againPixels.color(x: 425, y: 20)?.hex
    c.expect((100..<140).allSatisfy { y in (402..<500).allSatisfy { againPixels.color(x: $0, y: y)?.hex == space } },
             "a second crop does not bring back what the first removed")
    let reopened = (try? JSONEncoder().encode(again)).flatMap { try? JSONDecoder().decode(EditorDocument.self, from: $0) }
    c.equal(reopened, again, "cut marks are saved")
    recropped.resetCrop()
    c.equal(recropped.extent, beside.extent, "undoing the crop shows the note again")
    var partly = beside
    partly.crop(to: CGRect(x: 200, y: 50, width: 220 + label2.width, height: 200))
    c.equal(partly.outputSize, CGSize(width: 220 + label2.width, height: 200), "a crop may include added space")
    c.equal(render("crop-beside", partly).color(x: 210, y: 190)?.hex, "#1C1C1E", "which stays filled")
    var pictureOut = blank
    pictureOut.annotations = [pasted]
    pictureOut.annotations[0].setBox(CGRect(x: 350, y: 100, width: 100, height: 100))
    c.equal(pictureOut.outputSize, CGSize(width: 450, height: 300), "a picture over the edge grows the image without a margin")
    let before = ##"{"baseName":"base","baseSize":[400,300],"scale":2,"canvas":[[0,0],[400,300]],"annotations":[{"kind":"rectangle","points":[[350,100],[450,200]],"color":"#FFFFFF","width":4}]}"##
    var opened = try? JSONDecoder().decode(EditorDocument.self, from: Data(before.utf8))
    c.equal(opened?.outputSize, blank.baseSize, "older captures keep their size")
    if let mark = opened?.annotations.first { opened?.replace(mark.moved(by: CGPoint(x: 5, y: 0))) }
    c.expect((opened?.outputSize.width ?? 0) > 455, "until the mark is moved")
    let ids = before.replacingOccurrences(of: "\"baseSize\"", with: "\"cut\":[],\"baseSize\"")
    c.expect((try? JSONDecoder().decode(EditorDocument.self, from: Data(ids.utf8)))?.outputSize.width ?? 0 > 455, "captures with uncut marks stay extended")

    images["turned"] = Bitmap.rotatedClockwise(base)
    let turned = with(filled).rotatedClockwise(renaming: ["base": "turned"])
    let turnedPixels = render("rotated", turned)
    c.equal(turnedPixels.width, 300, "rotated width")
    c.equal(turnedPixels.color(x: 295, y: 200)?.hex, "#00FF00", "clockwise moves the top edge right")
    c.equal(turnedPixels.color(x: 170, y: 80)?.hex, "#FFFFFF", "marks rotate with the picture")
    images["small"] = Bitmap.resized(base, to: CGSize(width: 200, height: 150))
    let small = with(filled).resized(by: 0.5, baseSize: CGSize(width: 200, height: 150), renaming: ["base": "small"])
    c.equal(render("resized", small).color(x: 40, y: 65)?.hex, "#FFFFFF", "marks scale with the picture")

    // Model rules
    var counters = blank
    counters.annotations = (1...3).map {
        var mark = Annotation(kind: .counter, points: [.zero])
        mark.number = $0
        return mark
    }
    counters.remove([counters.annotations[1].id])
    c.equal(counters.annotations.map(\.number), [1, 2], "counters stay consecutive")
    c.equal(counters.nextCounter, 3, "next counter")
    c.expect(!box(.rectangle, 0, 0, 100, 100).contains(CGPoint(x: 50, y: 50), tolerance: 4), "inside an outline is not a hit")
    c.expect(box(.rectangle, 0, 0, 100, 100).contains(CGPoint(x: 1, y: 50), tolerance: 4), "the outline is a hit")
    c.equal(box(.rectangle, 0, 0, 100, 100).movingHandle(2, to: CGPoint(x: 50, y: 40), constrained: false).box,
            CGRect(x: 0, y: 0, width: 50, height: 40), "corner handle")
    let snapped = Annotation.snapped(CGPoint(x: 100, y: 8), from: .zero)
    c.expect(abs(snapped.y) < 0.001 && snapped.x > 99, "shift snaps to horizontal")
    do {
        let data = try JSONEncoder().encode(turned)
        c.equal(try JSONDecoder().decode(EditorDocument.self, from: data), turned, "document round-trip")
    } catch {
        c.expect(false, "document encoding threw \(error)")
    }
}

private func write(_ image: CGImage, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}
