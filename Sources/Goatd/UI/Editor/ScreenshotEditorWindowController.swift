import AppKit
import GoatdCore
import SwiftUI
import UniformTypeIdentifiers

/// Window for one open screenshot.
///
/// The coordinator creates one per capture. The window supplies the chrome,
/// zoom and shortcuts; what happens to the picture is the session's job.
@MainActor
final class ScreenshotEditorWindowController: NSWindowController, NSWindowDelegate {
    let session: EditorSession
    private let preferences: () -> AppPreferences
    private let onAddCapture: (ScreenshotEditorWindowController) -> Void
    private let onClose: (ScreenshotEditorWindowController) -> Void
    private let scroll = NSScrollView()
    private let canvas: EditorCanvas

    init(
        session: EditorSession,
        preferences: @escaping () -> AppPreferences,
        onAddCapture: @escaping (ScreenshotEditorWindowController) -> Void,
        onClose: @escaping (ScreenshotEditorWindowController) -> Void
    ) {
        self.session = session
        self.preferences = preferences
        self.onAddCapture = onAddCapture
        self.onClose = onClose
        canvas = EditorCanvas(session: session)
        let window = EditorWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1080, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.title = "Goatd Screenshot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // Wide enough for the longest settings row, the one for rectangles.
        window.minSize = CGSize(width: 1100, height: 420)
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.delegate = self
        window.onShortcut = { [weak self] in self?.handleShortcut($0) ?? false }
        window.canvas = canvas
        canvas.onEscape = { [weak self] in self?.copyAndClose() }
        buildContent(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func buildContent(in window: NSWindow) {
        let toolbar = NSHostingView(rootView: EditorToolbar(session: session, actions: EditorActions(
            copy: { [weak self] in self?.copyAndClose() },
            save: { [weak self] in self?.save() },
            saveAs: { [weak self] in self?.saveAs() },
            addCapture: { [weak self] in self.map { $0.onAddCapture($0) } },
            paste: { [weak self] in self?.paste() },
            customResize: { [weak self] in self?.askForSize() },
            zoomToFit: { [weak self] in self?.zoomToFit() },
            zoomToActualSize: { [weak self] in self?.setZoom(1) }
        )))
        toolbar.sizingOptions = []
        // The toolbar fills the title bar on purpose. Keeping clear of it pushed
        // the second row below the toolbar's own edge, where clicks missed it.
        toolbar.safeAreaRegions = []

        scroll.contentView = CenteringClipView()
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        // With a mouse, macOS uses scroll bars that take room. When one appeared,
        // the window was laid out again and the picture jumped.
        scroll.scrollerStyle = .overlay
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 16
        scroll.drawsBackground = true
        // A step away from both white and near black, so the image stands out.
        scroll.backgroundColor = NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? NSColor(srgbRed: 0.05, green: 0.05, blue: 0.055, alpha: 1) : NSColor(srgbRed: 0.905, green: 0.905, blue: 0.91, alpha: 1)
        }
        scroll.automaticallyAdjustsContentInsets = false

        let content = NSView()
        for view in [scroll, toolbar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: EditorToolbar.height),
            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        NotificationCenter.default.addObserver(
            self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll
        )
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView
        )
    }

    // MARK: - Showing

    func present() {
        guard let window else { return }
        // A minimized or hidden editor is not visible either, and keeps its size.
        if !window.isVisible, !window.isMiniaturized, !NSApp.isHidden { sizeToImage(window) }
        window.bringToFront()
        window.makeFirstResponder(canvas)
    }

    /// Opens at actual size when the image fits on the screen. Tall scrolling
    /// captures fit their width instead, since the full height would be unreadable.
    private func sizeToImage(_ window: NSWindow) {
        let screen = (ScreenCapturer.screenUnderPointer() ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let image = EditorCanvas.size(of: session.document)
        let limit = CGSize(width: screen.width * 0.92, height: screen.height * 0.92)
        // The extra points keep the image at full size when it just fits.
        let around = EditorCanvas.room * 2 + 4
        let size = CGSize(
            width: min(max(image.width + around, window.minSize.width), limit.width),
            height: min(max(image.height + around + EditorToolbar.height, 480), limit.height)
        )
        // Step away from editors that are already open. Centered exactly on top,
        // a new capture made the one being edited look lost.
        let others = NSApp.windows.filter { $0 is EditorWindow && $0 !== window && $0.isVisible }.count
        let step = CGFloat(others % 8) * 28
        window.setFrame(CGRect(
            x: min(screen.midX - size.width / 2 + step, screen.maxX - size.width),
            y: max(screen.midY - size.height / 2 - step, screen.minY),
            width: size.width, height: size.height
        ), display: true)
        window.layoutIfNeeded()
        zoomToFit()
    }

    // MARK: - Zoom

    private func zoomToFit() {
        let image = EditorCanvas.size(of: session.document)
        let around = EditorCanvas.room * 2 + 2
        let room = CGSize(width: scroll.frame.width - around, height: scroll.frame.height - around)
        guard image.width > 0, image.height > 0, room.width > 0, room.height > 0 else { return }
        let isTall = image.height > image.width * 2.5
        setZoom(min(1, room.width / image.width, isTall ? 1 : room.height / image.height))
        canvas.centerImage(atTop: isTall)
    }

    private func setZoom(_ value: CGFloat) {
        let visible = canvas.visibleRect
        scroll.setMagnification(value, centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        magnified()
    }

    @objc private func magnified() {
        session.zoom = scroll.magnification
        canvas.layoutStage(fresh: true)
        canvas.needsDisplay = true
    }

    @objc private func resized() { canvas.layoutStage(fresh: true) }

    // MARK: - Actions

    private func save() { session.save(to: preferences().screenshotsFolderURL) }

    private func saveAs() {
        guard let window else { return }
        session.finishText()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.nameFieldStringValue = CaptureFileNaming.screenshotURL(in: preferences().screenshotsFolderURL).lastPathComponent
        panel.directoryURL = preferences().screenshotsFolderURL
        panel.beginSheetModal(for: window) { [session] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try session.write(to: url)
                FloatingHUD.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill")
            } catch {
                FloatingHUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
            }
        }
    }

    private func paste() {
        guard let pasted = ImageFile.fromPasteboard() else {
            FloatingHUD.show("There is no image on the clipboard", symbol: "photo")
            return
        }
        session.addImage(pasted.image, scale: pasted.scale, placement: .inside(nil))
    }

    private func askForSize() {
        guard let window else { return }
        let current = Int(session.document.outputSize.width)
        let field = NSTextField(string: String(current))
        field.frame = CGRect(x: 0, y: 0, width: 120, height: 24)
        let alert = NSAlert()
        alert.messageText = "New width in pixels"
        alert.informativeText = "The height follows. The image is \(current) × \(Int(session.document.outputSize.height)) now."
        alert.accessoryView = field
        alert.addButton(withTitle: "Resize").bezelColor = .systemGray
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [session] response in
            guard response == .alertFirstButtonReturn else { return }
            guard let width = Int(field.stringValue), (8...20_000).contains(width) else {
                FloatingHUD.show("Enter a width from 8 to 20000", symbol: "exclamationmark.triangle.fill", isError: true)
                return
            }
            session.resize(by: CGFloat(width) / CGFloat(current))
        }
    }

    /// Every way to copy the picture finishes: the Copy buttons, ⌘C and Esc copy,
    /// then close. Copying is the last step of a capture, and history keeps the
    /// marks editable. The window stays open if the copy fails, so the image is
    /// not lost from view.
    private func copyAndClose() {
        guard session.copy() else { return }
        window?.close()
    }

    /// Handled here and not in menus, because the editor must keep its
    /// shortcuts while Goatd runs as a menu bar app without a main menu.
    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), !flags.contains(.control),
              let key = event.charactersIgnoringModifiers?.lowercased()
        else { return false }
        let hasShift = flags.contains(.shift)
        if key == "c" {
            // Highlighted characters are what the user means to copy.
            if let field = window?.firstResponder as? NSTextView, field.selectedRange().length > 0 { return false }
            // Held down, the key would go on to copy and close the next editor.
            if !event.isARepeat { copyAndClose() }
            return true
        }
        // While typing, editing keys belong to the text field.
        if session.editingText != nil, ["v", "x", "a", "z", "d"].contains(key) { return false }
        switch key {
        case "s": hasShift ? saveAs() : save()
        case "z": hasShift ? session.redo() : session.undo()
        case "v": paste()
        case "d": session.duplicateSelection()
        case "a": session.selection = Set(session.document.annotations.map(\.id))
        case "r": session.rotate()
        case "w": window?.close()
        case "=", "+": setZoom(min(16, scroll.magnification * 1.25))
        case "-": setZoom(max(0.05, scroll.magnification / 1.25))
        case "0": setZoom(1)
        case "9": zoomToFit()
        default: return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        session.close()
        onClose(self)
    }
}

private final class EditorWindow: NSWindow {
    var onShortcut: (NSEvent) -> Bool = { _ in false }
    weak var canvas: NSView?

    /// Tool keys and Esc belong to the canvas even after a click on a toolbar
    /// control moved the focus. Text fields, and the keys that operate a focused
    /// control, keep theirs.
    override func sendEvent(_ event: NSEvent) {
        let controlKeys: Set<UInt16> = [48, 49, 123, 124, 125, 126]
        if event.type == .keyDown, attachedSheet == nil, let canvas, firstResponder !== canvas,
           !(firstResponder is NSText), !event.modifierFlags.contains(.command), !controlKeys.contains(event.keyCode) {
            makeFirstResponder(canvas)
            canvas.keyDown(with: event)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Sheets such as Save As are separate windows and keep their own keys.
        if attachedSheet == nil, event.type == .keyDown {
            if onShortcut(event) { return true }
            if let field = firstResponder as? NSTextView, performTextShortcut(event, in: field) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func performTextShortcut(_ event: NSEvent, in field: NSTextView) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        let action: Selector? = switch event.charactersIgnoringModifiers {
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "x": #selector(NSText.cut(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": Selector(("undo:"))
        default: nil
        }
        return action.map { field.tryToPerform($0, with: self) } ?? false
    }
}
