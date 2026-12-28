import AppKit
import Combine
import GoatdCore

/// State and actions of one open screenshot.
///
/// The canvas, toolbar and window all talk to this object and never to each
/// other. Every change goes through `edit` or a gesture, which is what makes
/// undo, history and redraws impossible to forget in a new tool.
@MainActor
final class EditorSession: ObservableObject {
    let id: UUID
    private let createdAt: Date
    private let history: CaptureHistory
    private let renderer = DocumentRenderer()

    @Published private(set) var document: EditorDocument
    @Published var selection: Set<UUID> = []
    /// Area marked with Select or Crop, in image pixels.
    @Published var region: CGRect?
    @Published var style: EditorStyle { didSet { if style != oldValue { style.save() } } }
    @Published private(set) var isBusy = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Text being typed. The canvas shows a field in its place.
    @Published private(set) var editingText: UUID?
    @Published var zoom: CGFloat = 1

    private(set) var images: [String: CGImage]
    private(set) var savedURL: URL?
    private var undoStack: [EditorDocument] = []
    private var redoStack: [EditorDocument] = []
    private var gestureStart: EditorDocument?
    private var lastEdit: (key: String, time: Date)?
    private var pendingSave: DispatchWorkItem?
    private var pixels: (revision: Int, buffer: PixelBuffer, origin: CGPoint)?
    private var revision = 0
    private var isClosed = false

    init(image: CGImage, scale: CGFloat, history: CaptureHistory) {
        id = UUID()
        createdAt = Date()
        self.history = history
        let base = UUID().uuidString
        document = EditorDocument(baseName: base, baseSize: CGSize(width: image.width, height: image.height), scale: scale)
        images = [base: image]
        style = EditorStyle.load()
        history.markOpen(id)
        store()
    }

    init(reopening id: UUID, history: CaptureHistory) throws {
        let saved = try history.load(id)
        self.id = id
        createdAt = saved.record.createdAt
        self.history = history
        document = saved.record.document
        images = saved.images
        savedURL = saved.record.savedPath.map { URL(fileURLWithPath: $0) }
        style = EditorStyle.load()
        history.markOpen(id)
    }

    /// Every tool is for one action. Whatever finishes the action sets this back
    /// to `select`, and a new mark stays selected so it can be adjusted.
    var tool: EditorTool {
        get { style.tool }
        set {
            finishText()
            region = nil
            if newValue != .select { selection = [] }
            style.tool = newValue
        }
    }

    var selected: [Annotation] { document.annotations.filter { selection.contains($0.id) } }
    var scale: CGFloat { document.scale }

    // MARK: - Changes and undo

    /// Applies one undoable change. Changes sharing a key within a second are
    /// one step, so dragging a slider does not fill the undo list.
    func edit(_ key: String? = nil, _ change: (inout EditorDocument) -> Void) {
        // While text is being typed, a style change belongs to that same step.
        if gestureStart != nil { return updateGesture(change) }
        var updated = document
        change(&updated)
        guard updated != document else { return }
        let now = Date()
        let continues = key != nil && lastEdit?.key == key && now.timeIntervalSince(lastEdit?.time ?? .distantPast) < 1
        if !continues { pushUndo(document) }
        lastEdit = key.map { ($0, now) }
        document = updated
        didChange()
    }

    /// A mouse drag: many updates, one undo step.
    func beginGesture() { gestureStart = document }

    func updateGesture(_ change: (inout EditorDocument) -> Void) {
        change(&document)
        revision += 1
    }

    func endGesture(keep: Bool = true) {
        guard let start = gestureStart else { return }
        gestureStart = nil
        guard keep else {
            document = start
            // A save during the drag may have stored the unfinished mark.
            didChange()
            return
        }
        guard start != document else { return }
        pushUndo(start)
        lastEdit = nil
        didChange()
    }

    func undo() {
        finishText()
        // Not in the middle of a drag, which still holds the mark it changes.
        guard gestureStart == nil, let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        restore(previous)
    }

    func redo() {
        // Text being typed is a newer change than the one redo would restore.
        finishText()
        guard gestureStart == nil, let next = redoStack.popLast() else { return }
        undoStack.append(document)
        restore(next)
    }

    private func restore(_ state: EditorDocument) {
        document = state
        selection = selection.intersection(state.annotations.map(\.id))
        region = nil
        lastEdit = nil
        didChange()
    }

    private func pushUndo(_ state: EditorDocument) {
        undoStack.append(state)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func didChange() {
        revision += 1
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        scheduleSave()
    }

    /// Saves within a moment of the first unsaved change. Later changes do not
    /// postpone it, so nonstop editing still reaches the disk.
    private func scheduleSave() {
        guard !isClosed, pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.store() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func store() {
        // Writing after the close could bring back a capture history just deleted.
        guard !isClosed else { return }
        pendingSave?.cancel()
        pendingSave = nil
        pixels = nil
        // Text can be saved while it is being typed. An empty one is not a mark yet.
        var document = document
        document.annotations.removeAll { $0.kind == .text && $0.isDegenerate }
        let size = document.outputSize
        let factor = min(1, 480 / max(size.width, size.height))
        var thumbnail: CGImage?
        if let context = Bitmap.context(width: Int(max(1, size.width * factor)), height: Int(max(1, size.height * factor))) {
            context.translateBy(x: 0, y: CGFloat(context.height))
            context.scaleBy(x: factor, y: -factor)
            context.interpolationQuality = .medium
            renderer.draw(document, images: images, in: context)
            thumbnail = context.makeImage()
        }
        history.save(
            .init(id: id, createdAt: createdAt, document: document, savedPath: savedURL?.path),
            images: images, thumbnail: thumbnail
        )
    }

    func close() {
        finishText()
        // A drag can still be in progress when a shortcut closes the window.
        endGesture()
        if pendingSave != nil { store() }
        isClosed = true
        pixels = nil
        undoStack.removeAll()
        redoStack.removeAll()
        images.removeAll()
        history.markClosed(id)
    }

    // MARK: - Drawing

    func draw(in context: CGContext) {
        renderer.draw(document, images: images, hidden: editingText.map { [$0] } ?? [], in: context)
    }

    func render(area: CGRect? = nil) -> CGImage? { renderer.image(document, images: images, area: area) }

    /// Pixels for the ruler and color picker, and where they start in the picture.
    func pixelBuffer() -> (buffer: PixelBuffer, origin: CGPoint)? {
        if let pixels, pixels.revision == revision { return (pixels.buffer, pixels.origin) }
        // A ruler must not measure its own line, or another ruler's.
        var measured = document
        measured.annotations.removeAll { $0.kind == .ruler }
        guard let buffer = renderer.image(measured, images: images).flatMap(PixelBuffer.init(image:)) else { return nil }
        let origin = measured.extent.origin
        pixels = (revision, buffer, origin)
        return (buffer, origin)
    }

    func color(at point: CGPoint) -> PixelBuffer.RGB? {
        guard let (buffer, origin) = pixelBuffer() else { return nil }
        return buffer.color(x: Int((point.x - origin.x).rounded(.down)), y: Int((point.y - origin.y).rounded(.down)))
    }

    // MARK: - Marks

    func newMark(_ kind: Annotation.Kind, with tool: EditorTool, at point: CGPoint) -> Annotation {
        var mark = Annotation(
            kind: kind, points: [point, point],
            color: kind == .highlighter ? style.highlighterColor : style.color,
            width: style[keyPath: EditorStyle.width(for: kind)] * scale
        )
        mark.fill = style.fill
        mark.fontSize = style.fontSize * scale
        mark.redaction = style.redaction(for: tool)
        mark.strength = style.strength * scale
        mark.zoom = style.zoom
        switch kind {
        case .pen, .highlighter: mark.points = [point]
        case .text:
            mark.points = [point]
            mark.textLimit = Self.textLimit(at: point, fontSize: mark.fontSize, picture: document.pictureArea)
        case .counter:
            mark.points = [point]
            mark.number = document.nextCounter
        default: break
        }
        return mark
    }

    /// Where new text wraps: at a comfortable line length, and before that at the
    /// edge of the picture, so a long note does not run across or out of it.
    private static func textLimit(at point: CGPoint, fontSize: CGFloat, picture: CGRect) -> CGFloat {
        let longest = fontSize * 18
        let room = (point.x < picture.minX ? picture.minX : picture.maxX) - point.x - fontSize / 2
        return room <= 0 ? longest : min(max(room, fontSize * 8), longest)
    }

    /// Text whose box was never set gets longer lines along with larger letters.
    /// Otherwise it would end up in a narrow column.
    func setFontSize(_ change: (CGFloat) -> CGFloat) {
        let scale = scale, picture = document.pictureArea
        setStyle("font", { $0.fontSize = change($0.fontSize) }) { mark in
            mark.fontSize = change(mark.fontSize / scale) * scale
            guard mark.textWidth == nil, mark.textLimit != nil else { return }
            mark.textLimit = Self.textLimit(at: mark.points[0], fontSize: mark.fontSize, picture: picture)
        }
    }

    /// Changes the setting for new marks and for whatever is selected.
    func setStyle(_ key: String, _ change: (inout EditorStyle) -> Void, mark apply: (inout Annotation) -> Void) {
        change(&style)
        guard !selection.isEmpty else { return }
        edit(key) { document in
            for index in document.annotations.indices where selection.contains(document.annotations[index].id) {
                apply(&document.annotations[index])
            }
        }
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let ids = selection
        selection = []
        edit { $0.remove(ids) }
    }

    func duplicateSelection() {
        let copies = selected.map { mark -> Annotation in
            var copy = mark.moved(by: CGPoint(x: 12 * scale, y: 12 * scale))
            copy.id = UUID()
            return copy
        }
        guard !copies.isEmpty else { return }
        edit { document in
            for var copy in copies {
                if copy.kind == .counter { copy.number = document.nextCounter }
                document.annotations.append(copy)
            }
        }
        selection = Set(copies.map(\.id))
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        guard !selection.isEmpty else { return }
        edit("nudge") { document in
            let marks = selected, delta = CGPoint(x: dx, y: dy)
            for mark in marks { document.replace(marks.count == 1 ? mark.movedKeepingPointer(by: delta) : mark.moved(by: delta)) }
        }
    }

    // MARK: - Text

    func beginText(_ mark: Annotation) {
        finishText()
        beginGesture()
        if !document.annotations.contains(where: { $0.id == mark.id }) {
            updateGesture { $0.annotations.append(mark) }
        }
        selection = [mark.id]
        editingText = mark.id
    }

    func updateText(_ text: String) {
        guard let id = editingText else { return }
        updateGesture { document in
            if let index = document.annotations.firstIndex(where: { $0.id == id }) { document.annotations[index].text = text }
        }
        scheduleSave()
    }

    func finishText() {
        guard let id = editingText else { return }
        editingText = nil
        if let mark = document.annotations.first(where: { $0.id == id }), mark.isDegenerate {
            updateGesture { $0.remove([id]) }
            selection.remove(id)
        }
        endGesture()
        tool = .select
    }

    // MARK: - Canvas

    func applyCrop() {
        guard let region else { return }
        self.region = nil
        edit { $0.crop(to: region) }
        tool = .select
    }

    func resetCrop() { edit { $0.resetCrop() } }

    var isCropped: Bool { document.isCropped }

    func rotate() {
        finishText()
        replaceImages { Bitmap.rotatedClockwise($0) } update: { document, names in
            document.rotatedClockwise(renaming: names)
        }
    }

    func resize(by factor: CGFloat) {
        finishText()
        guard factor > 0, factor != 1 else { return }
        let base = document.baseName
        let size = CGSize(
            width: max(1, (document.baseSize.width * factor).rounded()),
            height: max(1, (document.baseSize.height * factor).rounded())
        )
        guard let image = images[base], let small = Bitmap.resized(image, to: size) else { return reportImageFailure() }
        let name = UUID().uuidString
        images[name] = small
        selection = []
        region = nil
        edit { $0 = $0.resized(by: factor, baseSize: size, renaming: [base: name]) }
    }

    private func replaceImages(
        _ transform: (CGImage) -> CGImage?, update: (EditorDocument, [String: String]) -> EditorDocument
    ) {
        var names: [String: String] = [:]
        for name in document.imageNames {
            guard let image = images[name], let changed = transform(image) else { return reportImageFailure() }
            names[name] = UUID().uuidString
            images[names[name]!] = changed
        }
        region = nil
        edit { $0 = update($0, names) }
    }

    private func reportImageFailure() {
        FloatingHUD.show("The image could not be changed.", symbol: "exclamationmark.triangle.fill", isError: true)
    }

    enum ImagePlacement { case inside(CGPoint?), beside }

    /// Adds a picture. `beside` joins it to the image, for combining two captures.
    func addImage(_ image: CGImage, scale imageScale: CGFloat, placement: ImagePlacement) {
        let factor = scale / max(imageScale, 0.1)
        var size = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        let extent = document.extent, pictures = document.pictureArea
        let origin: CGPoint
        switch placement {
        case .beside:
            // Join along the longer edge, which keeps the result compact.
            origin = extent.width > extent.height
                ? CGPoint(x: extent.minX, y: extent.maxY) : CGPoint(x: extent.maxX, y: extent.minY)
        case .inside(let point):
            let fit = min(1, pictures.width * 0.9 / size.width, pictures.height * 0.9 / size.height)
            size = CGSize(width: size.width * fit, height: size.height * fit)
            let center = point ?? CGPoint(x: pictures.midX, y: pictures.midY)
            origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        }
        let name = UUID().uuidString
        images[name] = image
        var mark = Annotation(kind: .image, points: [.zero, .zero])
        mark.setBox(CGRect(origin: origin, size: size))
        mark.imageName = name
        edit { document in
            document.annotations.append(mark)
            // Marks that were outside are now between pictures. Keep them on the
            // same fill.
            if case .beside = placement, extent != pictures { document.hasPaper = true }
        }
        tool = .select
        selection = [mark.id]
    }

    // MARK: - Text recognition

    func copyRecognizedText() {
        run { [self] in
            guard let image = render(area: region) else { return }
            let result = try await TextRecognizer.read(image)
            guard !result.isEmpty else {
                FloatingHUD.show("No text found", symbol: "text.magnifyingglass")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.combined, forType: .string)
            FloatingHUD.show("Text copied", symbol: "text.viewfinder")
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        finishText()
        isBusy = true
        Task {
            do { try await work() } catch {
                FloatingHUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
            }
            isBusy = false
        }
    }

    // MARK: - Output

    @discardableResult
    func copy() -> Bool {
        finishText()
        guard let image = render(area: region), ImageFile.copy(image, scale: scale) else {
            FloatingHUD.show("The image could not be copied.", symbol: "exclamationmark.triangle.fill", isError: true)
            return false
        }
        FloatingHUD.show(region == nil ? "Copied" : "Area copied", symbol: "doc.on.doc.fill", duration: 1.1)
        return true
    }

    /// Saves to the folder, or updates the file this capture was saved to.
    @discardableResult
    func save(to folder: URL) -> Bool {
        do {
            let target: URL
            if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) {
                target = savedURL
            } else {
                try CaptureFolders.ensureDirectory(folder)
                target = CaptureFileNaming.uniqueURL(CaptureFileNaming.screenshotURL(in: folder, date: createdAt))
            }
            try write(to: target)
            FloatingHUD.show("Saved \(target.lastPathComponent)", symbol: "checkmark.circle.fill")
            return true
        } catch {
            FloatingHUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
            return false
        }
    }

    func write(to url: URL) throws {
        finishText()
        let type = switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "public.jpeg"
        case "heic": "public.heic"
        default: "public.png"
        }
        guard let image = render(), let data = ImageFile.data(image, scale: scale, type: type) else {
            throw GoatdError.exportFailed("The image could not be encoded.")
        }
        try data.write(to: url, options: .atomic)
        savedURL = url
        store()
        NotificationCenter.default.post(name: .goatdScreenshotSaved, object: url)
    }

    /// A temporary file for dragging into another app. Each drag gets its own,
    /// because the previous target may still be reading the last one.
    func dragFile() -> URL? {
        finishText()
        guard let image = render(area: region), let data = ImageFile.png(image, scale: scale) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Goatd/\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent(CaptureFileNaming.screenshotURL(in: folder, date: createdAt).lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            FloatingHUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
            return nil
        }
    }
}
