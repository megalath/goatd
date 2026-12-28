import AppKit
import GoatdCore
import ScreenCaptureKit
import SwiftUI

/// Captures a page taller than the screen by joining frames while it scrolls.
///
/// Used by the scrolling flow after the user picks an area. By default the user
/// scrolls and Goatd watches, which works in any app with no extra permission.
/// Automatic scrolling sends synthetic scroll events, which macOS only allows
/// with Accessibility, so it is a button rather than a requirement.
@MainActor
final class ScrollCaptureController: ObservableObject {
    enum Guidance: Equatable {
        case scroll
        case tooFast
        case automatic
        case finishing
    }

    /// Taller images are slow to edit and most apps refuse to open them.
    private static let maximumHeight = 30_000
    /// 400 MB once decoded. Wide areas reach this before the height limit.
    private static let maximumPixels = 100_000_000

    @Published private(set) var guidance: Guidance = .scroll
    @Published private(set) var capturedHeight = 0

    private let region: RegionSelection
    private let screenFrame: CGRect
    private var panels: [NSPanel] = []
    private var loop: Task<Void, Never>?
    private var isDone = false
    private var isAutomatic = false
    /// Frames in a row that showed nothing new.
    private var stalled = 0
    private var completion: ((Result<CGImage, Error>) -> Void)?

    init(region: RegionSelection, screenFrame: CGRect) {
        self.region = region
        self.screenFrame = screenFrame
    }

    /// The selected rectangle in Cocoa global coordinates.
    private var globalRect: CGRect {
        let rect = region.rectInDisplay
        return CGRect(x: screenFrame.minX + rect.minX, y: screenFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    func start(completion: @escaping (Result<CGImage, Error>) -> Void) {
        self.completion = completion
        showPanels()
        loop = Task { [weak self] in await self?.run() }
    }

    func finish() {
        isDone = true
        guidance = .finishing
    }

    func cancel() { complete(.failure(GoatdError.cancelled)) }

    func scrollAutomatically() {
        guard AXIsProcessTrusted() else {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            return
        }
        isAutomatic = true
        stalled = 0
        guidance = .automatic
        // Scroll events go to the window under the pointer.
        CGWarpMouseCursorPosition(eventPoint)
    }

    // MARK: Capture loop

    private func run() async {
        let joiner = FrameJoiner()
        do {
            // Panels must be on screen before the filter is built, or they
            // would not be on its exclusion list.
            try await Task.sleep(for: .milliseconds(120))
            let filter = try await ScreenCapturer.filterExcludingOwnWindows(display: region.displayID)
            var step = region.rectInDisplay.height * 0.6
            stalled = 0
            var missed = 0
            var isFull = false

            while !isDone, !Task.isCancelled {
                let image = try await ScreenCapturer.capture(filter: filter, region: region.rectInDisplay, includeCursor: false)
                let (outcome, height) = await joiner.add(image)
                guard completion != nil else { return }
                capturedHeight = height
                if height >= Self.maximumHeight || height * image.width >= Self.maximumPixels {
                    isFull = true
                    break
                }

                switch outcome {
                case .appended:
                    stalled = 0
                    missed = 0
                    if guidance == .tooFast { guidance = .scroll }
                case .unchanged:
                    stalled += 1
                case .noOverlap:
                    missed += 1
                    if !isAutomatic { guidance = .tooFast }
                }

                guard isAutomatic else {
                    // Check less often while the page is not moving.
                    try await Task.sleep(for: .milliseconds(stalled > 15 ? 180 : 60))
                    continue
                }
                // Three still frames in a row means the page has ended.
                if stalled >= 3 || missed >= 5 { break }
                if missed > 0 {
                    // Went past the overlap: back up part of the way.
                    step = max(40, step / 2)
                    scroll(by: -step)
                } else {
                    scroll(by: step)
                }
                try await Task.sleep(for: .milliseconds(320))
            }
            guidance = .finishing
            guard let image = await joiner.finish() else {
                throw GoatdError.captureFailed("The scrolling capture could not be assembled.")
            }
            complete(.success(image))
            if isFull { FloatingHUD.show("Stopped at the size limit", symbol: "arrow.down.to.line", duration: 3.5) }
        } catch is CancellationError {
            complete(.failure(GoatdError.cancelled))
        } catch {
            complete(.failure(error))
        }
    }

    /// Center of the region in the top-left global space CGEvent uses.
    private var eventPoint: CGPoint {
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? screenFrame.height
        return CGPoint(x: globalRect.midX, y: primaryHeight - globalRect.midY)
    }

    private func scroll(by points: CGFloat) {
        let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: Int32(-points.rounded()), wheel2: 0, wheel3: 0
        )
        event?.location = eventPoint
        event?.post(tap: .cghidEventTap)
    }

    private func complete(_ result: Result<CGImage, Error>) {
        guard let completion else { return }
        self.completion = nil
        loop?.cancel()
        loop = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        completion(result)
    }

    // MARK: Panels

    private func showPanels() {
        let border = Self.panel(frame: globalRect.insetBy(dx: -4, dy: -4))
        border.ignoresMouseEvents = true
        border.contentView = NSHostingView(rootView: ScrollCaptureBorder())

        let controls = NSHostingView(rootView: ScrollCaptureControls(controller: self))
        let size = CGSize(width: 440, height: 48)
        let visible = NSScreen.screens.first { $0.frame == screenFrame }?.visibleFrame ?? screenFrame
        // Below the area if it fits, then above, then over its bottom edge.
        var y = globalRect.minY - size.height - 14
        if y < visible.minY { y = globalRect.maxY + 14 }
        if y + size.height > visible.maxY { y = globalRect.minY + 14 }
        let x = min(max(globalRect.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let bar = Self.panel(frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
        bar.contentView = controls
        bar.onKey = { [weak self] keyCode in
            switch keyCode {
            case 53: self?.cancel()
            case 36, 76: self?.finish()
            default: return false
            }
            return true
        }
        panels = [border, bar]
        border.orderFrontRegardless()
        bar.orderFrontRegardless()
        bar.makeKey()
    }

    private static func panel(frame: CGRect) -> KeyPanel {
        let panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private final class KeyPanel: NSPanel {
        var onKey: ((UInt16) -> Bool)?
        override var canBecomeKey: Bool { onKey != nil }
        override func keyDown(with event: NSEvent) {
            if onKey?(event.keyCode) != true { super.keyDown(with: event) }
        }
    }
}

/// Runs the stitcher off the main thread. Only the new rows of each frame are
/// copied, so a long capture does not keep every full frame in memory.
private actor FrameJoiner {
    private var stitcher = ScrollStitcher()
    private var pieces: [CGImage] = []
    private var used = 0
    private var frames: [Int: CGImage] = [:]
    private var next = 0

    func add(_ image: CGImage) -> (ScrollStitcher.Outcome, Int) {
        guard let buffer = PixelBuffer(image: image) else { return (.noOverlap, stitcher.totalHeight) }
        frames[next] = image
        let outcome = stitcher.add(buffer, frame: next)
        next += 1
        collect(stitcher.slices)
        let live = stitcher.liveFrames
        frames = frames.filter { live.contains($0.key) && $0.key >= (live.max() ?? 0) }
        return (outcome, stitcher.totalHeight)
    }

    func finish() -> CGImage? {
        collect(stitcher.finish())
        let height = pieces.reduce(0) { $0 + $1.height }
        guard height > 0, let context = Self.context(width: stitcher.width, height: height) else { return nil }
        var top = 0
        for piece in pieces {
            context.draw(piece, in: CGRect(x: 0, y: height - top - piece.height, width: piece.width, height: piece.height))
            top += piece.height
        }
        return context.makeImage()
    }

    private func collect(_ slices: [ScrollStitcher.Slice]) {
        for slice in slices.dropFirst(used) {
            let rows = CGRect(x: 0, y: slice.rows.lowerBound, width: stitcher.width, height: slice.rows.count)
            // Cropping directly detaches only if we draw; drawing into a new context
            // ensures the backing store of the full frame can be released.
            guard let frame = frames[slice.frame],
                  let context = Self.context(width: stitcher.width, height: slice.rows.count)
            else { continue }
            // Draw the slice directly without creating an intermediate cropped CGImage.
            let sourceRect = CGRect(x: 0, y: -(frame.height - Int(rows.maxY)), width: frame.width, height: frame.height)
            context.draw(frame, in: sourceRect)
            if let copy = context.makeImage() { pieces.append(copy) }
        }
        used = slices.count
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}

private struct ScrollCaptureBorder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(.white, lineWidth: 2)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.6), lineWidth: 1))
    }
}

private struct ScrollCaptureControls: View {
    @ObservedObject var controller: ScrollCaptureController

    private var message: String {
        switch controller.guidance {
        case .scroll: "Scroll down slowly"
        case .tooFast: "Too fast. Scroll back up a little"
        case .automatic: "Scrolling…"
        case .finishing: "Joining…"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(message)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text("\(controller.capturedHeight) px tall")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            Button("Auto-scroll") { controller.scrollAutomatically() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(controller.guidance == .automatic || controller.guidance == .finishing)
            Button("Cancel") { controller.cancel() }
                .buttonStyle(SecondaryButtonStyle())
            Button("Done") { controller.finish() }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 12)
        .frame(width: 440, height: 48)
        .background(Color(white: 0.1).opacity(0.96), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}
