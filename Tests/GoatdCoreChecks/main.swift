import CoreGraphics
import Foundation
import GoatdCore

/// Lightweight executable test runner. Command Line Tools on this Mac ship
/// without XCTest and without the Swift Testing macro plugin, so Goatd Core
/// checks run as a normal executable and exit non-zero on any failure.
struct Checker {
    var passed = 0
    var failed = 0

    mutating func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            print("FAIL \(file):\(line) — \(message)")
        }
    }

    mutating func equal<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
        if actual == expected {
            passed += 1
        } else {
            failed += 1
            print("FAIL \(file):\(line) — \(message) expected \(expected), got \(actual)")
        }
    }
}

var c = Checker()

// KeyCombo
let combo = KeyCombo(keyCode: 18, command: true, shift: true)
c.equal(combo.displayString, "⇧⌘1", "combo display")
c.expect(combo.isValid, "combo should be valid")
c.expect(!KeyCombo(keyCode: 18, modifierFlags: KeyModifiers.shift).isValid, "shift-only combo invalid")
c.equal(KeyCombo(keyCode: 0, modifierFlags: 0xFFFF).modifierFlags, KeyModifiers.supportedMask, "modifier mask")

// Default hotkeys
let defaults = AppPreferences.defaultHotkeys()
let unassignedByDefault: Set<HotKeyAction> = [.openClipboard]
c.equal(defaults.count, HotKeyAction.allCases.count - unassignedByDefault.count, "defaults cover every other action")
c.equal(defaults[HotKeyAction.shootArea.rawValue]?.displayString, "⇧⌘2", "area shortcut matches Shottr")
c.equal(defaults[HotKeyAction.shootText.rawValue]?.displayString, "⇧⌘1", "text shortcut matches Shottr")
for action in HotKeyAction.allCases where !unassignedByDefault.contains(action) {
    c.expect(defaults[action.rawValue]?.isValid == true, "default hotkey valid for \(action)")
}
let displays = defaults.values.map(\.displayString)
c.equal(Set(displays).count, displays.count, "default hotkeys unique")

// Recording quality
let source = CGSize(width: 3024, height: 1964)
c.equal(RecordingQuality.p720.outputSize(for: source), CGSize(width: 1110, height: 720), "720p fit rounded to even")
c.equal(RecordingQuality.p1080.outputSize(for: source), CGSize(width: 1664, height: 1080), "1080p fit rounded to even")
c.equal(RecordingQuality.native.outputSize(for: source), CGSize(width: 3024, height: 1964), "native unchanged")
let small = CGSize(width: 1280, height: 720)
c.equal(RecordingQuality.p1080.outputSize(for: small), small, "no upscale")
let oddResult = RecordingQuality.native.outputSize(for: CGSize(width: 1001, height: 701))
c.expect(Int(oddResult.width) % 2 == 0 && Int(oddResult.height) % 2 == 0, "even output dimensions")

// Camera bubble corners
let screen = CGSize(width: 1920, height: 1080)
let bottomLeft = CameraBubbleLayout.rect(in: screen, position: .bottomLeft, diameterFraction: 0.25)
c.equal(bottomLeft.width, 270, "bubble diameter")
c.expect(abs(bottomLeft.minX - 1080 * 0.035) < 0.001, "bubble left margin")
c.expect(abs(bottomLeft.minY - (1080 - 37.8 - 270)) < 0.001, "bubble bottom margin")
let topRight = CameraBubbleLayout.rect(in: screen, position: .topRight, diameterFraction: 0.25)
c.expect(abs(topRight.maxX - (1920 - 37.8)) < 0.001, "bubble right margin")
c.expect(abs(topRight.minY - 37.8) < 0.001, "bubble top margin")
let tiny = CameraBubbleLayout.rect(in: screen, position: .topLeft, diameterFraction: 0.001)
c.expect(abs(tiny.width - 1080 * 0.08) < 0.001, "bubble min clamp")
let huge = CameraBubbleLayout.rect(in: screen, position: .topLeft, diameterFraction: 5)
c.expect(abs(huge.width - 1080 * 0.6) < 0.001, "bubble max clamp")

// Screenshot crop math
let crop = ScreenshotGeometry.pixelCropRect(
    selection: CGRect(x: 100, y: 50, width: 200, height: 100),
    displayPointSize: CGSize(width: 1000, height: 500),
    imagePixelSize: CGSize(width: 2000, height: 1000)
)
c.equal(crop, CGRect(x: 200, y: 100, width: 400, height: 200), "retina crop scale")
let clamped = ScreenshotGeometry.pixelCropRect(
    selection: CGRect(x: -50, y: -20, width: 100, height: 100),
    displayPointSize: CGSize(width: 100, height: 100),
    imagePixelSize: CGSize(width: 100, height: 100)
)
c.equal(clamped, CGRect(x: 0, y: 0, width: 50, height: 80), "crop clamp")
c.equal(
    ScreenshotGeometry.standardizedRect(from: CGPoint(x: 80, y: 90), to: CGPoint(x: 20, y: 30)),
    CGRect(x: 20, y: 30, width: 60, height: 60),
    "reverse drag selection"
)

c.equal(
    ScreenshotGeometry.selectionRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 70, y: 180), square: true),
    CGRect(x: 20, y: 100, width: 80, height: 80),
    "square selection grows toward the pointer"
)

// Pixel buffer
func solid(_ width: Int, _ height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> PixelBuffer {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b) = color(x, y)
            let i = (y * width + x) * 4
            bytes[i] = r; bytes[i + 1] = g; bytes[i + 2] = b
        }
    }
    return PixelBuffer(width: width, height: height, bytes: bytes)
}
let boxed = solid(100, 60) { x, y in (20..<70).contains(x) && (10..<40).contains(y) ? (255, 0, 0) : (255, 255, 255) }
c.equal(boxed.color(x: 30, y: 20)?.hex, "#FF0000", "pixel color")
c.expect(boxed.color(x: 100, y: 0) == nil, "out of bounds color")
c.equal(boxed.uniformSpan(x: 30, y: 20, vertical: false), 20...69, "ruler horizontal span")
c.equal(boxed.uniformSpan(x: 30, y: 20, vertical: true), 10...39, "ruler vertical span")

// Scrolling capture
struct Page {
    let width = 320
    let height: Int
    /// Text-like rows: irregular dark runs on white, different on every line.
    func color(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let line = y / 14
        guard y % 14 < 9 else { return (255, 255, 255) }
        var hash = UInt64(line &* 73_856_093) ^ UInt64((x / 7) &* 19_349_663)
        hash = (hash ^ (hash >> 13)) &* 0x9E37_79B9_7F4A_7C15
        return (hash >> 60) < 7 ? (30, 30, 40) : (255, 255, 255)
    }
}
let page = Page(height: 2000)
let viewport = 400
func frame(at top: Int, header: Int = 0, footer: Int = 0) -> PixelBuffer {
    solid(page.width, viewport) { x, y in
        if y < header { return x % 40 < 20 ? (0, 80, 200) : (240, 240, 255) }
        if y >= viewport - footer { return x % 30 < 10 ? (200, 40, 0) : (255, 240, 230) }
        return page.color(x, top + y)
    }
}
func stitched(_ tops: [Int], header: Int = 0, footer: Int = 0) -> (rows: [[UInt8]], outcomes: [ScrollStitcher.Outcome]) {
    var stitcher = ScrollStitcher()
    let frames = tops.map { frame(at: $0, header: header, footer: footer) }
    let outcomes = frames.enumerated().map { stitcher.add($1, frame: $0) }
    let rowBytes = page.width * 4
    let rows = stitcher.finish().flatMap { slice in
        slice.rows.map { row in Array(frames[slice.frame].bytes[(row * rowBytes)..<((row + 1) * rowBytes)]) }
    }
    return (rows, outcomes)
}
func pageRow(_ y: Int) -> [UInt8] {
    (0..<page.width).flatMap { x -> [UInt8] in let (r, g, b) = page.color(x, y); return [r, g, b, 255] }
}
let plain = stitched([0, 130, 131, 420, 700])
c.equal(plain.outcomes, [.appended(rows: 400), .appended(rows: 130), .appended(rows: 1), .appended(rows: 289), .appended(rows: 280)], "scroll shifts")
c.equal(plain.rows.count, 1100, "stitched height")
c.expect(plain.rows.enumerated().allSatisfy { $1 == pageRow($0) }, "stitched rows match the page")
let sticky = stitched([0, 150, 330], header: 40, footer: 30)
c.equal(sticky.rows.count, 730, "sticky stitched height")
c.expect(sticky.rows[40..<700].enumerated().allSatisfy { $1 == pageRow($0 + 40) }, "sticky header and footer appear once")
let recovered = stitched([0, 0, 390, 200])
c.equal(recovered.outcomes, [.appended(rows: 400), .unchanged, .noOverlap, .appended(rows: 200)], "stalled, skipped and recovered frames")
c.expect(recovered.rows.enumerated().allSatisfy { $1 == pageRow($0) }, "skipped frame leaves no gap")

// Naming
let utc = TimeZone(secondsFromGMT: 0)!
var utcCalendar = Calendar(identifier: .gregorian)
utcCalendar.timeZone = utc
let date = utcCalendar.date(from: DateComponents(year: 2025, month: 12, day: 18, hour: 12, minute: 0, second: 0))!
let named = CaptureFileNaming.screenshotURL(in: URL(fileURLWithPath: "/tmp/Goatd"), date: date, timeZone: utc)
c.equal(named.lastPathComponent, "Goatd Screenshot 2025-12-18 at 12.00.00.png", "screenshot name")
let rec = CaptureFileNaming.recordingURL(in: URL(fileURLWithPath: "/tmp/Goatd"), date: date, timeZone: utc)
c.equal(rec.lastPathComponent, "Goatd Recording 2025-12-18 at 12.00.00.mp4", "recording name")
do {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let first = temp.appendingPathComponent("take.png")
    c.equal(CaptureFileNaming.uniqueURL(first), first, "unique first")
    try Data().write(to: first)
    let second = CaptureFileNaming.uniqueURL(first)
    c.equal(second.lastPathComponent, "take-2.png", "unique second")
    try Data().write(to: second)
    c.equal(CaptureFileNaming.uniqueURL(first).lastPathComponent, "take-3.png", "unique third")
} catch {
    c.failed += 1
    print("FAIL temp naming test threw \(error)")
}

// Formatting
c.equal(DurationFormat.clock(0), "00:00", "clock zero")
c.equal(DurationFormat.clock(65.9), "01:05", "clock minutes")
c.equal(DurationFormat.clock(3661), "1:01:01", "clock hours")
c.equal(DurationFormat.compact(59), "59s", "compact seconds")
c.equal(DurationFormat.compact(60), "1m", "compact minute")
c.equal(DurationFormat.compact(125), "2m 5s", "compact mixed")
c.equal(DurationFormat.compact(7200), "2h", "compact hours")
c.equal(DurationFormat.compact(7380), "2h 3m", "compact hours minutes")

// Keep awake motion
do {
    for (isOn, end) in [(true, ElectricMotion.strike), (false, ElectricMotion.cross)] {
        var time = 0.0, frames = 0
        while frames < 100, let next = ElectricMotion.nextFrame(after: time, isOn: isOn), next > time { time = next; frames += 1 }
        c.expect(time == end && frames < 40, "motion ends on its last frame, on: \(isOn)")
        // Starts long after the switch, as it does when Goatd launches.
        c.expect(ElectricMotion.nextFrame(after: 1_000_000_000, isOn: isOn) == nil, "still at launch, on: \(isOn)")
    }
    let from = CGPoint(x: 0, y: 0), to = CGPoint(x: 10, y: 0)
    let bolt = ElectricMotion.bolt(from: from, to: to, seed: 4)
    c.expect(bolt.first == from && bolt.last == to, "bolt ends where asked")
    c.expect(bolt == ElectricMotion.bolt(from: from, to: to, seed: 4), "same seed, same bolt")
    c.expect(bolt != ElectricMotion.bolt(from: from, to: to, seed: 5), "new seed, new bolt")
}

// Lid permission
do {
    c.equal(LidPermission.rule(uid: 501), "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0", "only the two sleep commands are allowed")
    // Installs into a temporary folder, so it needs no rights and changes nothing.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goatd-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", LidPermission.installScript(uid: 501, directory: folder.path)]
    try shell.run()
    shell.waitUntilExit()
    c.expect(shell.terminationStatus == 0, "macOS accepts the rule")
    c.equal(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["goatd-keep-awake"], "only the rule is left behind")

    func letsGo(_ percent: Int?, _ onBattery: Bool, _ heat: ProcessInfo.ThermalState) -> Bool {
        LidPermission.mustLetGo(batteryPercent: percent, onBattery: onBattery, thermalState: heat)
    }
    c.expect(!letsGo(80, true, .serious) && !letsGo(3, false, .nominal) && !letsGo(nil, true, .nominal), "holds in normal use")
    c.expect(letsGo(5, true, .nominal) && letsGo(100, false, .critical), "lets go when nearly empty or far too hot")
}

// Preferences round-trip
do {
    var prefs = AppPreferences()
    prefs.recordingMode = .camera
    prefs.recordingQuality = .p720
    prefs.cameraBubblePosition = .topRight
    prefs.cameraBubbleSize = 0.3
    prefs.captureSystemAudio = false
    prefs.countdownSeconds = 0
    prefs.keepAwake = true
    prefs.keepAwakeWithLidClosed = true
    prefs.cameraDeviceID = "camera-1"
    prefs.setHotkey(KeyCombo(keyCode: 1, command: true, option: true), for: .shootArea)
    prefs.setHotkey(nil, for: .shootWindow)
    let data = try JSONEncoder().encode(prefs)
    let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
    c.equal(decoded, prefs, "preferences round-trip")
    c.expect(decoded.hotkey(for: .shootWindow) == nil, "cleared hotkey stays cleared")
    c.equal(decoded.hotkey(for: .shootArea)?.displayString, "⌥⌘S", "rebound hotkey")

    let minimal = try JSONSerialization.data(withJSONObject: ["recordingMode": "camera"])
    let migrated = try JSONDecoder().decode(AppPreferences.self, from: minimal)
    c.equal(migrated.recordingMode, .camera, "migration preserves present key")
    c.expect(!migrated.keepAwake && !migrated.keepAwakeWithLidClosed, "keep awake starts off")
    c.equal(migrated.recordingQuality, .p1080, "migration fills missing key")
    c.equal(migrated.cameraBubblePosition, .bottomLeft, "migration fills missing enum")
    c.equal(migrated.hotkeys, AppPreferences.defaultHotkeys(), "migration fills hotkeys")
    let retired = #"{"screenshotDelaySeconds":5,"escapeSaves":true,"escapeCopies":false,"historyLimit":10}"#
    let kept = try JSONDecoder().decode(AppPreferences.self, from: Data(retired.utf8))
    c.equal(kept, AppPreferences(), "preferences with removed settings still load")

    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let store = PreferenceStore(fileURL: temp.appendingPathComponent("nested/prefs.json"))
    c.equal(store.load(), AppPreferences(), "missing store defaults")
    try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: store.fileURL)
    c.equal(store.load(), AppPreferences(), "unreadable store defaults")
    c.expect(
        FileManager.default.fileExists(atPath: store.fileURL.deletingPathExtension().appendingPathExtension("unreadable.json").path),
        "unreadable preferences are set aside"
    )
    var cleared = AppPreferences()
    cleared.setHotkey(nil, for: .shootArea)
    let again = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(cleared))
    c.expect(again.hotkey(for: .shootArea) == nil, "a removed shortcut stays removed")
    let older = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"hotkeys":{}}"#.utf8))
    c.expect(older.hotkey(for: .shootArea) != nil, "a shortcut added by a newer build gets its default")

    // Hotkeys the user made
    var own = AppPreferences()
    let greeting = CustomHotkey(kind: .pasteText, value: "hello@example.com")
    let site = CustomHotkey(kind: .openWebsite, value: "example.com")
    own.customHotkeys = [greeting, site]
    let f5 = KeyCombo(keyCode: 96)
    c.expect(f5.isValid && !KeyCombo(keyCode: 0).isValid && !KeyCombo(keyCode: 0, shift: true).isValid, "an F-key works alone, a letter does not")
    c.equal(own.assign(f5, to: .custom(greeting.id)), [], "free keys are taken from nobody")
    c.equal(own.assign(f5, to: .custom(site.id)), [.custom(greeting.id)], "keys move from one custom hotkey to another")
    c.equal(MediaKey.code(keyCode: 176).map { KeyCombo(keyCode: $0) }?.displayString, "Dictation", "a top-row key has a name")
    c.expect(KeyCombo(keyCode: 176).isValid && KeyCombo(keyCode: 176).isMediaKey && !f5.isMediaKey, "a top-row key works alone")
    c.equal(MediaKey.code(keyCode: 144), MediaKey.code(systemKey: 2), "both forms of a brightness key are one key")
    c.expect((UInt32(0)...127).allSatisfy { MediaKey.code(keyCode: $0) == nil }, "no ordinary key counts as a top-row key")
    let area = KeyCombo(keyCode: 19, command: true, shift: true)
    c.equal(own.assign(area, to: .custom(greeting.id)), [.action(.shootArea)], "keys move from an action to a custom hotkey")
    let ownAgain = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(own))
    c.equal(ownAgain, own, "custom hotkeys round-trip")
    own.resetHotkeys()
    c.equal(own.combo(for: .custom(greeting.id)), area, "a reset keeps the keys of custom hotkeys")
    c.expect(own.hotkey(for: .shootArea) == nil && own.hotkey(for: .shootText) != nil, "a reset restores only keys that are free")
    c.equal(site.websiteURL?.absoluteString, "https://example.com", "an address without a scheme is a website")
    let long = String(repeating: "abc👨‍👩‍👧‍👦é", count: 12)
    c.equal(TypedText.pieces(long).joined(), long, "typed pieces add up to the text")
    c.expect(TypedText.pieces(long).allSatisfy { $0.utf16.count <= TypedText.eventLimit }, "each typed piece fits one event")
    c.expect(TypedText.canType("hello@example.com") && !["a\nb", "teh end", "it's", "a--b"].contains(where: TypedText.canType), "text that apps would change is not typed")

    var saved = AppPreferences()
    saved.recordingMode = .screen
    saved.showCursor = false
    store.save(saved)
    c.equal(store.load(), saved, "store round-trip")
} catch {
    c.failed += 1
    print("FAIL preferences test threw \(error)")
}

// Selecting in a grid
let shown = [1, 2, 3, 4, 5]
var picked = GridSelection<Int>()
c.expect(picked.click(2, in: shown), "a plain click opens when nothing is selected")
c.equal(picked.selected(in: shown), [], "opening selects nothing")
c.expect(!picked.click(2, in: shown, command: true), "a Command-click selects instead of opening")
c.expect(!picked.click(4, in: shown), "a plain click selects once something is selected")
c.equal(picked.selected(in: shown), [2, 4], "selected in the order shown")
_ = picked.click(1, in: shown, shift: true)
c.equal(picked.selected(in: shown), [1, 2, 3, 4], "Shift-click selects the range from the last click")
c.equal(picked.targets(for: 3, in: shown), [1, 2, 3, 4], "right-click on a selected item acts on the selection")
c.equal(picked.targets(for: 5, in: shown), [5], "right-click elsewhere acts on that item only")
c.equal(picked.targets(for: 3, in: [3, 5]), [3], "hidden items are never acted on")
picked.keep(only: [3, 5])
c.equal(picked.selected(in: shown), [3], "items that disappear are deselected")
picked.toggle(3)
c.expect(picked.click(1, in: shown), "after deselecting everything a click opens again")
_ = picked.click(5, in: shown, shift: true)
c.equal(picked.selected(in: shown), [5], "Shift-click with no start selects one item")
picked.selectAll(shown)
c.equal(picked.selected(in: shown), shown, "select all")
picked.clear()
c.equal(picked, GridSelection<Int>(), "clear")

// Updates
c.expect(AppVersion("0.10.0")! > AppVersion("0.9.1")!, "versions compare as numbers, not text")
c.expect(AppVersion("v0.2")! == AppVersion("0.2.0")!, "a tag and a missing zero do not matter")
c.expect(!(AppVersion("0.2.0")! > AppVersion("0.2.0")!), "the same version is not an update")
for text in ["", "v", "1..2", "1.0-beta", "-1.0"] { c.expect(AppVersion(text) == nil, "\(text) is not a version") }
do {
    func answer(_ name: String, _ url: String) -> Data {
        Data(#"{"tag_name":"v0.3.0","draft":false,"assets":[{"name":"\#(name)","browser_download_url":"\#(url)"}]}"#.utf8)
    }
    let good = "https://github.com/megalath/goatd/releases/download/v0.3.0/Goatd.dmg"
    let release = try AppRelease(github: answer("Goatd.dmg", good))
    c.equal(release.version.description, "0.3.0", "release version")
    c.equal(release.installer.absoluteString, good, "release installer")
    c.expect((try? AppRelease(github: answer("Other.zip", good))) == nil, "a release without the installer is not offered")
    c.expect((try? AppRelease(github: answer("Goatd.dmg", "https://example.com/Goatd.dmg"))) == nil, "an installer from elsewhere is not offered")
} catch { c.expect(false, "release answer: \(error)") }

runEditorChecks(&c)
runInputSharingChecks(&c)

print("GoatdCoreChecks: \(c.passed) passed, \(c.failed) failed")
exit(c.failed == 0 ? 0 : 1)
