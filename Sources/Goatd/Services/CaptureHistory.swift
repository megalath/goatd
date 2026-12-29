import AppKit
import GoatdCore
import ImageIO

/// Keeps recent captures on disk with their original pixels and their marks.
///
/// The coordinator adds every capture here, the editor writes each change, and
/// the Screenshots page and shortcuts reopen from it. It exists so that closing
/// the editor never needs a "save changes?" question and a mistake can be fixed
/// the next day. Nothing expires and there is no limit on how many are kept.
///
/// One folder per capture, readable only by this user: captures routinely show
/// private data, including the pixels under a redaction. Files are written on
/// one serial queue, so a slow PNG never blocks drawing and writes stay in order.
@MainActor
final class CaptureHistory: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let createdAt: Date
        /// Grows with each saved change, so views know to draw the thumbnail again.
        var revision = 0
    }

    struct Record: Codable {
        var id: UUID
        var createdAt: Date
        var document: EditorDocument
        /// Last file written by Save, so saving again updates the same file.
        var savedPath: String?
    }

    @Published private(set) var entries: [Entry] = []

    private let root: URL
    private let queue = DispatchQueue(label: "app.goatd.history", qos: .utility)
    /// Images already on disk. They never change under a name, so each is written once.
    private var written: [UUID: Set<String>] = [:]
    private var openIDs: Set<UUID> = []
    /// Read from disk when shown. History only grows, so holding every thumbnail
    /// would slow the launch and keep using more memory.
    private let thumbnails: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    init(root: URL? = nil) {
        self.root = root ?? PreferenceStore().fileURL.deletingLastPathComponent()
            .appendingPathComponent("History", isDirectory: true)
        entries = Self.scan(self.root)
    }

    // MARK: Reading

    func load(_ id: UUID) throws -> (record: Record, images: [String: CGImage]) {
        // Wait for pending writes, or a capture reopened right after closing
        // could miss its last change.
        queue.sync {}
        let folder = folder(id)
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: folder.appendingPathComponent("document.json")))
        var images: [String: CGImage] = [:]
        for name in record.document.imageNames {
            guard let image = ImageFile.read(folder.appendingPathComponent("\(name).png")) else {
                throw GoatdError.message("That capture's image is missing from history.")
            }
            images[name] = image
        }
        written[id] = record.document.imageNames
        return (record, images)
    }

    func thumbnail(_ id: UUID) -> NSImage? {
        if let cached = thumbnails.object(forKey: id as NSUUID) { return cached }
        guard let image = NSImage(contentsOf: folder(id).appendingPathComponent("thumbnail.png")) else { return nil }
        thumbnails.setObject(image, forKey: id as NSUUID)
        return image
    }

    // MARK: Writing

    func save(_ record: Record, images: [String: CGImage], thumbnail: CGImage?) {
        let folder = folder(record.id)
        let known = written[record.id] ?? []
        let missing = images.filter { record.document.imageNames.contains($0.key) && !known.contains($0.key) }
        written[record.id] = known.union(missing.keys)

        if let thumbnail {
            thumbnails.setObject(NSImage(cgImage: thumbnail, size: .zero), forKey: record.id as NSUUID)
        }
        if let index = entries.firstIndex(where: { $0.id == record.id }) {
            entries[index].revision += 1
        } else {
            entries.insert(Entry(id: record.id, createdAt: record.createdAt), at: 0)
        }
        queue.async {
            do {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                // Images first: a document must never name a file that is not there yet.
                for (name, image) in missing {
                    try Self.write(ImageFile.png(image, scale: record.document.scale), to: folder.appendingPathComponent("\(name).png"))
                }
                if let thumbnail {
                    try Self.write(ImageFile.png(thumbnail, scale: 1), to: folder.appendingPathComponent("thumbnail.png"))
                }
                try Self.write(JSONEncoder().encode(record), to: folder.appendingPathComponent("document.json"))
            } catch {
                // Try these images again with the next change.
                DispatchQueue.main.async { [weak self] in self?.written[record.id]?.subtract(missing.keys) }
                let message = "Could not write capture history: \(error.localizedDescription)"
                NSLog("Goatd: \(message)")
                DispatchQueue.main.async {
                    FloatingHUD.show(message, symbol: "exclamationmark.triangle.fill", isError: true)
                }
            }
        }
    }

    func isOpen(_ id: UUID) -> Bool { openIDs.contains(id) }

    func markOpen(_ id: UUID) { openIDs.insert(id) }

    func markClosed(_ id: UUID) { openIDs.remove(id) }

    /// The only way a capture leaves history: the user deletes it. It goes to the
    /// Trash with its marks. Leaves a capture alone while its editor is open: the
    /// next change would bring half of it back.
    func trash(_ ids: [UUID]) -> (items: [Trash.Item], failed: Int) {
        // A write still waiting would create the folder again.
        flush()
        var items: [Trash.Item] = [], removed: Set<UUID> = [], failed = 0
        for id in ids where !openIDs.contains(id) {
            let folder = folder(id)
            // Without a folder there is nothing to keep, only an entry to remove.
            if FileManager.default.fileExists(atPath: folder.path) {
                do {
                    items.append(try Trash.move(folder))
                } catch {
                    NSLog("Goatd: could not trash capture \(id): \(error.localizedDescription)")
                    failed += 1
                    continue
                }
            }
            removed.insert(id)
            written[id] = nil
            thumbnails.removeObject(forKey: id as NSUUID)
        }
        entries.removeAll { removed.contains($0.id) }
        return (items, failed)
    }

    /// Shows captures that came back from the Trash, by Undo or in Finder.
    func findRestored() {
        let known = Set(entries.map(\.id))
        let restored = Self.scan(root, except: known).filter { !known.contains($0.id) }
        guard !restored.isEmpty else { return }
        entries = (entries + restored).sorted { $0.createdAt > $1.createdAt }
    }

    /// Blocks until everything is on disk. Called when the app quits.
    func flush() { queue.sync {} }

    // MARK: Files

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    nonisolated private static func write(_ data: Data?, to url: URL) throws {
        guard let data else { throw GoatdError.exportFailed("The image could not be encoded.") }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func scan(_ root: URL, except known: Set<UUID> = []) -> [Entry] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let decoder = JSONDecoder()
        return folders.compactMap { folder -> Entry? in
            guard let id = UUID(uuidString: folder.lastPathComponent), !known.contains(id) else { return nil }
            let docURL = folder.appendingPathComponent("document.json")
            let record: Record
            do {
                record = try decoder.decode(Record.self, from: Data(contentsOf: docURL))
            } catch {
                NSLog("Goatd: skipped capture \(folder.lastPathComponent) in history: \(error)")
                return nil
            }
            return Entry(id: record.id, createdAt: record.createdAt)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }
}

/// Reading and writing image files and the clipboard, shared by the editor
/// and history.
enum ImageFile {
    /// The resolution tag makes a Retina capture paste at its on-screen size
    /// instead of twice as large.
    static func data(_ image: CGImage, scale: CGFloat, type: String) -> Data? {
        // JPEG has no transparency; clear pixels would turn black.
        let image = type == "public.jpeg" ? onWhite(image) : image
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func onWhite(_ image: CGImage) -> CGImage {
        guard let context = Bitmap.context(width: image.width, height: image.height) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage() ?? image
    }

    static func png(_ image: CGImage, scale: CGFloat) -> Data? { data(image, scale: scale, type: "public.png") }

    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Pixels per point from a file's resolution tag. Untagged files are 1x.
    static func scale(of url: URL) -> CGFloat {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi >= 72
        else { return 1 }
        return CGFloat(min(4, dpi / 72))
    }

    @MainActor
    static func copy(_ image: CGImage, scale: CGFloat) -> Bool {
        guard let png = png(image, scale: scale) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    /// An image on the clipboard, or the first image file on it.
    @MainActor
    static func fromPasteboard(_ pasteboard: NSPasteboard = .general) -> (image: CGImage, scale: CGFloat)? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        if let url = urls?.first, let image = read(url) { return (image, scale(of: url)) }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard let data = pasteboard.data(forType: type), let rep = NSBitmapImageRep(data: data), let image = rep.cgImage
            else { continue }
            return (image, max(1, CGFloat(rep.pixelsWide) / max(1, rep.size.width)))
        }
        return nil
    }
}
