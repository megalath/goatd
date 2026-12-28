import CoreGraphics
import Foundation
import GoatdCore
import Vision

/// Reads text and QR codes from images with Apple's on-device Vision models.
///
/// Used by the "Copy text" shortcut and the editor's text action.
/// Recognition never leaves the Mac, which matters because screenshots often
/// contain private data.
enum TextRecognizer {
    /// Always accurate in the app. Only the editor checks change it, on virtual
    /// Macs, where the accurate model does not run.
    nonisolated(unsafe) static var level = VNRequestTextRecognitionLevel.accurate

    struct Result {
        var lines: [String]
        var codes: [String]

        /// Codes come first: when an image has one, it is usually what the user wanted.
        var combined: String { (codes + lines).joined(separator: "\n") }
        var isEmpty: Bool { lines.isEmpty && codes.isEmpty }
    }

    private static var hasWarmedUp = false

    /// Loads the text model ahead of the first use. macOS prepares it once per
    /// build of an app, which took 25 seconds when measured, so without this the
    /// first "Copy text" after an update looks frozen.
    static func warmUp() {
        guard !hasWarmedUp else { return }
        hasWarmedUp = true
        Task.detached(priority: .background) {
            // Defer slightly so launch UI & permissions finish first without contention.
            try? await Task.sleep(for: .seconds(2))
            guard let context = CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let image = context.makeImage() else { return }
            // A failure here repeats on real use, where it is shown to the user.
            _ = try? VNImageRequestHandler(cgImage: image).perform([textRequest()])
        }
    }

    static func read(_ image: CGImage) async throws -> Result {
        try await Task.detached(priority: .userInitiated) {
            let text = textRequest()
            let codes = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: image).perform([text, codes])
            return Result(
                lines: layoutLines(text.results ?? []),
                codes: (codes.results ?? []).compactMap(\.payloadStringValue)
            )
        }.value
    }

    private static func textRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        return request
    }

    /// Rebuilds visual lines. Vision returns separate fragments for text on the
    /// same row, such as table cells; a wide gap becomes a tab so a table pastes
    /// into a spreadsheet as columns.
    private static func layoutLines(_ observations: [VNRecognizedTextObservation]) -> [String] {
        struct Fragment {
            var text: String
            var box: CGRect
        }
        let fragments = observations
            .compactMap { item in
                item.topCandidates(1).first.map { Fragment(text: $0.string, box: item.boundingBox) }
            }
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.box.midY > $1.box.midY }

        var rows: [[Fragment]] = []
        for fragment in fragments {
            if let anchor = rows.last?.first,
               abs(anchor.box.midY - fragment.box.midY) < min(anchor.box.height, fragment.box.height) * 0.5 {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }
        return rows.map { row in
            let ordered = row.sorted { $0.box.minX < $1.box.minX }
            var line = ordered[0].text
            for (previous, next) in zip(ordered, ordered.dropFirst()) {
                let averageCharacter = previous.box.width / CGFloat(max(1, previous.text.count))
                line += (next.box.minX - previous.box.maxX > averageCharacter * 3 ? "\t" : " ") + next.text
            }
            return line
        }
    }
}
