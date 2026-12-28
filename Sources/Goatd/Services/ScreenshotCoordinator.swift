import AppKit
import GoatdCore
import ScreenCaptureKit

/// Runs every screenshot flow and owns the open editors.
///
/// Shortcuts and the menu bar both call `capture`. Screen
/// recording uses `selectRegion` for its area picker. One flow runs at a time:
/// each gets a token, and work that finishes after its token was replaced is
/// dropped. That makes pressing a second shortcut mid-selection safe, and every
/// completion still runs exactly once.
@MainActor
final class ScreenshotCoordinator: ObservableObject {
    typealias Completion = (Result<ScreenshotOutcome, Error>) -> Void

    @Published private(set) var isInteracting = false
    @Published private(set) var lastError: String?

    let history: CaptureHistory
    /// Kept current by AppState. Editors read it when they act, so a changed
    /// folder applies to windows that are already open.
    var preferences = AppPreferences()
    /// Called when an editor opens or closes, so the Dock icon can follow.
    var onEditorsChanged: () -> Void = {}

    private var token = UUID()
    private var task: Task<Void, Never>?
    private var overlay: CaptureOverlayController?
    private var scrolling: ScrollCaptureController?
    private var pending: ((Error) -> Void)?
    private(set) var editors: [ScreenshotEditorWindowController] = []
    private static let lastRegionKey = "lastCaptureRegion"

    var hasOpenEditors: Bool { !editors.isEmpty }

    /// The editor checks pass a temporary history, so they never touch the real one.
    init(history: CaptureHistory? = nil) { self.history = history ?? CaptureHistory() }

    // MARK: - Public API

    func capture(_ flow: ScreenshotFlow, completion: Completion? = nil) {
        // Pressing the scrolling shortcut again is the natural way to say "done".
        if flow == .scrolling, let scrolling { return scrolling.finish() }
        run(completion: completion) { [self] in
            if flow == .text {
                try await captureText()
                return ScreenshotOutcome(url: nil, openedEditor: false)
            }
            let shot = try await shoot(flow)
            try Task.checkCancellation()
            return finish(shot.image, scale: shot.scale)
        }
    }

    /// The recording area picker. No sound, no saved image, no editor.
    func selectRegion(completion: @escaping (RegionSelection?) -> Void) {
        run(completion: { (result: Result<RegionSelection, Error>) in completion(try? result.get()) }) { [self] in
            try await pickRegion(prompt: "Drag the area to record").region
        }
    }

    /// Opens an image file in the editor. The file itself is never changed.
    func editImage(at url: URL) {
        guard let image = ImageFile.read(url) else {
            return report(GoatdError.message("\(url.lastPathComponent) could not be opened as an image."))
        }
        openEditor(EditorSession(image: image, scale: ImageFile.scale(of: url), history: history))
    }

    func editClipboard() {
        guard let pasted = ImageFile.fromPasteboard() else {
            return report(GoatdError.message("There is no image on the clipboard."))
        }
        openEditor(EditorSession(image: pasted.image, scale: pasted.scale, history: history))
    }

    func reopen(_ id: UUID) {
        if let open = editors.first(where: { $0.session.id == id }) { return open.present() }
        do {
            openEditor(try EditorSession(reopening: id, history: history))
        } catch {
            report(error)
        }
    }

    func reopenLast() {
        guard let entry = history.entries.first else {
            return report(GoatdError.message("There is no earlier capture to reopen."))
        }
        reopen(entry.id)
    }

    /// Ends whatever is on screen. Safe to call when nothing is running.
    func cancelActiveInteraction() {
        let pending = pending
        self.pending = nil
        token = UUID()
        task?.cancel()
        task = nil
        overlay?.cancel()
        overlay = nil
        scrolling?.cancel()
        scrolling = nil
        isInteracting = false
        pending?(GoatdError.cancelled)
    }

    /// Writes unsaved edits before the app quits.
    func prepareToQuit() {
        cancelActiveInteraction()
        for editor in editors { editor.window?.close() }
        history.flush()
    }

    // MARK: - Flow lifetime

    private func run<Value>(
        completion: ((Result<Value, Error>) -> Void)?, work: @escaping () async throws -> Value
    ) {
        cancelActiveInteraction()
        let current = UUID()
        token = current
        isInteracting = true
        lastError = nil
        pending = { completion?(.failure($0)) }
        if let error = ScreenCapturer.permissionError() { return settle(current, .failure(error), completion) }
        task = Task { [weak self] in
            do {
                let value = try await work()
                self?.settle(current, .success(value), completion)
            } catch {
                self?.settle(current, .failure(error is CancellationError ? GoatdError.cancelled : error), completion)
            }
        }
    }

    private func settle<Value>(_ current: UUID, _ result: Result<Value, Error>, _ completion: ((Result<Value, Error>) -> Void)?) {
        guard current == token else { return }
        pending = nil
        task = nil
        overlay = nil
        scrolling = nil
        isInteracting = false
        if case .failure(let error) = result { report(error) }
        completion?(result)
    }

    private func report(_ error: Error) {
        guard (error as? GoatdError) != .cancelled else { return }
        lastError = error.localizedDescription
        FloatingHUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
    }

    // MARK: - Flows

    private typealias Shot = (image: CGImage, scale: CGFloat)

    private func shoot(_ flow: ScreenshotFlow) async throws -> Shot {
        switch flow {
        case .area, .text:
            return try await pickAndCrop(mode: .area, prompt: "Drag an area or click a window")
        case .window:
            return try await pickAndCrop(mode: .window, prompt: "Click a window")
        case .fullScreen:
            guard let screen = ScreenCapturer.screenUnderPointer(), let id = ScreenCapturer.displayID(for: screen) else {
                throw GoatdError.noDisplay
            }
            let image = try await ScreenCapturer.captureDisplay(id, includeCursor: preferences.screenshotIncludeCursor)
            return (image, CGFloat(image.width) / screen.frame.width)
        case .repeatArea:
            return try await repeatArea()
        case .scrolling:
            return try await captureScrolling()
        }
    }

    private func pickAndCrop(mode: CaptureOverlayController.Mode, prompt: String) async throws -> Shot {
        switch try await select(mode: mode, prompt: prompt) {
        case .area(let region, let display):
            remember(region)
            return (try Self.crop(display.image, to: region), display.scale)
        case .window(let window):
            return try await ScreenCapturer.captureWindow(window)
        case .color(let hex):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            FloatingHUD.show("\(hex) copied", symbol: "eyedropper")
            throw CancellationError()
        }
    }

    private func select(mode: CaptureOverlayController.Mode, prompt: String) async throws -> OverlaySelection {
        let frozen = try await ScreenCapturer.freezeDisplays(includeCursor: preferences.screenshotIncludeCursor)
        try Task.checkCancellation()
        let overlay = CaptureOverlayController(displays: frozen.displays, windows: frozen.windows, mode: mode, prompt: prompt)
        self.overlay = overlay
        return try await withCheckedThrowingContinuation { continuation in
            overlay.present { continuation.resume(with: $0) }
        }
    }

    /// An area, or the part of a clicked window that is on its display.
    private func pickRegion(prompt: String) async throws -> (region: RegionSelection, screen: CGRect) {
        switch try await select(mode: .area, prompt: prompt) {
        case .area(let region, let display):
            return (region, display.frame)
        case .window(let window):
            let frame = CaptureOverlayController.cocoaFrame(of: window)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main,
                  let id = ScreenCapturer.displayID(for: screen)
            else { throw GoatdError.noDisplay }
            let visible = frame.intersection(screen.frame)
            guard !visible.isEmpty else { throw GoatdError.noWindow }
            let rect = CGRect(
                x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
                width: visible.width, height: visible.height
            )
            return (RegionSelection(displayID: id, displayPointSize: screen.frame.size, rectInDisplay: rect), screen.frame)
        case .color:
            throw CancellationError()
        }
    }

    private func repeatArea() async throws -> Shot {
        guard let region = lastRegion,
              let screen = NSScreen.screens.first(where: { ScreenCapturer.displayID(for: $0) == region.displayID }),
              screen.frame.size == region.displayPointSize
        else {
            // Nothing to repeat, or the display changed: pick an area instead.
            return try await pickAndCrop(mode: .area, prompt: "Drag an area. Repeat will reuse it")
        }
        let image = try await ScreenCapturer.captureDisplay(region.displayID, includeCursor: preferences.screenshotIncludeCursor)
        return (try Self.crop(image, to: region), CGFloat(image.width) / screen.frame.width)
    }

    private func captureScrolling() async throws -> Shot {
        let picked = try await pickRegion(prompt: "Drag over the part that scrolls, or click its window")
        try Task.checkCancellation()
        let controller = ScrollCaptureController(region: picked.region, screenFrame: picked.screen)
        scrolling = controller
        let image: CGImage = try await withCheckedThrowingContinuation { continuation in
            controller.start { continuation.resume(with: $0) }
        }
        return (image, CGFloat(image.width) / picked.region.rectInDisplay.width)
    }

    private func captureText() async throws {
        let shot = try await pickAndCrop(mode: .area, prompt: "Drag over text or a QR code to copy it")
        let result = try await TextRecognizer.read(shot.image)
        try Task.checkCancellation()
        guard !result.isEmpty else {
            FloatingHUD.show("No text found", symbol: "text.magnifyingglass")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result.combined, forType: .string)
        let preview = result.combined.prefix(80).replacingOccurrences(of: "\n", with: " ")
        FloatingHUD.show("Copied: \(preview)\(result.combined.count > 80 ? "…" : "")", symbol: "text.viewfinder", duration: 2.4)
    }

    private static func crop(_ image: CGImage, to region: RegionSelection) throws -> CGImage {
        let rect = ScreenshotGeometry.pixelCropRect(
            selection: region.rectInDisplay, displayPointSize: region.displayPointSize,
            imagePixelSize: CGSize(width: image.width, height: image.height)
        )
        guard rect.width >= 1, rect.height >= 1, let cropped = image.cropping(to: rect) else {
            throw GoatdError.captureFailed("The selected area could not be cropped.")
        }
        return cropped
    }

    private func remember(_ region: RegionSelection) {
        let rect = region.rectInDisplay, size = region.displayPointSize
        UserDefaults.standard.set(
            [Double(region.displayID), size.width, size.height, rect.minX, rect.minY, rect.width, rect.height],
            forKey: Self.lastRegionKey
        )
    }

    private var lastRegion: RegionSelection? {
        guard let v = UserDefaults.standard.array(forKey: Self.lastRegionKey) as? [Double], v.count == 7 else { return nil }
        return RegionSelection(
            displayID: UInt32(v[0]), displayPointSize: CGSize(width: v[1], height: v[2]),
            rectInDisplay: CGRect(x: v[3], y: v[4], width: v[5], height: v[6])
        )
    }

    // MARK: - After the capture

    /// Every capture gets its own editor. Editors that are already open keep
    /// their window and their edits.
    func finish(_ image: CGImage, scale: CGFloat) -> ScreenshotOutcome {
        let session = EditorSession(image: image, scale: scale, history: history)
        if preferences.screenshotPlaySound { NSSound(named: "Tink")?.play() }
        if preferences.copyScreenshotToClipboard { session.copy() }
        if preferences.autoSaveScreenshot { session.save(to: preferences.screenshotsFolderURL) }
        openEditor(session)
        return ScreenshotOutcome(url: session.savedURL, openedEditor: true)
    }

    private func openEditor(_ session: EditorSession) {
        lastError = nil
        let editor = ScreenshotEditorWindowController(
            session: session,
            preferences: { [weak self] in self?.preferences ?? AppPreferences() },
            onAddCapture: { [weak self] in self?.addCapture(to: $0) },
            onClose: { [weak self] closed in
                self?.editors.removeAll { $0 === closed }
                self?.onEditorsChanged()
            }
        )
        editors.append(editor)
        onEditorsChanged()
        editor.present()
    }

    /// Hides the editor, takes another capture and joins it to the open one.
    private func addCapture(to editor: ScreenshotEditorWindowController) {
        editor.window?.orderOut(nil)
        run(completion: { (result: Result<Shot, Error>) in
            if case .success(let shot) = result { editor.session.addImage(shot.image, scale: shot.scale, placement: .beside) }
            editor.present()
        }) { [self] in
            try await Task.sleep(for: .milliseconds(150))
            return try await pickAndCrop(mode: .area, prompt: "Drag the area to add, or click a window")
        }
    }
}
