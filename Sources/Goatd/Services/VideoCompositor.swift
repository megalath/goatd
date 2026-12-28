import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import GoatdCore

/// Configuration for the circular camera bubble burned into screen recordings.
struct CameraBubbleConfiguration: Equatable, Sendable {
    var position: CameraBubblePosition
    var diameterFraction: Double
    var mirrorCamera: Bool
    var marginFraction: Double = 0.035
}

/// Geometry of one source video track. Custom compositors receive raw pixel
/// buffers, so the track's preferred transform travels with the instruction.
struct VideoSourceGeometry: Equatable, Sendable {
    var naturalSize: CGSize
    var preferredTransform: CGAffineTransform
}

/// One export instruction for a screen recording. It optionally crops the
/// captured display before scaling and optionally draws a circular camera
/// bubble. Crop and bubble rectangles use a top-left pixel origin; the
/// compositor converts them to Core Image's bottom-left coordinate space.
final class ScreenCompositeInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?
    let screenGeometry: VideoSourceGeometry
    let cameraGeometry: VideoSourceGeometry?
    let cropRectInScreenPixels: CGRect?
    let renderSize: CGSize
    let bubbleRect: CGRect?
    let mirrorCamera: Bool
    let borderWidth: CGFloat

    init(
        timeRange: CMTimeRange,
        screenTrackID: CMPersistentTrackID,
        cameraTrackID: CMPersistentTrackID?,
        screenGeometry: VideoSourceGeometry,
        cameraGeometry: VideoSourceGeometry?,
        cropRectInScreenPixels: CGRect?,
        renderSize: CGSize,
        bubbleRect: CGRect?,
        mirrorCamera: Bool
    ) {
        self.timeRange = timeRange
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        self.screenGeometry = screenGeometry
        self.cameraGeometry = cameraGeometry
        self.cropRectInScreenPixels = cropRectInScreenPixels
        self.renderSize = renderSize
        self.bubbleRect = bubbleRect
        self.mirrorCamera = mirrorCamera
        self.borderWidth = max(2, ((bubbleRect?.width ?? 0) * 0.018).rounded())

        var ids: [NSNumber] = [NSNumber(value: screenTrackID)]
        if let cameraTrackID {
            ids.append(NSNumber(value: cameraTrackID))
        }
        self.requiredSourceTrackIDs = ids
        super.init()
    }
}

/// Renders screen frames through Core Image: crops the selected area, scales
/// to the target size, and clips a centered square camera frame into a circle
/// with a white ring. Audio tracks stay untouched in the composition so the
/// screen's mixed microphone and system sound survives export.
final class ScreenCompositeCompositor: NSObject, AVVideoCompositing {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let maskLock = NSLock()
    private var maskCache: [Int: (disk: CIImage, ring: CIImage)] = [:]

    var sourcePixelBufferAttributes: [String: Any]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
    }

    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func cancelAllPendingVideoCompositionRequests() {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? ScreenCompositeInstruction else {
            request.finish(with: NSError(
                domain: "com.goatd.video",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing screen composition instruction."]
            ))
            return
        }

        guard let destination = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(
                domain: "com.goatd.video",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not allocate an output video frame."]
            ))
            return
        }

        let outputRect = CGRect(origin: .zero, size: instruction.renderSize)
        let screenImage = makeScreenImage(
            buffer: request.sourceFrame(byTrackID: instruction.screenTrackID),
            instruction: instruction,
            outputRect: outputRect
        )

        var finalImage = screenImage
        if let cameraTrackID = instruction.cameraTrackID,
           let bubbleRect = instruction.bubbleRect,
           let cameraGeometry = instruction.cameraGeometry,
           let cameraBuffer = request.sourceFrame(byTrackID: cameraTrackID),
           let cameraImage = makeCameraImage(
               buffer: cameraBuffer,
               geometry: cameraGeometry,
               bubbleTopLeftRect: bubbleRect,
               renderHeight: instruction.renderSize.height,
               mirror: instruction.mirrorCamera
           ) {
            finalImage = applyBubble(
                cameraImage,
                over: screenImage,
                bubbleTopLeftRect: bubbleRect,
                borderWidth: instruction.borderWidth,
                outputRect: outputRect
            )
        }

        ciContext.render(finalImage, to: destination, bounds: outputRect, colorSpace: colorSpace)
        request.finish(withComposedVideoFrame: destination)
    }

    // MARK: - Screen frame

    private func makeScreenImage(
        buffer: CVPixelBuffer?,
        instruction: ScreenCompositeInstruction,
        outputRect: CGRect
    ) -> CIImage {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: outputRect)
        guard let buffer else { return black }

        var image = CIImage(cvPixelBuffer: buffer).transformed(by: instruction.screenGeometry.preferredTransform)
        let oriented = image.extent
        guard oriented.width > 0, oriented.height > 0 else { return black }
        image = image
            .transformed(by: CGAffineTransform(translationX: -oriented.minX, y: -oriented.minY))
            .cropped(to: CGRect(origin: .zero, size: oriented.size))

        if let cropTopLeft = instruction.cropRectInScreenPixels {
            let clamped = cropTopLeft.intersection(CGRect(origin: .zero, size: oriented.size))
            guard clamped.width > 0, clamped.height > 0 else { return black }
            // Top-left crop -> Core Image's bottom-left crop.
            let ciCrop = CGRect(
                x: clamped.minX,
                y: oriented.height - clamped.maxY,
                width: clamped.width,
                height: clamped.height
            )
            image = image
                .cropped(to: ciCrop)
                .transformed(by: CGAffineTransform(translationX: -ciCrop.minX, y: -ciCrop.minY))
        }

        let croppedSize = image.extent.size
        guard croppedSize.width > 0, croppedSize.height > 0 else { return black }
        return image
            .transformed(by: CGAffineTransform(
                scaleX: outputRect.width / croppedSize.width,
                y: outputRect.height / croppedSize.height
            ))
            .cropped(to: outputRect)
    }

    // MARK: - Camera bubble

    private func makeCameraImage(
        buffer: CVPixelBuffer,
        geometry: VideoSourceGeometry,
        bubbleTopLeftRect: CGRect,
        renderHeight: CGFloat,
        mirror: Bool
    ) -> CIImage? {
        var image = CIImage(cvPixelBuffer: buffer).transformed(by: geometry.preferredTransform)
        let oriented = image.extent
        guard oriented.width > 0, oriented.height > 0 else { return nil }
        image = image
            .transformed(by: CGAffineTransform(translationX: -oriented.minX, y: -oriented.minY))
            .cropped(to: CGRect(origin: .zero, size: oriented.size))

        // Aspect-fill the camera frame into a centered square.
        let side = min(image.extent.width, image.extent.height)
        guard side > 0 else { return nil }
        let square = CGRect(
            x: (image.extent.width - side) / 2,
            y: (image.extent.height - side) / 2,
            width: side,
            height: side
        )
        let bubble = bubbleRectInImageCoordinates(bubbleTopLeftRect, renderHeight: renderHeight)

        var result = image
            .cropped(to: square)
            .transformed(by: CGAffineTransform(translationX: -square.minX, y: -square.minY))
            .transformed(by: CGAffineTransform(
                scaleX: bubble.width / side,
                y: bubble.height / side
            ))
            .transformed(by: CGAffineTransform(translationX: bubble.minX, y: bubble.minY))

        if mirror {
            // Horizontal mirror around the bubble's vertical centerline.
            result = result.transformed(by: CGAffineTransform(
                a: -1, b: 0, c: 0, d: 1, tx: 2 * bubble.midX, ty: 0
            ))
        }
        return result
    }

    /// Converts a top-left rect in output pixels to Core Image's bottom-left
    /// coordinate space.
    private func bubbleRectInImageCoordinates(_ topLeft: CGRect, renderHeight: CGFloat) -> CGRect {
        CGRect(
            x: topLeft.minX,
            y: renderHeight - topLeft.maxY,
            width: topLeft.width,
            height: topLeft.height
        )
    }

    private func applyBubble(
        _ cameraImage: CIImage,
        over background: CIImage,
        bubbleTopLeftRect: CGRect,
        borderWidth: CGFloat,
        outputRect: CGRect
    ) -> CIImage {
        let bubble = bubbleRectInImageCoordinates(bubbleTopLeftRect, renderHeight: outputRect.height)
        let diameter = max(2, Int(bubble.width.rounded()))
        let border = max(2, min(Int(borderWidth.rounded()), diameter / 4))
        guard let masks = masks(diameter: diameter, ringWidth: border) else {
            return background
        }

        let scale = CGAffineTransform(
            a: bubble.width / masks.disk.extent.width,
            b: 0,
            c: 0,
            d: bubble.height / masks.disk.extent.height,
            tx: bubble.minX,
            ty: bubble.minY
        )
        let diskMask = masks.disk.transformed(by: scale)
        let ringMask = masks.ring.transformed(by: scale)

        let clippedCamera = cameraImage.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: diskMask,
        ])
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.94)).cropped(to: outputRect)
        return white.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: clippedCamera,
            kCIInputMaskImageKey: ringMask,
        ]).cropped(to: outputRect)
    }

    private func masks(diameter: Int, ringWidth: Int) -> (disk: CIImage, ring: CIImage)? {
        maskLock.lock()
        defer { maskLock.unlock() }

        let cacheKey = diameter &* 10_000 &+ ringWidth
        if let cached = maskCache[cacheKey] {
            return cached
        }

        func render(_ draw: (CGContext) -> Void) -> CIImage? {
            guard let context = CGContext(
                data: nil,
                width: diameter,
                height: diameter,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return nil }
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: diameter, height: diameter))
            context.setShouldAntialias(true)
            draw(context)
            return context.makeImage().map { CIImage(cgImage: $0) }
        }

        let fullRect = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        guard let disk = render({ context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: fullRect)
        }) else { return nil }

        guard let ring = render({ context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: fullRect)
            let inner = fullRect.insetBy(dx: CGFloat(ringWidth), dy: CGFloat(ringWidth))
            if inner.width > 0, inner.height > 0 {
                context.setFillColor(gray: 0, alpha: 1)
                context.fillEllipse(in: inner)
            }
        }) else { return nil }

        let pair = (disk: disk, ring: ring)
        maskCache[cacheKey] = pair
        return pair
    }
}

/// Export helpers used by the recording coordinator.
enum VideoCompositor {
    /// Composes a screen recording with an optional area crop and/or camera
    /// bubble into a new MP4. The screen's audio tracks are copied unchanged.
    ///
    /// - Parameters:
    ///   - cropRectInScreenPixels: Top-left crop in the captured video's pixel
    ///     space (after orientation). nil keeps the full captured frame.
    ///   - outputSize: Final render size in pixels. nil uses the un-cropped
    ///     oriented capture size.
    ///   - bubble: Camera bubble configuration; required when cameraURL is set.
    static func exportScreenRecording(
        screenURL: URL,
        cameraURL: URL?,
        outputURL: URL,
        cropRectInScreenPixels: CGRect? = nil,
        outputSize: CGSize? = nil,
        bubble: CameraBubbleConfiguration? = nil,
        frameRate: Int
    ) async throws {
        let screenAsset = AVURLAsset(url: screenURL)
        let screenVideoTracks = try await screenAsset.loadTracks(withMediaType: .video)
        guard let screenVideoTrack = screenVideoTracks.first else {
            throw GoatdError.exportFailed("The screen recording has no video track.")
        }

        let screenDuration = try await screenAsset.load(.duration)
        guard screenDuration.isValid, screenDuration > .zero else {
            throw GoatdError.exportFailed("The screen recording is empty.")
        }

        let screenNaturalSize = try await screenVideoTrack.load(.naturalSize)
        let screenTransform = try await screenVideoTrack.load(.preferredTransform)
        let orientedRect = CGRect(origin: .zero, size: screenNaturalSize).applying(screenTransform)
        let orientedSize = CGSize(width: abs(orientedRect.width), height: abs(orientedRect.height))
        guard orientedSize.width > 1, orientedSize.height > 1 else {
            throw GoatdError.exportFailed("The screen recording has an invalid size.")
        }

        let renderSize = evenSize(outputSize ?? orientedSize)

        let composition = AVMutableComposition()
        guard let compositionScreen = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw GoatdError.exportFailed("Could not create the output video track.")
        }
        try compositionScreen.insertTimeRange(
            CMTimeRange(start: .zero, duration: screenDuration),
            of: screenVideoTrack,
            at: .zero
        )
        compositionScreen.preferredTransform = .identity

        var cameraTrackID: CMPersistentTrackID?
        var cameraGeometry: VideoSourceGeometry?
        if let cameraURL {
            let cameraAsset = AVURLAsset(url: cameraURL)
            let cameraVideoTracks = try await cameraAsset.loadTracks(withMediaType: .video)
            guard let cameraVideoTrack = cameraVideoTracks.first else {
                throw GoatdError.exportFailed("The camera recording has no video track.")
            }
            let cameraDuration = try await cameraAsset.load(.duration)
            let usableDuration = CMTimeMinimum(cameraDuration, screenDuration)
            guard usableDuration > .zero else {
                throw GoatdError.exportFailed("The camera recording is empty.")
            }
            guard let compositionCamera = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw GoatdError.exportFailed("Could not create the camera video track.")
            }
            try compositionCamera.insertTimeRange(
                CMTimeRange(start: .zero, duration: usableDuration),
                of: cameraVideoTrack,
                at: .zero
            )
            compositionCamera.preferredTransform = .identity
            cameraTrackID = compositionCamera.trackID
            cameraGeometry = VideoSourceGeometry(
                naturalSize: try await cameraVideoTrack.load(.naturalSize),
                preferredTransform: try await cameraVideoTrack.load(.preferredTransform)
            )
            if bubble == nil {
                throw GoatdError.exportFailed("A camera bubble position is required when composing camera video.")
            }
        }

        // Preserve every screen audio track (a mixed mic/system track on macOS
        // 27, or separate tracks on systems that keep them apart).
        let screenAudioTracks = try await screenAsset.loadTracks(withMediaType: .audio)
        for sourceTrack in screenAudioTracks {
            let sourceRange = try await sourceTrack.load(.timeRange)
            let usable = CMTimeMinimum(sourceRange.duration, screenDuration)
            guard usable > .zero,
                  let audioTrack = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  )
            else { continue }
            try audioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: usable),
                of: sourceTrack,
                at: .zero
            )
        }

        var bubbleRect: CGRect?
        if let bubble {
            bubbleRect = CameraBubbleLayout.rect(
                in: renderSize,
                position: bubble.position,
                diameterFraction: bubble.diameterFraction,
                marginFraction: bubble.marginFraction
            )
        }

        let instruction = ScreenCompositeInstruction(
            timeRange: CMTimeRange(start: .zero, duration: screenDuration),
            screenTrackID: compositionScreen.trackID,
            cameraTrackID: cameraTrackID,
            screenGeometry: VideoSourceGeometry(naturalSize: screenNaturalSize, preferredTransform: screenTransform),
            cameraGeometry: cameraGeometry,
            cropRectInScreenPixels: cropRectInScreenPixels,
            renderSize: renderSize,
            bubbleRect: bubbleRect,
            mirrorCamera: bubble?.mirrorCamera ?? false
        )

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate)))
        videoComposition.customVideoCompositorClass = ScreenCompositeCompositor.self
        videoComposition.instructions = [instruction]

        try removeIfExists(outputURL)

        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw GoatdError.exportFailed("No compatible video export preset is available.")
        }
        session.videoComposition = videoComposition
        session.timeRange = CMTimeRange(start: .zero, duration: screenDuration)
        session.shouldOptimizeForNetworkUse = true

        do {
            try await session.export(to: outputURL, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw GoatdError.exportFailed(error.localizedDescription)
        }
    }

    /// Converts a camera-only QuickTime recording into an MP4. Passthrough is
    /// tried first because the camera already records H.264/AAC; if the
    /// container rejects the streams, a full re-encode is used as fallback.
    static func exportCameraRecording(from sourceURL: URL, to destinationURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        try removeIfExists(destinationURL)

        var lastError: Error?
        if let passthrough = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) {
            do {
                try await passthrough.export(to: destinationURL, as: .mp4)
                return
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        guard let full = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            let detail = lastError?.localizedDescription ?? "No compatible camera export preset is available."
            throw GoatdError.exportFailed(detail)
        }
        full.shouldOptimizeForNetworkUse = true
        do {
            try await full.export(to: destinationURL, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw GoatdError.exportFailed(error.localizedDescription)
        }
    }

    private static func evenSize(_ size: CGSize) -> CGSize {
        CGSize(width: CGFloat(evenDimension(size.width)), height: CGFloat(evenDimension(size.height)))
    }

    private static func evenDimension(_ value: CGFloat) -> Int {
        let rounded = max(2, Int(value.rounded()))
        return rounded.isMultiple(of: 2) ? rounded : rounded + 1
    }

    private static func removeIfExists(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw GoatdError.exportFailed("Could not replace \(url.lastPathComponent).")
            }
        }
    }
}
