import AppKit
import AVFoundation
import GoatdCore
import QuartzCore
import SwiftUI

/// Panel that can take key focus (for Esc on the countdown) without becoming
/// the app's main window. Nonactivating style keeps the user's frontmost app
/// focused while Goatd floats countdown and stop controls above it.
final class RecordingHUDPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class CountdownModel: ObservableObject {
    @Published var remaining = 3
    @Published var total = 3
    @Published var title = ""
    var onCancel: (() -> Void)?
}

private struct CountdownView: View {
    @ObservedObject var model: CountdownModel

    private var progress: CGFloat {
        let total = max(1, model.total)
        return CGFloat(min(max(model.remaining, 0), total)) / CGFloat(total)
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.35), value: progress)
                Text("\(model.remaining)")
                    .font(.system(size: 62, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .frame(width: 132, height: 132)

            VStack(spacing: 4) {
                Text(model.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Goatd starts recording")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.62))
            }

            Button("Cancel") { model.onCancel?() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.13), in: Capsule())
        }
        .padding(26)
        .frame(width: 304)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(Color(white: 0.09).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
    }
}

private final class RecordingControlModel: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    @Published var title = ""
    @Published var pulse = false
    var onStop: (() -> Void)?
}

private struct RecordingControlView: View {
    @ObservedObject var model: RecordingControlModel

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 22, height: 22)
                    .scaleEffect(model.pulse ? 1.0 : 0.5)
                    .opacity(model.pulse ? 0 : 0.95)
                    .animation(.easeOut(duration: 1.1).repeatForever(autoreverses: false), value: model.pulse)
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
            }
            .frame(width: 22, height: 22)

            Text(DurationFormat.clock(model.elapsed))
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .monospacedDigit()
                .frame(minWidth: 56, alignment: .leading)

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 18)

            Text(model.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                model.onStop?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("Stop")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.white, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Stop recording (⌘⇧9)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(width: 372)
        .background(
            Capsule(style: .continuous)
                .fill(Color(white: 0.08).opacity(0.95))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
        .onAppear { model.pulse = true }
    }
}

/// Renders the live camera feed into a panel backing view. Uses the same
/// AVCaptureSession that records, so the preview needs no second camera stream.
final class CameraPreviewContainerView: NSView {
    private let previewLayer = AVCaptureVideoPreviewLayer()
    private let session: AVCaptureSession
    private let mirror: Bool
    private let circular: Bool
    private var mirrorApplied = false

    init(frame: NSRect, session: AVCaptureSession, mirror: Bool, circular: Bool) {
        self.session = session
        self.mirror = mirror
        self.circular = circular
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        if circular {
            layer?.cornerRadius = frame.width / 2
            layer?.masksToBounds = true
            layer?.borderWidth = 3
            layer?.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
        } else {
            layer?.cornerRadius = 22
            layer?.masksToBounds = true
            layer?.borderWidth = 2
            layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        }
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor.black.cgColor
        previewLayer.session = session
        layer?.addSublayer(previewLayer)
        applyMirror()
        // The preview connection is created only after the session gains a
        // video input, which may happen a moment after the panel is shown.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.applyMirror()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CameraPreviewContainerView is created in code only.")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        if circular {
            layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        }
        CATransaction.commit()
        applyMirror()
    }

    private func applyMirror() {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirror
            mirrorApplied = true
        }
    }
}

/// Owns the floating windows shown while Goatd counts down and records: the
/// countdown card, the always-available Stop pill, and the live camera preview
/// (a circular bubble placed where the final composited bubble will land, or a
/// larger rounded panel for camera-only recordings).
@MainActor
final class RecordingHUDController {
    private let countdownModel = CountdownModel()
    private let controlModel = RecordingControlModel()

    private var countdownPanel: RecordingHUDPanel?
    private var controlPanel: RecordingHUDPanel?
    private var cameraPanel: RecordingHUDPanel?
    private var cameraContainer: CameraPreviewContainerView?

    /// Window numbers of every HUD panel, for exclusion from screen capture.
    var excludedWindowNumbers: Set<Int> {
        var result: Set<Int> = []
        for panel in [countdownPanel, controlPanel, cameraPanel] {
            if let panel, panel.windowNumber > 0 {
                result.insert(panel.windowNumber)
            }
        }
        return result
    }

    // MARK: - Countdown

    func showCountdown(seconds: Int, title: String, onCancel: @escaping () -> Void) {
        hideCountdown()
        countdownModel.remaining = seconds
        countdownModel.total = max(1, seconds)
        countdownModel.title = title
        countdownModel.onCancel = onCancel

        let size = CGSize(width: 304, height: 286)
        let panel = makePanel(size: size)
        panel.onEscape = onCancel
        let host = NSHostingView(rootView: CountdownView(model: countdownModel))
        host.frame = CGRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        let hostScreen = screenContainingMouse()
        let origin = CGPoint(
            x: hostScreen.frame.midX - size.width / 2,
            y: hostScreen.frame.midY - size.height / 2
        )
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        countdownPanel = panel
    }

    func updateCountdown(remaining: Int, total: Int) {
        countdownModel.remaining = remaining
        countdownModel.total = max(1, total)
    }

    func hideCountdown() {
        countdownModel.onCancel = nil
        countdownPanel?.orderOut(nil)
        countdownPanel?.contentView = nil
        countdownPanel = nil
    }

    // MARK: - Recording controls

    func showRecordingControls(title: String, elapsed: TimeInterval, onStop: @escaping () -> Void) {
        hideRecordingControls()
        controlModel.title = title
        controlModel.elapsed = elapsed
        controlModel.pulse = false
        controlModel.onStop = onStop

        let size = CGSize(width: 372, height: 48)
        let panel = makePanel(size: size)
        let host = NSHostingView(rootView: RecordingControlView(model: controlModel))
        host.frame = CGRect(origin: .zero, size: size)
        panel.contentView = host

        let hostScreen = screenContainingMouse()
        let origin = CGPoint(
            x: hostScreen.frame.midX - size.width / 2,
            y: hostScreen.visibleFrame.maxY - size.height - 12
        )
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        controlPanel = panel
    }

    func updateElapsed(_ elapsed: TimeInterval) {
        controlModel.elapsed = elapsed
    }

    func hideRecordingControls() {
        controlModel.onStop = nil
        controlPanel?.orderOut(nil)
        controlPanel?.contentView = nil
        controlPanel = nil
    }

    // MARK: - Camera preview

    func showCameraPreview(service: CameraRecorderService, mirror: Bool, frame: CGRect, circular: Bool) {
        hideCameraPreview()
        let panel = makePanel(size: frame.size)
        let container = CameraPreviewContainerView(
            frame: CGRect(origin: .zero, size: frame.size),
            session: service.captureSession,
            mirror: mirror,
            circular: circular
        )
        panel.contentView = container
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        cameraPanel = panel
        cameraContainer = container
    }

    func hideCameraPreview() {
        cameraPanel?.orderOut(nil)
        cameraPanel?.contentView = nil
        cameraPanel = nil
        cameraContainer = nil
    }

    func hideAll() {
        hideCountdown()
        hideRecordingControls()
        hideCameraPreview()
    }

    // MARK: - Panel plumbing

    private func makePanel(size: CGSize) -> RecordingHUDPanel {
        let panel = RecordingHUDPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        // Belt and braces alongside SCContentFilter window exclusion: AppKit
        // marks the window as non-shareable so legacy capture paths skip it.
        panel.sharingType = .none
        return panel
    }

    private func screenContainingMouse() -> NSScreen {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first!
    }
}
