import AppKit
import GoatdCore
import SwiftUI

/// The main window: a persistent sidebar, the active page and the floating
/// toast stack. Observing `AppState` here keeps section switches, toasts and
/// forwarded capture state live.
struct RootView: View {
    @EnvironmentObject private var app: AppState

    @ViewState private var hoveredSection: AppSection?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(GoatTheme.background)
        .tint(GoatTheme.control)
        .overlay(alignment: .top) {
            toastStack
                .padding(.top, 14)
                .allowsHitTesting(true)
        }
        .frame(minWidth: 1020, minHeight: 680)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 20)
                .padding(.top, 42)
                .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 24) {
                navigationGroup("Workspace", sections: [.capture, .recorder, .library])
                navigationGroup("Preferences", sections: [.hotkeys, .mouseKeyboard, .settings])
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 16)

            sidebarFooter
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
        }
        .frame(width: GoatTheme.sidebarWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(GoatTheme.sidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(GoatTheme.hairline)
                .frame(width: 1)
                .ignoresSafeArea()
        }
    }

    private var brand: some View {
        HStack(spacing: 11) {
            GoatLogo(size: 32)
            Text("Goatd")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(GoatTheme.ink)
        }
    }

    private func navigationGroup(_ title: String, sections: [AppSection]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(GoatTheme.mutedText)
                .padding(.leading, 11)
                .padding(.bottom, 3)
                .accessibilityAddTraits(.isHeader)
            ForEach(sections) { section in
                sidebarRow(section)
            }
        }
    }

    private func sidebarRow(_ section: AppSection) -> some View {
        let selected = app.section == section
        let foreground = selected ? GoatTheme.paper : GoatTheme.ink
        return Button {
            app.section = section
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 20)
                    .foregroundStyle(selected ? foreground : GoatTheme.mutedText)
                Text(section.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(foreground)
                Spacer(minLength: 6)
                if section == .recorder, app.recorder.phase != .idle {
                    Circle()
                        .fill(foreground)
                        .frame(width: 7, height: 7)
                }
                if section == .mouseKeyboard, app.inputSharing.hasIncomingPairingRequest {
                    Circle()
                        .fill(foreground)
                        .frame(width: 7, height: 7)
                }
                if section == .library, app.library.items.count > 0 {
                    Text("\(app.library.items.count)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(selected ? foreground : GoatTheme.mutedText)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                selected ? GoatTheme.ink : (hoveredSection == section ? GoatTheme.hover : .clear),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside { hoveredSection = section }
            else if hoveredSection == section { hoveredSection = nil }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let release = app.updater.available { updateButton(release) }

            Button {
                app.toggleKeepAwake()
            } label: {
                HStack(spacing: 9) {
                    KeepAwakeMark(isOn: app.keepAwake.isActive, since: app.keepAwake.switchedAt, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.keepAwake.isActive ? "Keeping awake" : "Keep awake is off")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(app.keepAwakeDetail)
                            .font(.system(size: 11))
                            .foregroundStyle(GoatTheme.mutedText)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(app.keepAwake.isActive ? "Turn keep awake off" : "Turn keep awake on")

            if app.recorder.phase != .idle {
                recordingMiniStatus
            }
        }
    }

    /// Filled, unlike everything else in the sidebar, because it is there only when
    /// something is waiting for a click.
    private func updateButton(_ release: AppRelease) -> some View {
        Button { app.updater.install() } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.updater.phase == .idle ? "Update to \(release.version)" : "Updating to \(release.version)")
                        .font(.system(size: 12, weight: .semibold))
                    Text(app.updateDetail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .opacity(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(GoatTheme.paper)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(GoatTheme.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(app.updater.phase == .idle)
    }

    private var recordingMiniStatus: some View {
        Button {
            app.section = .recorder
        } label: {
            HStack(spacing: 8) {
                Image(systemName: app.recorder.phase == .recording ? "record.circle.fill" : "clock.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(app.recorder.phase == .recording ? GoatTheme.ink : GoatTheme.mutedText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.recorder.phase == .recording
                         ? "Recording \(DurationFormat.clock(app.recorder.elapsed))"
                         : app.recorder.phaseLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(app.recorder.activeMode?.title ?? "Goatd")
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                GoatTheme.field,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Page

    @ViewBuilder
    private var page: some View {
        switch app.section {
        case .recorder:
            RecorderPage()
        case .library:
            LibraryPage()
        case .capture:
            CapturePage()
        case .hotkeys:
            HotkeysPage()
        case .mouseKeyboard:
            MouseKeyboardPage()
        case .settings:
            SettingsPage()
        }
    }

    // MARK: - Toasts

    private var toastStack: some View {
        VStack(spacing: 8) {
            ForEach(app.toasts) { toast in
                ToastView(toast: toast, takesUndoKey: toast.id == app.toasts.last { $0.undo != nil }?.id) {
                    app.dismissToast(toast.id)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: app.toasts)
    }
}

/// A single toast pill. Errors have a heavier outline and stay a little longer.
private struct ToastView: View {
    let toast: ToastItem
    /// ⌘Z undoes the newest one.
    let takesUndoKey: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: toast.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(GoatTheme.ink)
            Text(toast.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let undo = toast.undo {
                Button {
                    onDismiss()
                    undo()
                } label: {
                    Text("Undo")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(GoatTheme.ink)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(takesUndoKey ? KeyboardShortcut("z", modifiers: .command) : nil)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(GoatTheme.mutedText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverTip("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            Capsule().fill(GoatTheme.cardRaised).shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        }
        .overlay(
            Capsule()
                .strokeBorder(toast.style == .error ? GoatTheme.ink : GoatTheme.hairline, lineWidth: 1)
        )
        .frame(maxWidth: 520)
    }
}

/// Drives the menu bar icon from recording state. It observes the coordinator
/// directly because MenuBarExtra labels are separate from the main window's
/// environment.
struct MenuBarLabel: View {
    @ObservedObject var recorder: RecordingCoordinator
    @ObservedObject var keepAwake: KeepAwakeManager
    @ObservedObject var updater: Updater

    var body: some View {
        if recorder.phase == .idle, keepAwake.justTurnedOff {
            Image(nsImage: Self.offMark)
        } else if recorder.phase == .idle, updater.available != nil {
            Image(nsImage: keepAwake.isActive ? Self.awakeWithUpdate : Self.goatWithUpdate)
        } else if let symbol {
            Image(systemName: symbol)
        } else {
            Image(nsImage: GoatMark.menuBarImage)
        }
    }

    /// The menu bar draws symbols in its own color unless the image is not a template.
    private static let offMark: NSImage = {
        let style = NSImage.SymbolConfiguration(pointSize: 14, weight: .bold)
            .applying(.init(paletteColors: [.systemRed]))
        let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Keep awake is off")?
            .withSymbolConfiguration(style) ?? NSImage()
        image.isTemplate = false
        return image
    }()

    private static let goatWithUpdate = GoatMark.withDot(GoatMark.menuBarImage)
    private static let awakeWithUpdate = GoatMark.withDot(
        NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) ?? NSImage()
    )

    /// The symbol for the current activity, or nil to show the goat.
    private var symbol: String? {
        switch recorder.phase {
        case .recording, .stopping, .exporting: "record.circle.fill"
        case .countdown, .preparing: "timer"
        case .idle: keepAwake.isActive ? "bolt.fill" : nil
        }
    }
}

/// Menu bar extra content: quick access to every capture action while the main
/// window is closed or behind other apps.
struct MenuBarMenu: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        Group {
            if let release = app.updater.available {
                Button(app.updater.phase == .idle ? "Update to Goatd \(release.version)" : app.updateDetail) { app.updater.install() }
                    .disabled(app.updater.phase != .idle)
                Divider()
            }

            switch app.recorder.phase {
            case .idle:
                Button("Start recording  (\(shortcut(.toggleRecording)))") { app.toggleRecording() }
            case .recording:
                Button("Stop recording  (\(shortcut(.toggleRecording)))") { app.recorder.stopRecording() }
                Text("Recording \(DurationFormat.clock(app.recorder.elapsed))")
            case .countdown, .preparing:
                Button("Cancel recording") { app.recorder.cancel() }
                Text(app.recorder.phaseLabel)
            case .stopping, .exporting:
                Text(app.recorder.phaseLabel)
                    .disabled(true)
            }

            Divider()

            flow("Capture area", .shootArea, .area)
            flow("Capture window", .shootWindow, .window)
            flow("Capture full screen", .shootFullScreen, .fullScreen)
            flow("Capture scrolling page", .shootScrolling, .scrolling)
            flow("Copy text from screen", .shootText, .text)
            flow("Repeat last area", .repeatArea, .repeatArea)
            Button(label("Reopen last capture", .reopenLast)) { app.screenshots.reopenLast() }
            Button(label("Edit clipboard image", .openClipboard)) { app.screenshots.editClipboard() }

            Divider()

            Button(app.keepAwake.isActive ? "Turn keep awake off" : "Turn keep awake on") {
                app.toggleKeepAwake()
            }
            Toggle("Stay awake with the lid closed", isOn: app.binding(\.keepAwakeWithLidClosed))

            Divider()

            if let peer = app.inputSharing.incomingPairingPeerName {
                Button("Approve pairing with \(peer)…") { app.showMainWindow(.mouseKeyboard) }
                Divider()
            }

            if app.inputSharing.isConnected {
                Button(label("Move mouse and keyboard to \(app.inputSharing.peerName)", .switchMac)) { app.switchMac() }
                    .disabled(!app.inputSharing.canSwitch)
                Divider()
            }

            Button("Open Goatd") { app.showMainWindow() }
            Button("Settings…") { app.showMainWindow(.settings) }
            Button("Quit Goatd") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .disabled(app.capturingHotKey != nil)
    }

    /// Shortcuts are global and changeable, so they are part of the title. A
    /// SwiftUI key equivalent would register a second, menu-only shortcut.
    private func label(_ title: String, _ action: HotKeyAction) -> String {
        app.prefs.hotkey(for: action).map { "\(title)  (\($0.displayString))" } ?? title
    }

    private func flow(_ title: String, _ action: HotKeyAction, _ flow: ScreenshotFlow) -> some View {
        Button(label(title, action)) { app.capture(flow) }
    }

    private func shortcut(_ action: HotKeyAction) -> String {
        app.prefs.hotkey(for: action)?.displayString ?? "unassigned"
    }
}
