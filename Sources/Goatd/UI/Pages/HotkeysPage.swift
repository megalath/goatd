import AppKit
import GoatdCore
import SwiftUI

/// Every global shortcut in one place: the ones the user made, and the keys of
/// Goatd's own actions.
struct HotkeysPage: View {
    @EnvironmentObject private var app: AppState
    @FocusState private var focused: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageTitle(title: "Hotkeys", subtitle: "These shortcuts work across all apps.")
                customCard
                goatdCard
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear {
            app.hotKeyNotice = nil
            app.refreshPermissions()
        }
        .onDisappear { app.cancelHotKeyCapture() }
    }

    // MARK: - The user's own

    private var customCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: "Your hotkeys", subtitle: "Paste text or open apps, files and websites.")
                    Spacer(minLength: 12)
                    Menu("Add hotkey") {
                        Button("Paste text") { add(.pasteText) }
                        Button("Open an app, file or folder…") { app.addFileHotkey() }
                        Button("Open a website") { add(.openWebsite) }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                }
                if !app.prefs.customHotkeys.isEmpty {
                    HotkeyRows(items: app.prefs.customHotkeys, content: customRow)
                }
                if pastesText, !app.permissions.accessibility {
                    SettingRow(title: "Allow Accessibility", detail: "macOS needs this before Goatd can paste into other apps.") {
                        Button("Request Access") { app.permissions.requestAccessibility() }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.hotKeyNotice ?? "Click a shortcut to edit it. Press Esc to cancel or Delete to clear.")
                        .foregroundStyle(app.hotKeyNotice == nil ? GoatTheme.mutedText : GoatTheme.ink)
                    if !Self.functionKeysAreDirect {
                        Text("Hold fn when pressing an F-key, or enable standard function keys in System Settings → Keyboard → Keyboard Shortcuts → Function Keys.")
                    }
                    if pastesText {
                        Text("⌥Return adds a line. Text is saved unencrypted on this Mac, so do not use it for passwords.")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(GoatTheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pastesText: Bool { app.prefs.customHotkeys.contains { $0.kind == .pasteText } }

    /// The macOS setting that makes F1 send F1 without fn.
    private static var functionKeysAreDirect: Bool {
        UserDefaults.standard.bool(forKey: "com.apple.keyboard.fnState")
    }

    private func add(_ kind: CustomHotkey.Kind) {
        let hotkey = CustomHotkey(kind: kind)
        app.prefs.customHotkeys.append(hotkey)
        // The field does not exist until the list has been drawn.
        DispatchQueue.main.async { focused = hotkey.id }
    }

    private func customRow(_ hotkey: CustomHotkey) -> some View {
        HStack(spacing: 12) {
            GoatIcon(symbol: hotkey.kind.symbol, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                switch hotkey.kind {
                case .pasteText:
                    field("Text to paste", hotkey, lines: 1...6)
                case .openWebsite:
                    field("example.com", hotkey, lines: 1...1)
                case .openFile:
                    HStack(spacing: 10) {
                        Text(hotkey.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Button("Change…") { app.chooseFile(for: hotkey.id) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if app.blockedHotKeys.contains(.custom(hotkey.id)) { TakenNote() }
            }
            Spacer(minLength: 12)
            HotkeyKeys(target: .custom(hotkey.id))
            Button { app.removeCustomHotkey(hotkey.id) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverTip("Remove")
            .accessibilityLabel("Remove \(hotkey.title)")
        }
    }

    private func field(_ prompt: String, _ hotkey: CustomHotkey, lines: ClosedRange<Int>) -> some View {
        TextField(prompt, text: app.customHotkeyValue(hotkey.id), axis: lines.upperBound > 1 ? .vertical : .horizontal)
            .lineLimit(lines)
            // The system's bordered field stays one line high.
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(GoatTheme.hairline, lineWidth: 1))
            .frame(maxWidth: 460)
            .focused($focused, equals: hotkey.id)
    }

    // MARK: - Goatd's actions

    private var goatdCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: "Goatd shortcuts")
                    Spacer(minLength: 12)
                    Button("Reset to defaults") { app.resetHotKeys() }.buttonStyle(SecondaryButtonStyle())
                }
                HotkeyRows(items: HotKeyAction.allCases) { action in
                    HStack(spacing: 12) {
                        GoatIcon(symbol: action.symbol, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title).font(.system(size: 13, weight: .medium))
                            if app.blockedHotKeys.contains(.action(action)) {
                                TakenNote()
                            }
                        }
                        Spacer(minLength: 12)
                        HotkeyKeys(target: .action(action))
                    }
                }
            }
        }
    }
}

/// Rows on a shared background, with a line between them.
private struct HotkeyRows<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id { Divider().overlay(GoatTheme.hairline) }
                content(item).padding(.vertical, 7)
            }
        }
    }
}

private struct TakenNote: View {
    var body: some View {
        Label("Used by another app", systemImage: "exclamationmark.triangle")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(GoatTheme.ink)
    }
}

/// The keys of one hotkey. A click listens for new ones, a second click stops.
private struct HotkeyKeys: View {
    @EnvironmentObject private var app: AppState
    let target: HotKeyTarget

    var body: some View {
        let listening = app.capturingHotKey == target
        let keys = app.prefs.combo(for: target)?.displayString
        Button {
            if listening { app.cancelHotKeyCapture() } else { app.beginHotKeyCapture(for: target) }
        } label: {
            Text(listening ? "Press keys…" : keys ?? "Set keys")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(listening ? GoatTheme.paper : (keys != nil ? GoatTheme.ink : GoatTheme.mutedText))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 104)
                .background(listening ? GoatTheme.ink : GoatTheme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(listening ? GoatTheme.ink : GoatTheme.hairline, lineWidth: listening ? 1.5 : 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(app.prefs.title(for: target)), \(listening ? "press new keys" : keys ?? "no keys")")
    }
}

private extension CustomHotkey.Kind {
    var symbol: String {
        switch self {
        case .pasteText: "text.cursor"
        case .openFile: "arrow.up.forward.app"
        case .openWebsite: "globe"
        }
    }
}
