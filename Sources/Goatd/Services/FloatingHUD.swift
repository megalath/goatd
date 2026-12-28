import AppKit
import SwiftUI

/// A short message near the bottom of the screen the user is looking at.
///
/// Toasts inside Goatd's main window are invisible during a capture, because
/// that window is normally closed. Without this, copying text or a failed
/// shortcut would give no feedback at all.
@MainActor
enum FloatingHUD {
    private static var panel: NSPanel?
    private static var token = UUID()

    static func show(_ message: String, symbol: String, isError: Bool = false, duration: TimeInterval = 1.8) {
        present(FloatingHUDView(message: message, symbol: symbol, isError: isError), duration: isError ? max(duration, 5) : duration)
    }

    static func showKeepAwake(isOn: Bool, since: Date, detail: String) {
        present(KeepAwakeHUDView(isOn: isOn, since: since, detail: detail), duration: 2)
    }

    private static func present(_ content: some View, duration: TimeInterval) {
        hide()
        let view = NSHostingView(rootView: content)
        let size = view.fittingSize
        let screen = ScreenCapturer.screenUnderPointer()?.visibleFrame ?? .zero
        let created = NSPanel(
            contentRect: CGRect(x: screen.midX - size.width / 2, y: screen.minY + 72, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.level = .statusBar
        created.ignoresMouseEvents = true
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        created.contentView = view
        created.orderFrontRegardless()
        panel = created

        let current = UUID()
        token = current
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            if token == current { hide() }
        }
    }

    /// Clears a message before the screen is captured, so it is not in the picture.
    static func clearForCapture() async throws {
        let isShowing = panel != nil || HoverTipPresenter.panel != nil
        hide()
        // Also stops a label that is about to appear.
        HoverTipPresenter.hide()
        guard isShowing else { return }
        // The window server needs a moment to redraw what was behind it.
        try await Task.sleep(for: .milliseconds(80))
    }

    static func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct FloatingHUDView: View {
    let message: String
    let symbol: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .foregroundStyle(.white)
            Text(message)
                .foregroundStyle(.white)
                .lineLimit(4)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .fixedSize()
    }
}

private struct KeepAwakeHUDView: View {
    let isOn: Bool
    let since: Date
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            KeepAwakeMark(isOn: isOn, since: since, size: 104, ink: .white, off: Color(nsColor: NSColor(hex: 0xFF5A4F)))
            VStack(spacing: 3) {
                Text(isOn ? "Keeping awake" : "Keep awake is off")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(width: 208)
        .padding(.vertical, 20)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .fixedSize()
    }
}
