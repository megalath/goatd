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
                PageTitle(title: "Hotkeys", subtitle: "Work anywhere on the Mac, in every app.")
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
        // A blinking cursor beside "Press keys…" says that typing goes there.
        .onChange(of: app.capturingHotKey) { if app.capturingHotKey != nil { focused = nil } }
    }

    // MARK: - The user's own

    private var customCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: "Your hotkeys", subtitle: "Paste text you use often, or open an app or a website.")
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
                    let result = app.capturingHotKey == nil ? app.hotKeyNotice : nil
                    Text(result ?? "Click the keys to change them. A single top-row key works, with or without fn. It then stops doing its usual job, such as volume.")
                        .foregroundStyle(result == nil ? GoatTheme.mutedText : GoatTheme.ink)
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
                if let note = note(for: .custom(hotkey.id)) {
                    HotkeyNote(text: note)
                } else if hotkey.combo == nil {
                    HotkeyNote(text: hotkey.isEmpty ? "Fill this in, then press Return to choose a key." : "No key yet, so this does nothing. Click Set keys.")
                }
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
            .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(GoatTheme.hairline, lineWidth: 1))
            .frame(maxWidth: 460)
            .focused($focused, equals: hotkey.id)
            // Text alone does nothing, so Return goes on to the missing half. It also
            // leaves the field: Return selects all of it, and typing on would erase it.
            .onSubmit {
                focused = nil
                if hotkey.combo == nil { app.beginHotKeyCapture(for: .custom(hotkey.id)) }
            }
    }

    /// What to do next, or what is wrong, right at the hotkey it is about.
    private func note(for target: HotKeyTarget) -> String? {
        guard app.capturingHotKey == target else { return app.blockedReason(for: target) }
        return app.hotKeyNotice ?? "Press a top-row key, or any key with ⌘, ⌥ or ⌃. Esc cancels, Delete clears."
    }

    // MARK: - Goatd's actions

    private var goatdCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: "Goatd", subtitle: "Screenshots, recording and everything else Goatd does.")
                    Spacer(minLength: 12)
                    Button("Reset to defaults") { app.resetHotKeys() }.buttonStyle(SecondaryButtonStyle())
                }
                HotkeyRows(items: HotKeyAction.allCases) { action in
                    HStack(spacing: 12) {
                        GoatIcon(symbol: action.symbol, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title).font(.system(size: 13, weight: .medium))
                            if let note = note(for: .action(action)) {
                                HotkeyNote(text: note)
                            } else {
                                Text(action.groupTitle).font(.system(size: 11)).foregroundStyle(GoatTheme.mutedText)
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
                content(item).padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(GoatTheme.field.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct HotkeyNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle")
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
                .foregroundStyle(listening || keys != nil ? GoatTheme.ink : GoatTheme.mutedText)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 104)
                .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
