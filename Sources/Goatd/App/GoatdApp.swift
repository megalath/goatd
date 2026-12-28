import AppKit
import SwiftUI

@main
@MainActor
enum Launcher {
    static func main() {
        // The same program also runs as the lid helper, which is not an app.
        if LidGuard.isThisProcess { LidGuard.run() }
        GoatdApp.main()
    }
}

/// Goatd lives in the menu bar. Its windows open on demand from AppDelegate.
struct GoatdApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu().environmentObject(delegate.app)
        } label: {
            MenuBarLabel(recorder: delegate.app.recorder, keepAwake: delegate.app.keepAwake, updater: delegate.app.updater)
        }
    }
}

/// App lifetime: startup, the Dock icon and saving work on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let app: AppState = {
        // Before the state exists, because it reads history and claims shortcuts.
        SingleInstance.takeOver()
        return AppState()
    }()
    private var mainWindow: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController(app: app)
        mainWindow = controller
        app.mainWindow = controller
        controller.onVisibilityChanged = { [weak self] in self?.updateDockIcon() }
        app.screenshots.onEditorsChanged = { [weak self] in self?.updateDockIcon() }
        app.applyAppearanceOnLaunch()
        // Files left from dragging images into other apps.
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("Goatd"))
        updateDockIcon()
        TextRecognizer.warmUp()
        // Without the permission nothing works, so explain it. Otherwise start
        // quietly: this usually runs at login.
        if !app.permissions.screenRecording { app.showMainWindow(.capture) }
        app.finishUpdate()
    }

    /// A Dock icon only while a window is open. The editor then appears in the
    /// app switcher, and a menu bar app with no windows stays out of the way.
    /// A minimized window counts as open. Without the Dock icon it could not be
    /// reached, and bringing it back changed the icon twice and lost the front.
    private func updateDockIcon() {
        let policy: NSApplication.ActivationPolicy = mainWindow?.isOpen == true || app.screenshots.hasOpenEditors ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !app.screenshots.hasOpenEditors { app.showMainWindow() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL { app.editImage(at: url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        app.inputSharing.prepareToQuit()
        app.screenshots.prepareToQuit()
    }
}

/// Keeps one Goatd running.
///
/// macOS starts a second copy when the app is opened from another folder, such
/// as a fresh build beside the installed one. Both would then answer the same
/// shortcut and write the same history. The newest copy wins, because that is
/// the one the user just opened.
@MainActor
private enum SingleInstance {
    static func takeOver() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let current = NSRunningApplication.current
        let started = current.launchDate ?? Date()
        let older = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.processIdentifier != current.processIdentifier && ($0.launchDate ?? .distantPast) <= started
        }
        guard !older.isEmpty else { return }
        older.forEach { $0.terminate() }
        // It saves open edits while quitting, so let it finish before reading them.
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, older.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(50_000) }
        if older.contains(where: { kill($0.processIdentifier, 0) == 0 }) {
            NSLog("Goatd: another copy is still running and may answer the same shortcuts")
        }
    }
}
