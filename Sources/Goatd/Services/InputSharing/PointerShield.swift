import AppKit

/// Clear windows over every screen while the mouse is on the other Mac.
///
/// The way there usually leads across the Dock. The Dock keeps the pointer
/// visible and stays magnified for as long as the pointer rests on it, whatever
/// Goatd asks for. With a window of Goatd's own under the pointer, nothing else
/// on this Mac reacts to it.
@MainActor
final class PointerShield {
    private var windows: [NSWindow] = []
    private static let noPointer = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16)), hotSpot: .zero)

    func setShown(_ shown: Bool) {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        guard shown else { return }
        windows = NSScreen.screens.map { screen in
            let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.ignoresMouseEvents = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.setFrame(screen.frame, display: false)
            window.orderFrontRegardless()
            return window
        }
        Self.noPointer.set()
    }
}
