import AVFoundation
import AppKit
import QuartzCore
import SwiftUI

/// SwiftUI host for the live camera feed.
///
/// SwiftUI cannot embed a `CALayer` directly, so this representable wraps a
/// small `NSView` that owns an `AVCaptureVideoPreviewLayer` bound to the
/// service's shared session. Keeping the layer in an `NSView` lets AppKit
/// drive resizing; the layer frame is copied from the view bounds in
/// `layout()` with Core Animation actions disabled, because otherwise every
/// window resize animates the frame and the video visibly smears.
struct CameraPreviewView: NSViewRepresentable {
    @ObservedObject var service: CameraRecorderService
    var mirror: Bool

    init(service: CameraRecorderService, mirror: Bool) {
        _service = ObservedObject(wrappedValue: service)
        self.mirror = mirror
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(service: service)
    }

    func makeNSView(context: Context) -> CameraPreviewLayerView {
        let view = CameraPreviewLayerView(session: service.captureSession, mirrored: mirror)
        context.coordinator.previewLayer = view.previewLayer
        service.registerPreviewLayer(view.previewLayer)
        return view
    }

    func updateNSView(_ nsView: CameraPreviewLayerView, context: Context) {
        // The session is stable, but re-attaching keeps the layer correct if
        // SwiftUI reuses the view across service instances.
        nsView.attach(session: service.captureSession)
        nsView.setMirrored(mirror)
    }

    static func dismantleNSView(_ nsView: CameraPreviewLayerView, coordinator: Coordinator) {
        coordinator.service.unregisterPreviewLayer(nsView.previewLayer)
        nsView.detach()
    }

    /// Holds the service so `dismantleNSView`, which is static, can unregister
    /// the layer it registered in `makeNSView`.
    @MainActor
    final class Coordinator {
        let service: CameraRecorderService
        weak var previewLayer: AVCaptureVideoPreviewLayer?

        init(service: CameraRecorderService) {
            self.service = service
        }
    }
}

/// Layer-backed view whose only content is the camera preview layer. The
/// video fills the view and clips to its bounds, so callers can apply rounded
/// corners or a circle mask with `.clipShape`.
final class CameraPreviewLayerView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()
    private var mirrored = false

    init(session: AVCaptureSession, mirrored: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor.black.cgColor
        previewLayer.session = session
        self.mirrored = mirrored
        layer?.addSublayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CameraPreviewLayerView is created in code only.")
    }

    override var isOpaque: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
        // The layer connection only exists once the session has a video input
        // and the layer is in a window, so retry mirroring on every layout.
        applyMirroringIfPossible()
    }

    func attach(session: AVCaptureSession) {
        if previewLayer.session !== session {
            previewLayer.session = session
        }
        applyMirroringIfPossible()
    }

    func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
        applyMirroringIfPossible()
    }

    func detach() {
        previewLayer.session = nil
    }

    private func applyMirroringIfPossible() {
        guard let connection = previewLayer.connection,
              connection.isVideoMirroringSupported
        else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }
}
