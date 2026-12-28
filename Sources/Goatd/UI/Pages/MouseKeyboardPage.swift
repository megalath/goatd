import AppKit
import GoatdCore
import SwiftUI

/// Shares this Mac's mouse and keyboard with a second Mac that also runs Goatd.
/// The cards follow the order of setting it up: turn on, pair, place.
struct MouseKeyboardPage: View {
    @EnvironmentObject private var app: AppState
    @State private var typedCode = ""
    @State private var codeIsInvalid = false
    @State private var confirmsNewCode = false

    private var sharing: InputSharingManager { app.inputSharing }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageTitle(title: "Mouse & keyboard", subtitle: "Push the pointer off the edge of the screen to use another Mac.")
                statusCard
                if sharing.isOn {
                    pairingCard
                    placeCard
                    clipboardCard
                }
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear { app.refreshPermissions() }
    }

    // MARK: - Status

    private var statusCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    GoatIcon(symbol: "display.2", size: 44, isMuted: !sharing.canSwitch)
                    SectionHeader(
                        title: sharing.isOn ? "Sharing is on" : "Sharing is off",
                        subtitle: sharing.isOn ? sharing.summary : "Turn it on here and in Goatd on the other Mac."
                    )
                    Spacer(minLength: 12)
                    Toggle("Share mouse and keyboard", isOn: app.binding(\.sharesInput))
                        .labelsHidden()
                        .toggleStyle(.goat)
                }
                if sharing.isOn, !app.permissions.accessibility {
                    Divider().overlay(GoatTheme.hairline)
                    SettingRow(title: "Allow Accessibility", detail: "macOS needs this before Goatd can use the mouse and keyboard. Both Macs need it.") {
                        Button("Request Access") { app.permissions.requestAccessibility() }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - Pairing

    private var pairingCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Code", subtitle: "Both Macs need the same code. Copy it on one Mac and enter it on the other, once.")
                SettingRow(title: "This Mac's code", detail: "Anyone with this code on your network can control this Mac. Keep it private.") {
                    HStack(spacing: 8) {
                        Text(sharing.isConnected ? "••••-••••-••••-••••" : sharing.code?.display ?? "")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Copy") { copyCode() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(sharing.code == nil)
                        Button("New code") { confirmsNewCode = true }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                if !sharing.isConnected {
                    Divider().overlay(GoatTheme.hairline)
                    SettingRow(
                        title: "Use the other Mac's code",
                        detail: codeIsInvalid ? "That is not a code. It has 16 letters and digits." : "Replaces the code of this Mac."
                    ) {
                        HStack(spacing: 8) {
                            TextField("XXXX-XXXX-XXXX-XXXX", text: $typedCode)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 13, design: .monospaced))
                                .frame(width: 200)
                                .onSubmit(pair)
                            Button("Connect", action: pair)
                                .buttonStyle(PrimaryButtonStyle())
                                .disabled(typedCode.isEmpty)
                        }
                    }
                }
            }
        }
        .confirmationDialog("Make a new code?", isPresented: $confirmsNewCode) {
            Button("Make new code") { sharing.makeNewCode() }
        } message: {
            Text("The other Mac is disconnected until you enter the new code there.")
        }
    }

    private func pair() {
        codeIsInvalid = !sharing.pair(with: typedCode)
        if !codeIsInvalid { typedCode = "" }
    }

    private func copyCode() {
        guard let code = sharing.code else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Clipboard managers skip what is marked like this.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.setString(code.display, forType: .string)
        app.showToast("Copied the code", symbol: "doc.on.doc", style: .success)
    }

    // MARK: - Place

    private var placeCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader(
                    title: "Where is the other Mac?",
                    subtitle: app.prefs.otherMac == nil
                        ? "Choose a side. Until then the pointer stays here."
                        : "Seen from the screens of this Mac. The other Mac follows on its own."
                )
                HStack(spacing: 12) {
                    ForEach(ScreenEdge.allCases, id: \.self) { edge in
                        OptionTile(title: edge.title, subtitle: edge.detail, symbol: edge.symbol, isSelected: app.prefs.otherMac?.edge == edge) {
                            app.placeOtherMac(edge)
                        }
                    }
                }
                if let edge = app.prefs.otherMac?.edge {
                    SettingRow(title: "Part of the edge", detail: "Use only the part next to the other Mac, for example to keep the Dock out of the way.") {
                        Picker("", selection: app.binding(\.otherMacSpan)) {
                            ForEach(EdgeSpan.allCases, id: \.self) { Text($0.title(on: edge)).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 280)
                    }
                    SettingRow(title: "Push to cross", detail: "Keep pushing against the edge for a moment. Off: touching the edge is enough.") {
                        Toggle("Push to cross", isOn: app.binding(\.otherMacNeedsPush))
                            .labelsHidden()
                            .toggleStyle(.goat)
                            .controlSize(.small)
                    }
                    Text(shortcutHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(GoatTheme.mutedText)
                }
            }
        }
    }

    // MARK: - Clipboard

    private var clipboardCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    SectionHeader(
                        title: "Share the clipboard",
                        subtitle: "Copy on one Mac, move the mouse over and paste. Copied files, and passwords from a password manager, stay where they are."
                    )
                    Spacer(minLength: 12)
                    Toggle("Share the clipboard", isOn: app.binding(\.sharesClipboard))
                        .labelsHidden()
                        .toggleStyle(.goat)
                }
                if app.prefs.sharesClipboard, !app.permissions.clipboard {
                    Divider().overlay(GoatTheme.hairline)
                    SettingRow(title: "Allow the clipboard", detail: "Set Goatd to Allow in System Settings. Until then, what you copy on this Mac stays here.") {
                        Button("Request Access") {
                            sharing.requestClipboard { app.permissions.openSettings(for: .clipboard) }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                }
            }
        }
    }

    private var shortcutHint: String {
        guard let combo = app.prefs.hotkey(for: .switchMac) else { return "Set a shortcut in Hotkeys to switch without the pointer." }
        return "\(combo.displayString) also switches, and always brings the mouse and keyboard back."
    }
}

private extension ScreenEdge {
    var title: String {
        switch self {
        case .bottom: "Below"
        case .left: "Left"
        case .right: "Right"
        case .top: "Above"
        }
    }

    var detail: String {
        switch self {
        case .bottom: "Push down off the screen."
        case .left: "Push left off the screen."
        case .right: "Push right off the screen."
        case .top: "Push up off the screen."
        }
    }

    var symbol: String {
        switch self {
        case .bottom: "arrow.down.to.line"
        case .left: "arrow.left.to.line"
        case .right: "arrow.right.to.line"
        case .top: "arrow.up.to.line"
        }
    }
}

private extension EdgeSpan {
    func title(on edge: ScreenEdge) -> String {
        let isHorizontal = edge == .bottom || edge == .top
        return switch self {
        case .whole: "All"
        case .first: isHorizontal ? "Left" : "Top"
        case .middle: "Middle"
        case .last: isHorizontal ? "Right" : "Bottom"
        }
    }
}
