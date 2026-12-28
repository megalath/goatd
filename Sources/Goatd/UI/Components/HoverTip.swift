import AppKit
import SwiftUI

/// What a control is, shown next to it while the pointer rests on it.
struct HoverTip: Equatable {
    var title: String
    var keys: String?
    /// One short line, only when the title does not explain the control.
    var detail: String?
}

extension View {
    /// Names a control that shows only an icon. System tooltips take over a
    /// second to appear, which is easy to miss, and cannot set apart the
    /// shortcut. A nil title shows nothing.
    ///
    /// - Parameter scrollsUnderHeader: for grid items, which stay in place but
    ///   out of sight behind the pinned header above them.
    func hoverTip(_ title: String?, keys: String? = nil, detail: String? = nil, scrollsUnderHeader: Bool = false) -> some View {
        background(HoverTipAnchor(
            tip: title.map { HoverTip(title: $0, keys: keys, detail: detail) }, scrollsUnderHeader: scrollsUnderHeader
        ))
        .accessibilityHint(detail ?? "")
    }
}

private struct HoverTipAnchor: NSViewRepresentable {
    let tip: HoverTip?
    let scrollsUnderHeader: Bool

    func makeNSView(context: Context) -> HoverTipView { HoverTipView() }
    func updateNSView(_ view: HoverTipView, context: Context) {
        view.scrollsUnderHeader = scrollsUnderHeader
        view.tip = tip
    }
}

/// Lies behind a control and notices the pointer. Clicks pass through it, and
/// it also works for disabled controls, which are the ones people wonder about.
final class HoverTipView: NSView {
    var scrollsUnderHeader = false
    var tip: HoverTip? {
        didSet { if tip != oldValue { HoverTipPresenter.leave(self) } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { HoverTipPresenter.enter(self) }
    override func mouseExited(with event: NSEvent) { HoverTipPresenter.leave(self) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { return HoverTipPresenter.leave(self) }
        // The circle on a thumbnail can appear right under the pointer, which
        // then never enters it.
        DispatchQueue.main.async { [weak self] in
            guard let self, scrollsUnderHeader, NSApp.isActive, let window,
                  visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            else { return }
            HoverTipPresenter.enter(self)
        }
    }

    /// Whether the pointer is on the pinned header that covers this control.
    var isCovered: Bool {
        guard scrollsUnderHeader, let window, let scroll = enclosingScrollView else { return false }
        let top = scroll.convert(scroll.bounds, to: nil).maxY
        return (0..<54).contains(top - window.mouseLocationOutsideOfEventStream.y)
    }
}

/// Shows one label at a time, in a panel of its own so that neither the toolbar
/// nor a scroll view cuts it off.
@MainActor
enum HoverTipPresenter {
    /// Long enough to stay away while the pointer only passes by.
    private static let delay: TimeInterval = 0.35
    private static let gap: CGFloat = 6

    private(set) static var panel: NSPanel?
    private static weak var anchor: HoverTipView?
    private static var token = UUID()
    private static var monitor: Any?
    private static var resigning: Any?
    private static var lastShown = Date.distantPast

    static func enter(_ view: HoverTipView) {
        guard anchor !== view else { return }
        hide()
        guard view.tip != nil else { return }
        anchor = view
        // Any use of the app ends the label until the pointer comes back.
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { event in
            MainActor.assumeIsolated { hide() }
            return event
        }
        resigning = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { hide() } }
        let current = token
        // Moving along a toolbar, the next label follows at once.
        let wait = Date().timeIntervalSince(lastShown) < 0.3 ? 0 : delay
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if token == current { show() }
        }
    }

    static func leave(_ view: HoverTipView) {
        if anchor === view { hide() }
    }

    static func hide() {
        token = UUID()
        anchor = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resigning { NotificationCenter.default.removeObserver(resigning) }
        resigning = nil
        guard let panel else { return }
        lastShown = Date()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
    }

    private static func show() {
        guard let anchor, let tip = anchor.tip, let window = anchor.window, window.isVisible,
              window.attachedSheet == nil, !anchor.isCovered
        else { return }
        let view = NSHostingView(rootView: HoverTipLabel(tip: tip))
        let size = view.fittingSize
        let control = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? control
        var origin = CGPoint(x: control.midX - size.width / 2, y: control.minY - gap - size.height)
        if origin.y < screen.minY { origin.y = control.maxY + gap }
        // Past the edge of the window it would look torn off.
        let room = window.frame.intersection(screen).insetBy(dx: 8, dy: 0)
        origin.x = max(room.minX, min(origin.x, room.maxX - size.width))
        // Between pixels the text would be blurred.
        origin = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())

        let created = NSPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.ignoresMouseEvents = true
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.animationBehavior = .none
        created.appearance = window.effectiveAppearance
        created.contentView = view
        // As a child it moves, and closes, with the window it explains.
        window.addChildWindow(created, ordered: .above)
        panel = created
    }
}

private struct HoverTipLabel: View {
    let tip: HoverTip

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(tip.title).font(.system(size: 12, weight: .semibold))
                if let keys = tip.keys {
                    Text(keys)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .opacity(0.65)
                }
            }
            if let detail = tip.detail {
                Text(detail).font(.system(size: 11)).opacity(0.8)
            }
        }
        .foregroundStyle(GoatTheme.paper)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(GoatTheme.ink, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .fixedSize()
        .accessibilityHidden(true)
    }
}
