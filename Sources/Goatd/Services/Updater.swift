import AppKit
import Foundation
import GoatdCore
import Security

/// Finds a newer Goatd on GitHub and replaces this one with it on one click.
///
/// Written here and not taken from Sparkle, because Goatd has no dependencies, and
/// Sparkle needs a second signing key and a feed to maintain. The Developer ID
/// signature that releases already carry proves who made a download.
@MainActor
final class Updater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(percent: Int)
        case installing
        /// Everything is ready, but a recording or capture is still running.
        case waiting
    }

    /// The newer version, or nil when this is the newest.
    @Published private(set) var available: AppRelease?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var isChecking = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var checkFailed = false

    /// Restarting now would cut something off.
    var isBusy: () -> Bool = { false }
    /// The new version is in place. Called once, to restart into it.
    var onInstalled: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }

    let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    /// macOS ties permissions to the signature, so a copy someone built themselves
    /// loses them once when it moves to a release.
    let keepsPermissions = GenuineGoatd.madeThisCopy
    private var timer: Timer?

    /// Looks now and a few times a day. The timer is hourly because it stands still
    /// while the Mac sleeps, so a longer one could be days late.
    func setAutomatic(_ automatic: Bool) {
        timer?.invalidate()
        timer = nil
        guard automatic, current != nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 300
        self.timer = timer
        checkIfDue()
    }

    private func checkIfDue() {
        guard lastCheck.map({ Date().timeIntervalSince($0) > 6 * 3600 }) ?? true else { return }
        Task { await check() }
    }

    func check() async {
        guard let current, !isChecking, phase == .idle else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            var request = URLRequest(url: AppRelease.feed)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await Self.session.data(for: request)
            try Self.requireSuccess(response)
            let release = try AppRelease(github: data)
            available = release.version > current ? release : nil
            checkFailed = false
            lastCheck = Date()
        } catch {
            // Often just offline. An update found earlier stays on offer, and the
            // next hourly look tries again.
            checkFailed = true
            NSLog("Goatd: could not check for an update: \(error)")
        }
    }

    func install() {
        guard let release = available, let current, phase == .idle else { return }
        phase = .downloading(percent: 0)
        Task {
            do {
                let app = Bundle.main.bundleURL
                try Self.requireReplaceable(app)
                let installer = try await download(release)
                defer { try? FileManager.default.removeItem(at: installer) }
                phase = .installing
                let staged = try await Task.detached(priority: .userInitiated) {
                    try StagedUpdate(installer: installer, replacing: app, newerThan: current)
                }.value
                defer { staged.discard() }
                while isBusy() {
                    phase = .waiting
                    try await Task.sleep(for: .seconds(1))
                }
                phase = .installing
                try staged.replace(app)
                // Not left to the defer, because the restart ends this process.
                staged.discard()
                onInstalled()
            } catch {
                NSLog("Goatd: the update failed: \(error)")
                phase = .idle
                onFailure(error.localizedDescription)
            }
        }
    }

    // MARK: - Download

    /// Nothing is kept: no cookies, no cache.
    private static let session = URLSession(configuration: .ephemeral)

    private func download(_ release: AppRelease) async throws -> URL {
        let progress = DownloadProgress { [weak self] percent in
            Task { @MainActor [weak self] in
                guard let self, case .downloading(let shown) = self.phase, percent > shown else { return }
                self.phase = .downloading(percent: percent)
            }
        }
        let (file, response) = try await Self.session.download(from: release.installer, delegate: progress)
        do { try Self.requireSuccess(response) } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw GoatdError.message("GitHub did not answer as expected. Try again later.")
        }
    }

    /// Asked before the download, so nobody waits for one that cannot be used.
    private static func requireReplaceable(_ app: URL) throws {
        // macOS runs an app straight from the download folder out of a hidden, locked copy.
        guard !app.path.contains("/AppTranslocation/") else {
            throw GoatdError.message("Move Goatd to your Applications folder first, then open it from there.")
        }
        let manager = FileManager.default
        guard manager.isWritableFile(atPath: app.path), manager.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw GoatdError.message("Your account may not replace Goatd in \(app.deletingLastPathComponent().path). Ask an administrator of this Mac to install the new version.")
        }
    }
}

/// `URLSession` reports nothing to the delegate methods for downloads when it is
/// awaited, but the task's own progress still moves.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Int) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in
            report(Int(progress.fractionCompleted * 100))
        }
    }
}

/// Proof that something was made by Goatd's developer.
///
/// An update replaces the app and gets all its permissions, so a file from the
/// right address is not enough: whoever took over the GitHub account could put one
/// there. Only the Developer ID key can make this signature, and it is not on GitHub.
private enum GenuineGoatd {
    private static let developer = """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and certificate leaf[subject.OU] = "XM867SP876"
        """
    static let app = "identifier \"com.megalath.goatd\" and \(developer)"

    static var madeThisCopy: Bool { (try? verify(Bundle.main.bundleURL, app)) != nil }

    static func verifyInstaller(_ url: URL) throws { try verify(url, developer) }
    static func verifyApp(_ url: URL) throws { try verify(url, app) }

    private static func verify(_ url: URL, _ text: String) throws {
        var code: SecStaticCode?, requirement: SecRequirement?
        var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        if status == errSecSuccess { status = SecRequirementCreateWithString(text as CFString, [], &requirement) }
        if status == errSecSuccess, let code, let requirement {
            // Every processor's half, every file and every nested program.
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            status = SecStaticCodeCheckValidity(code, flags, requirement)
        }
        guard status == errSecSuccess else {
            NSLog("Goatd: \(url.lastPathComponent) failed the signature check: \(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
            throw GoatdError.message("The download is not signed by Goatd's developer, so it was not installed.")
        }
    }
}

/// A checked copy of the new app, on the same disk as the old one so that swapping
/// them is a rename. Goatd is never half replaced.
private struct StagedUpdate {
    private let folder: URL
    private let app: URL

    init(installer: URL, replacing old: URL, newerThan current: AppVersion) throws {
        // Before macOS opens the disk image, so a file from someone else is never mounted.
        try GenuineGoatd.verifyInstaller(installer)
        let manager = FileManager.default
        folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: old, create: true)
        app = folder.appendingPathComponent("Goatd.app")
        do {
            let disk = folder.appendingPathComponent("disk")
            try manager.createDirectory(at: disk, withIntermediateDirectories: true)
            try Self.hdiutil(["attach", installer.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", disk.path])
            do {
                defer { Self.eject(disk) }
                try manager.copyItem(at: disk.appendingPathComponent("Goatd.app"), to: app)
            }
            // The copy that will run, not the one on the disk image.
            try GenuineGoatd.verifyApp(app)
            try Self.requireUsable(app, newerThan: current)
        } catch {
            discard()
            throw error
        }
    }

    func replace(_ old: URL) throws {
        _ = try FileManager.default.replaceItemAt(old, withItemAt: app, options: .usingNewMetadataOnly)
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    /// An old release is genuinely signed too. Without this, someone could answer
    /// with one that has a known hole.
    private static func requireUsable(_ app: URL, newerThan current: AppVersion) throws {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let version = (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), version > current else {
            throw GoatdError.message("The download is not newer than this version, so it was not installed.")
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let needed = (info?["LSMinimumSystemVersion"] as? String).flatMap(AppVersion.init),
           let running = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"), needed > running {
            throw GoatdError.message("Goatd \(version) needs macOS \(needed) or later.")
        }
    }

    private static func eject(_ disk: URL) {
        do { try hdiutil(["detach", disk.path]) } catch {
            // Something, often Spotlight, is still looking at it.
            do { try hdiutil(["detach", disk.path, "-force"]) } catch { NSLog("Goatd: the update's disk image is still mounted: \(error)") }
        }
    }

    private static func hdiutil(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GoatdError.message("macOS could not open the download (hdiutil \(arguments[0]) \(process.terminationStatus)).")
        }
    }
}
