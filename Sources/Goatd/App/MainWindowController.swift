import AppKit
import SwiftUI

/// Owns Goatd's main window.
///
/// The window is AppKit and not a SwiftUI scene, because shortcuts and app
/// launch must open it without a view being on screen, and a SwiftUI
/// window scene opens itself at every launch of what is mostly a menu bar app.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let app: AppState
    private var window: NSWindow?
    /// Called when the window opens or closes, so the Dock icon can follow.
    var onVisibilityChanged: () -> Void = {}

    init(app: AppState) { self.app = app }

    var isVisible: Bool { window?.isVisible == true }
    /// Also true while the window is minimized or hidden, when `isVisible` is false.
    var isOpen: Bool { window != nil }
    var isFrontmost: Bool { isVisible && window?.isKeyWindow == true }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        onVisibilityChanged()
        window.bringToFront()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Goatd"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // Opening it comes to the user, as the editor does, and not the other way round.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.delegate = self
        window.contentView = NSHostingView(rootView: RootView().environmentObject(app).ignoresSafeArea())
        window.center()
        window.setFrameAutosaveName("GoatdMain")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        app.endCameraPreviewIfNeeded()
        // Release the SwiftUI view tree when the window closes so a background
        // menu bar app does not retain views and cached state in memory.
        window?.contentView = nil
        window = nil
        // The window still counts as visible until this returns.
        DispatchQueue.main.async { [weak self] in self?.onVisibilityChanged() }
    }
}

extension NSWindow {
    /// Puts a Goatd window in front of every other app and gives it the keyboard.
    ///
    /// The main window and the editor both open from the menu bar and shortcuts,
    /// while another app is active. Set the Dock icon first: changing it after
    /// this makes macOS hand the front back to the previous app.
    func bringToFront() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if isMiniaturized { deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}
