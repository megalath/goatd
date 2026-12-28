import Foundation

/// Every user-facing preference in one Codable value. Custom decoding fills
/// missing keys with defaults so preferences written by an older build keep
/// working after new settings are added.
public struct AppPreferences: Codable, Equatable, Sendable {
    // Recording
    public var recordingMode: RecordingMode
    public var recordingQuality: RecordingQuality
    public var recordingFrameRate: Int
    public var captureMicrophone: Bool
    public var captureSystemAudio: Bool
    public var showCursor: Bool
    public var countdownSeconds: Int
    public var cameraDeviceID: String?
    public var microphoneDeviceID: String?
    public var cameraBubblePosition: CameraBubblePosition
    public var cameraBubbleSize: Double
    public var mirrorCamera: Bool
    public var excludeGoatdWindows: Bool
    public var recordingsFolderPath: String

    // Screenshots
    public var screenshotsFolderPath: String
    public var copyScreenshotToClipboard: Bool
    public var screenshotPlaySound: Bool
    public var screenshotIncludeCursor: Bool
    /// Writes every capture to the screenshots folder without pressing Save.
    public var autoSaveScreenshot: Bool

    // General
    public var appearance: AppAppearance
    /// Looks on GitHub for a newer Goatd. Installing always takes a click.
    public var checksForUpdates: Bool
    /// Stays on until the user turns it off, also after Goatd restarts.
    public var keepAwake: Bool
    /// Off: closing the lid still puts the Mac to sleep, as macOS does.
    public var keepAwakeWithLidClosed: Bool

    // Mouse and keyboard shared with a second Mac
    public var sharesInput: Bool
    /// Nil until the user has chosen a side.
    public var otherMac: Arrangement?
    public var otherMacSpan: EdgeSpan
    /// Off: touching the edge is enough to cross.
    public var otherMacNeedsPush: Bool
    /// What was copied goes along when the mouse changes Macs.
    public var sharesClipboard: Bool

    public var hotkeys: [String: KeyCombo]
    /// Actions that existed when this was saved. It tells a shortcut the user
    /// removed from one a newer build added, which should get its default.
    private var knownHotkeys = HotKeyAction.allCases.map(\.rawValue)
    /// In the order the user added them.
    public var customHotkeys: [CustomHotkey] = []

    public init() {
        recordingMode = .screenAndCamera
        recordingQuality = .p1080
        recordingFrameRate = 30
        captureMicrophone = true
        captureSystemAudio = true
        showCursor = true
        countdownSeconds = 3
        cameraDeviceID = nil
        microphoneDeviceID = nil
        cameraBubblePosition = .bottomLeft
        cameraBubbleSize = 0.22
        mirrorCamera = true
        excludeGoatdWindows = true
        recordingsFolderPath = CaptureFolders.defaultRecordings.path

        screenshotsFolderPath = CaptureFolders.defaultScreenshots.path
        copyScreenshotToClipboard = false
        screenshotPlaySound = true
        screenshotIncludeCursor = false
        autoSaveScreenshot = false

        appearance = .system
        checksForUpdates = true
        keepAwake = false
        keepAwakeWithLidClosed = false
        sharesInput = false
        otherMac = nil
        otherMacSpan = .whole
        otherMacNeedsPush = true
        sharesClipboard = true
        hotkeys = Self.defaultHotkeys()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        recordingMode = try c.decodeIfPresent(RecordingMode.self, forKey: .recordingMode) ?? d.recordingMode
        recordingQuality = try c.decodeIfPresent(RecordingQuality.self, forKey: .recordingQuality) ?? d.recordingQuality
        recordingFrameRate = try c.decodeIfPresent(Int.self, forKey: .recordingFrameRate) ?? d.recordingFrameRate
        captureMicrophone = try c.decodeIfPresent(Bool.self, forKey: .captureMicrophone) ?? d.captureMicrophone
        captureSystemAudio = try c.decodeIfPresent(Bool.self, forKey: .captureSystemAudio) ?? d.captureSystemAudio
        showCursor = try c.decodeIfPresent(Bool.self, forKey: .showCursor) ?? d.showCursor
        countdownSeconds = try c.decodeIfPresent(Int.self, forKey: .countdownSeconds) ?? d.countdownSeconds
        cameraDeviceID = try c.decodeIfPresent(String.self, forKey: .cameraDeviceID)
        microphoneDeviceID = try c.decodeIfPresent(String.self, forKey: .microphoneDeviceID)
        cameraBubblePosition = try c.decodeIfPresent(CameraBubblePosition.self, forKey: .cameraBubblePosition) ?? d.cameraBubblePosition
        cameraBubbleSize = try c.decodeIfPresent(Double.self, forKey: .cameraBubbleSize) ?? d.cameraBubbleSize
        mirrorCamera = try c.decodeIfPresent(Bool.self, forKey: .mirrorCamera) ?? d.mirrorCamera
        excludeGoatdWindows = try c.decodeIfPresent(Bool.self, forKey: .excludeGoatdWindows) ?? d.excludeGoatdWindows
        recordingsFolderPath = try c.decodeIfPresent(String.self, forKey: .recordingsFolderPath) ?? d.recordingsFolderPath

        screenshotsFolderPath = try c.decodeIfPresent(String.self, forKey: .screenshotsFolderPath) ?? d.screenshotsFolderPath
        copyScreenshotToClipboard = try c.decodeIfPresent(Bool.self, forKey: .copyScreenshotToClipboard) ?? d.copyScreenshotToClipboard
        screenshotPlaySound = try c.decodeIfPresent(Bool.self, forKey: .screenshotPlaySound) ?? d.screenshotPlaySound
        screenshotIncludeCursor = try c.decodeIfPresent(Bool.self, forKey: .screenshotIncludeCursor) ?? d.screenshotIncludeCursor
        autoSaveScreenshot = try c.decodeIfPresent(Bool.self, forKey: .autoSaveScreenshot) ?? d.autoSaveScreenshot


        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? d.appearance
        checksForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checksForUpdates) ?? d.checksForUpdates
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
        keepAwakeWithLidClosed = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeWithLidClosed) ?? d.keepAwakeWithLidClosed
        sharesInput = try c.decodeIfPresent(Bool.self, forKey: .sharesInput) ?? d.sharesInput
        otherMac = try c.decodeIfPresent(Arrangement.self, forKey: .otherMac)
        otherMacSpan = try c.decodeIfPresent(EdgeSpan.self, forKey: .otherMacSpan) ?? d.otherMacSpan
        otherMacNeedsPush = try c.decodeIfPresent(Bool.self, forKey: .otherMacNeedsPush) ?? d.otherMacNeedsPush
        sharesClipboard = try c.decodeIfPresent(Bool.self, forKey: .sharesClipboard) ?? d.sharesClipboard
        hotkeys = try c.decodeIfPresent([String: KeyCombo].self, forKey: .hotkeys) ?? d.hotkeys
        customHotkeys = try c.decodeIfPresent([CustomHotkey].self, forKey: .customHotkeys) ?? []
        let known = Set(try c.decodeIfPresent([String].self, forKey: .knownHotkeys) ?? [])
        for (action, combo) in d.hotkeys where !known.contains(action) && hotkeys[action] == nil && !combos.values.contains(combo) {
            hotkeys[action] = combo
        }
    }

    public var recordingsFolderURL: URL {
        URL(fileURLWithPath: recordingsFolderPath)
    }

    public var screenshotsFolderURL: URL {
        URL(fileURLWithPath: screenshotsFolderPath)
    }

    public func hotkey(for action: HotKeyAction) -> KeyCombo? {
        hotkeys[action.rawValue]
    }

    public mutating func setHotkey(_ combo: KeyCombo?, for action: HotKeyAction) {
        if let combo, combo.isValid {
            hotkeys[action.rawValue] = combo
        } else {
            hotkeys.removeValue(forKey: action.rawValue)
        }
    }

    /// Every hotkey that has keys.
    public var combos: [HotKeyTarget: KeyCombo] {
        var combos: [HotKeyTarget: KeyCombo] = [:]
        for action in HotKeyAction.allCases { combos[.action(action)] = hotkey(for: action) }
        for custom in customHotkeys { combos[.custom(custom.id)] = custom.combo }
        return combos
    }

    public func combo(for target: HotKeyTarget) -> KeyCombo? {
        switch target {
        case .action(let action): hotkey(for: action)
        case .custom(let id): customHotkeys.first { $0.id == id }?.combo
        }
    }

    public func title(for target: HotKeyTarget) -> String {
        switch target {
        case .action(let action): action.title
        case .custom(let id): customHotkeys.first { $0.id == id }?.title ?? "Hotkey"
        }
    }

    /// Gives the keys to one hotkey and takes them from any other, because macOS
    /// would run only one of the two. Returns the ones that lost their keys.
    @discardableResult
    public mutating func assign(_ combo: KeyCombo?, to target: HotKeyTarget) -> [HotKeyTarget] {
        let losing = combo == nil ? [] : combos.filter { $0.value == combo && $0.key != target }.map(\.key)
        for other in losing { setCombo(nil, for: other) }
        setCombo(combo, for: target)
        return losing
    }

    private mutating func setCombo(_ combo: KeyCombo?, for target: HotKeyTarget) {
        switch target {
        case .action(let action):
            setHotkey(combo, for: action)
        case .custom(let id):
            guard let index = customHotkeys.firstIndex(where: { $0.id == id }) else { return }
            customHotkeys[index].combo = combo?.isValid == true ? combo : nil
        }
    }

    /// Resets Goatd's own actions. Keys the user gave to their own hotkeys stay there.
    public mutating func resetHotkeys() {
        let taken = Set(customHotkeys.compactMap(\.combo))
        hotkeys = Self.defaultHotkeys().filter { !taken.contains($0.value) }
    }

    /// Area and text match the shortcuts Shottr used on this Mac, so switching
    /// apps needs no relearning. ⇧⌘3, 4 and 5 stay with macOS. The clipboard
    /// action starts unassigned to avoid claiming keys nobody asked for.
    public static func defaultHotkeys() -> [String: KeyCombo] {
        [
            HotKeyAction.shootText.rawValue: KeyCombo(keyCode: 18, command: true, shift: true),
            HotKeyAction.shootArea.rawValue: KeyCombo(keyCode: 19, command: true, shift: true),
            HotKeyAction.shootScrolling.rawValue: KeyCombo(keyCode: 22, command: true, shift: true),
            HotKeyAction.shootFullScreen.rawValue: KeyCombo(keyCode: 26, command: true, shift: true),
            HotKeyAction.shootWindow.rawValue: KeyCombo(keyCode: 28, command: true, shift: true),
            HotKeyAction.toggleRecording.rawValue: KeyCombo(keyCode: 25, command: true, shift: true),
            HotKeyAction.repeatArea.rawValue: KeyCombo(keyCode: 19, command: true, shift: true, option: true),
            HotKeyAction.reopenLast.rawValue: KeyCombo(keyCode: 6, command: true, shift: true, option: true),
            HotKeyAction.toggleKeepAwake.rawValue: KeyCombo(keyCode: 0, command: true, option: true),
            HotKeyAction.switchMac.rawValue: KeyCombo(keyCode: 46, command: true, option: true, control: true),
        ]
    }
}

/// JSON-backed preference persistence in Application Support. Writes are atomic
/// and an unreadable file is set aside, then replaced by defaults.
public final class PreferenceStore {
    public let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = support
                .appendingPathComponent("Goatd", isDirectory: true)
                .appendingPathComponent("preferences.json")
        }
    }

    public func load() -> AppPreferences {
        guard let data = try? Data(contentsOf: fileURL) else { return AppPreferences() }
        do {
            return try JSONDecoder().decode(AppPreferences.self, from: data)
        } catch {
            // The next save would overwrite it, so keep a copy to recover from.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? data.write(to: backup, options: .atomic)
            NSLog("Goatd: preferences were unreadable and reset. A copy is at \(backup.path). \(error)")
            return AppPreferences()
        }
    }

    public func save(_ preferences: AppPreferences) {
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(preferences)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Goatd: failed to save preferences: \(error.localizedDescription)")
        }
    }
}
