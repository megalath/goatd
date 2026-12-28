import AppKit
import AVFoundation
import Combine
import Foundation
import ImageIO
import GoatdCore

/// Filter chips above the library grid.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case recordings
    case screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .recordings: "Recordings"
        case .screenshots: "Screenshots"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .recordings: "film"
        case .screenshots: "photo"
        }
    }
}

/// One file in the library. Built off the main actor from directory
/// attributes, plus lightweight metadata (video duration, image pixel size).
struct LibraryItem: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case recording
        case screenshot
    }

    var id: URL { url }
    let url: URL
    let name: String
    let kind: Kind
    let modified: Date
    let byteSize: Int64
    let duration: TimeInterval?
    let pixelSize: CGSize?

    var isRecording: Bool { kind == .recording }

    var byteSizeText: String {
        ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }
}

/// Lists and thumbnails everything Goatd has saved. Scanning, duration
/// probing and thumbnail generation run off the main actor; results are
/// published back on the main actor so the grid stays responsive even with
/// dozens of 1080p recordings in the folder.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var thumbnails: [URL: NSImage] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var lastScanDate: Date?
    @Published var filter: LibraryFilter = .all
    @Published var searchText = ""

    private var scanTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var scanKey = ""

    private nonisolated static let recordingExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private nonisolated static let screenshotExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff"]

    var filteredItems: [LibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            switch filter {
            case .all: break
            case .recordings: if !item.isRecording { return false }
            case .screenshots: if item.isRecording { return false }
            }
            guard !query.isEmpty else { return true }
            return item.name.lowercased().contains(query)
        }
    }

    var recordingCount: Int { items.filter(\.isRecording).count }
    var screenshotCount: Int { items.filter { !$0.isRecording }.count }

    func thumbnail(for url: URL) -> NSImage? {
        thumbnails[url]
    }

    /// Rescans both capture folders. A scan with the same paths is skipped
    /// unless `force` is set, so page switches are instant; captures and
    /// folder changes pass `force: true`.
    func refresh(recordingsFolder: URL, screenshotsFolder: URL, force: Bool = false) {
        let key = recordingsFolder.path + "|" + screenshotsFolder.path
        if !force, key == scanKey, scanTask != nil {
            return
        }
        scanKey = key

        scanTask?.cancel()
        thumbnailTask?.cancel()
        isLoading = true
        let recordings = recordingsFolder
        let screenshots = screenshotsFolder

        scanTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) {
                await Self.scan(recordingsFolder: recordings, screenshotsFolder: screenshots)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.apply(scanned)
        }
    }

    /// Applies a fresh scan: swaps the item list and requests thumbnails for
    /// anything new while dropping cached thumbnails for files that vanished.
    private func apply(_ scanned: [LibraryItem]) {
        items = scanned
        isLoading = false
        lastScanDate = Date()

        let liveURLs = Set(scanned.map(\.url))
        thumbnails = thumbnails.filter { liveURLs.contains($0.key) }

        let missing = scanned.filter { thumbnails[$0.url] == nil }
        guard !missing.isEmpty else { return }

        // Generate thumbnails with bounded concurrency (max 3) so dozens of
        // 1080p videos don't spike CPU/memory at once.
        thumbnailTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: (URL, CGImage?).self) { group in
                var iterator = missing.makeIterator()
                for _ in 0..<3 {
                    if let item = iterator.next() {
                        group.addTask {
                            let img = await Self.makeThumbnail(url: item.url, isRecording: item.isRecording, duration: item.duration)
                            return (item.url, img)
                        }
                    }
                }
                for await (url, cgImage) in group {
                    if Task.isCancelled { break }
                    if let cgImage {
                        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                        await MainActor.run { [weak self] in
                            self?.thumbnails[url] = nsImage
                        }
                    }
                    if let nextItem = iterator.next(), !Task.isCancelled {
                        group.addTask {
                            let img = await Self.makeThumbnail(url: nextItem.url, isRecording: nextItem.isRecording, duration: nextItem.duration)
                            return (nextItem.url, img)
                        }
                    }
                }
            }
        }
    }

    /// Moves files to the Trash, so a mis-click can be undone.
    func trash(_ targets: [LibraryItem]) -> (items: [Trash.Item], failed: Int) {
        var trashed: [Trash.Item] = []
        for item in targets {
            do {
                trashed.append(try Trash.move(item.url))
                thumbnails[item.url] = nil
            } catch {
                NSLog("Goatd: could not trash \(item.url.path): \(error.localizedDescription)")
            }
        }
        let gone = Set(trashed.map(\.original))
        items.removeAll { gone.contains($0.url) }
        return (trashed, targets.count - trashed.count)
    }

    // MARK: - Off-main work

    private nonisolated static func scan(recordingsFolder: URL, screenshotsFolder: URL) async -> [LibraryItem] {
        async let recordings = scanFolder(recordingsFolder, kind: .recording)
        async let screenshots = scanFolder(screenshotsFolder, kind: .screenshot)
        var found = await recordings + screenshots
        found.sort { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return found
    }

    private nonisolated static func scanFolder(_ folder: URL, kind: LibraryItem.Kind) async -> [LibraryItem] {
        let allowed = kind == .recording ? recordingExtensions : screenshotExtensions
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )) ?? []

        var results: [LibraryItem] = []
        results.reserveCapacity(urls.count)
        for url in urls {
            guard allowed.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile != false else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            var duration: TimeInterval?
            var pixelSize: CGSize?
            if kind == .recording {
                duration = await probeDuration(url)
            } else {
                pixelSize = probePixelSize(url)
            }
            results.append(LibraryItem(
                url: url,
                name: url.lastPathComponent,
                kind: kind,
                modified: modified,
                byteSize: size,
                duration: duration,
                pixelSize: pixelSize
            ))
        }
        return results
    }

    private nonisolated static func probeDuration(_ url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        guard let time = try? await asset.load(.duration) else { return nil }
        let seconds = time.seconds
        if seconds.isFinite, seconds > 0 { return seconds }
        return nil
    }

    private nonisolated static func probePixelSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else { return nil }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    private nonisolated static func makeThumbnail(url: URL, isRecording: Bool, duration: TimeInterval?) async -> CGImage? {
        if isRecording {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 400)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
            let seconds = max(0, min((duration ?? 2) * 0.25, 2.0))
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                return result.image
            }
            // Generators occasionally fail at a requested time on short or
            // variable-frame-rate clips; a zero-time frame still gives a poster.
            if let fallback = try? await generator.image(at: .zero) {
                return fallback.image
            }
            return nil
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension LibraryItem.Kind {
    var symbol: String {
        switch self {
        case .recording: "film"
        case .screenshot: "photo"
        }
    }
}
