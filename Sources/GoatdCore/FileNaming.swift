import Foundation

/// Where Goatd stores generated media by default. Both folders are plain
/// user-visible directories so captures can be found in Finder without Goatd.
public enum CaptureFolders {
    public static var defaultScreenshots: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("Screenshots", isDirectory: true) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures/Screenshots", isDirectory: true)
    }

    public static var defaultRecordings: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("Goatd", isDirectory: true) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies/Goatd", isDirectory: true)
    }

    @discardableResult
    public static func ensureDirectory(_ url: URL, fileManager: FileManager = .default) throws -> URL {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Stable, Finder-friendly names for captures. Timestamps use dots in the
/// time component so names sort naturally and remain valid on every filesystem.
public enum CaptureFileNaming {
    public static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }

    public static func screenshotURL(
        in folder: URL,
        date: Date = Date(),
        timeZone: TimeZone = .current,
        fileExtension: String = "png"
    ) -> URL {
        folder.appendingPathComponent("Goatd Screenshot \(timestamp(date, timeZone: timeZone)).\(fileExtension)")
    }

    public static func recordingURL(
        in folder: URL,
        prefix: String = "Goatd Recording",
        date: Date = Date(),
        timeZone: TimeZone = .current,
        fileExtension: String = "mp4"
    ) -> URL {
        folder.appendingPathComponent("\(prefix) \(timestamp(date, timeZone: timeZone)).\(fileExtension)")
    }

    /// Returns `preferred` if nothing exists there, otherwise appends `-2`,
    /// `-3`, ... before the extension. This avoids overwriting an earlier
    /// capture made in the same second.
    public static func uniqueURL(
        _ preferred: URL,
        fileManager: FileManager = .default
    ) -> URL {
        guard fileManager.fileExists(atPath: preferred.path) else { return preferred }
        let directory = preferred.deletingLastPathComponent()
        let base = preferred.deletingPathExtension().lastPathComponent
        let ext = preferred.pathExtension
        var index = 2
        while true {
            let candidate = directory
                .appendingPathComponent("\(base)-\(index)")
                .appendingPathExtension(ext)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}

/// Display strings shared by the recorder HUD, library rows and menu bar.
public enum DurationFormat {
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func compact(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        let secs = total % 60
        if minutes < 60 {
            return secs == 0 ? "\(minutes)m" : "\(minutes)m \(secs)s"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes == 0 ? "\(hours)h" : "\(hours)h \(remMinutes)m"
    }
}
