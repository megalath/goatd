import AppKit
import GoatdCore
import SwiftUI

/// Everything that is not part of a single take: appearance,
/// privacy grants, keep-awake and capture folders.
struct SettingsPage: View {
    @EnvironmentObject private var app: AppState

    private var prefs: AppPreferences { app.prefs }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageTitle(
                    title: "Settings",
                    subtitle: "Keep awake, privacy access, appearance and folders."
                )
                keepAwakeCard
                permissionsCard
                generalCard
                foldersCard
                aboutCard
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear { app.refreshPermissions() }
    }

    // MARK: - Permissions

    private var permissionsCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(
                    title: "Privacy & permissions",
                    subtitle: "macOS requires explicit access. After granting Screen Recording, quit and relaunch Goatd."
                )

                permissionRow(
                    symbol: "rectangle.dashed.badge.record",
                    title: "Screen Recording",
                    detail: "Record the screen and take screenshots.",
                    granted: app.permissions.screenRecording,
                    pending: false,
                    primaryTitle: app.permissions.screenRecording ? "Open Settings" : "Request Access",
                    primaryAction: {
                        if app.permissions.screenRecording {
                            app.openPrivacySettings(.screenRecording)
                        } else {
                            app.requestScreenRecordingAccess()
                        }
                    },
                    secondaryTitle: app.permissions.screenRecording ? nil : "System Settings",
                    secondaryAction: app.permissions.screenRecording ? nil : { app.openPrivacySettings(.screenRecording) }
                )
                Divider().overlay(GoatTheme.hairline)
                permissionRow(
                    symbol: "video",
                    title: "Camera",
                    detail: "Preview yourself and record camera video.",
                    granted: app.permissions.cameraGranted,
                    pending: app.permissions.camera == .notDetermined,
                    primaryTitle: app.permissions.camera == .notDetermined ? "Allow Camera" : (app.permissions.cameraGranted ? "Open Settings" : "Open Settings"),
                    primaryAction: {
                        if app.permissions.camera == .notDetermined {
                            Task { await app.requestCameraAccess() }
                        } else {
                            app.openPrivacySettings(.camera)
                        }
                    },
                    secondaryTitle: app.permissions.camera == .notDetermined ? "System Settings" : nil,
                    secondaryAction: app.permissions.camera == .notDetermined ? { app.openPrivacySettings(.camera) } : nil
                )
                Divider().overlay(GoatTheme.hairline)
                permissionRow(
                    symbol: "mic",
                    title: "Microphone",
                    detail: "Mix your voice into recordings.",
                    granted: app.permissions.microphoneGranted,
                    pending: app.permissions.microphone == .notDetermined,
                    primaryTitle: app.permissions.microphone == .notDetermined ? "Allow Microphone" : "Open Settings",
                    primaryAction: {
                        if app.permissions.microphone == .notDetermined {
                            Task { await app.requestMicrophoneAccess() }
                        } else {
                            app.openPrivacySettings(.microphone)
                        }
                    },
                    secondaryTitle: app.permissions.microphone == .notDetermined ? "System Settings" : nil,
                    secondaryAction: app.permissions.microphone == .notDetermined ? { app.openPrivacySettings(.microphone) } : nil
                )
                Divider().overlay(GoatTheme.hairline)
                permissionRow(
                    symbol: "keyboard",
                    title: "Accessibility",
                    detail: "Optional. Lets Goatd share the mouse and keyboard with another Mac, paste your saved text, and scroll the page in a scrolling capture.",
                    granted: app.permissions.accessibility,
                    pending: false,
                    primaryTitle: app.permissions.accessibility ? "Open Settings" : "Request Access",
                    primaryAction: app.permissions.accessibility
                        ? { app.openPrivacySettings(.accessibility) }
                        : { app.permissions.requestAccessibility() },
                    secondaryTitle: nil,
                    secondaryAction: nil
                )
                HStack {
                    Text(app.permissions.accessibility
                         ? "Accessibility is granted."
                         : "If a hotkey does nothing, check that no other app owns the same combination.")
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                    Spacer()
                    Button("Refresh status") { app.refreshPermissions() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func permissionRow(
        symbol: String,
        title: String,
        detail: String,
        granted: Bool,
        pending: Bool,
        primaryTitle: String,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String?,
        secondaryAction: (() -> Void)?
    ) -> some View {
        HStack(spacing: 12) {
            GoatIcon(symbol: symbol, size: 34, isMuted: !granted)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    StatusPill(
                        text: granted ? "Granted" : (pending ? "Not asked" : "Not granted"),
                        isActive: granted
                    )
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(GoatTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(SecondaryButtonStyle())
            }
            Button(primaryTitle, action: primaryAction)
                .buttonStyle(granted ? AnyButtonStyle(SecondaryButtonStyle()) : AnyButtonStyle(PrimaryButtonStyle()))
        }
    }

    // MARK: - Keep awake

    private var keepAwakeCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    KeepAwakeMark(isOn: app.keepAwake.isActive, since: app.keepAwake.switchedAt, size: 64)
                    SectionHeader(
                        title: app.keepAwake.isActive ? "Keeping this Mac awake" : "Keep awake is off",
                        subtitle: app.keepAwake.isActive ? "The screen stays on too, until you turn it off." : "Keeps this Mac and its screen on until you turn it off."
                    )
                    Spacer(minLength: 12)
                    Button { app.toggleKeepAwake() } label: { Text(app.keepAwake.isActive ? "Turn off" : "Turn on").frame(width: 50) }
                        .buttonStyle(app.keepAwake.isActive ? AnyButtonStyle(SecondaryButtonStyle()) : AnyButtonStyle(PrimaryButtonStyle()))
                }
                if let error = app.keepAwake.lastError {
                    Text(error)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(GoatTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("When I close the lid").font(.system(size: 13, weight: .medium))
                    HStack(spacing: 12) {
                        OptionTile(
                            title: "Go to sleep",
                            subtitle: "Sleeps as usual when you close the lid.",
                            symbol: "moon",
                            isSelected: !prefs.keepAwakeWithLidClosed
                        ) { app.prefs.keepAwakeWithLidClosed = false }
                        OptionTile(
                            title: "Stay awake",
                            subtitle: "Keeps running. In a bag it gets warm and drains the battery.",
                            symbol: "bolt",
                            isSelected: prefs.keepAwakeWithLidClosed
                        ) { app.prefs.keepAwakeWithLidClosed = true }
                    }
                    if app.keepAwake.isActive, prefs.keepAwakeWithLidClosed, app.keepAwake.needsLidPermission {
                        SettingRow(
                            title: "Stay awake when you plug in the charger",
                            detail: app.keepAwake.permissionFailed
                                ? "The permission was not saved. With the lid closed, plugging in still puts this Mac to sleep."
                                : "With the lid closed, plugging in puts this Mac to sleep. macOS asks for your password once."
                        ) {
                            Button(app.keepAwake.permissionFailed ? "Try again" : "Allow") { app.keepAwake.allowWithLidClosed() }
                                .buttonStyle(PrimaryButtonStyle())
                                .fixedSize()
                                .disabled(app.keepAwake.isAskingForPermission)
                                .opacity(app.keepAwake.isAskingForPermission ? 0.4 : 1)
                        }
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    // MARK: - General

    private var generalCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(
                    title: "General",
                    subtitle: "How Goatd looks and when it starts. Capture behavior is on the Screenshots page."
                )
                SettingRow(title: "Appearance", detail: "System follows your Mac's light or dark mode.") {
                    Picker("", selection: app.binding(\.appearance)) {
                        ForEach(AppAppearance.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
                SettingRow(title: "Open at login", detail: "Keeps the shortcuts available after a restart.") {
                    Toggle("Open at login", isOn: Binding(
                        get: { app.launchesAtLogin }, set: { app.setLaunchesAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.goat)
                    .controlSize(.small)
                }
                SettingRow(title: "Look for updates", detail: "Asks GitHub for the newest version a few times a day. Nothing installs until you click.") {
                    Toggle("Look for updates", isOn: app.binding(\.checksForUpdates))
                        .labelsHidden()
                        .toggleStyle(.goat)
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Folders

    private var foldersCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(
                    title: "Saving",
                    subtitle: "Where finished files live. Existing files stay where they are when you change a folder."
                )
                folderRow(
                    title: "Recordings",
                    detail: app.abbreviatedPath(prefs.recordingsFolderURL),
                    kind: .recordings,
                    url: prefs.recordingsFolderURL
                )
                Divider().overlay(GoatTheme.hairline)
                folderRow(
                    title: "Screenshots",
                    detail: app.abbreviatedPath(prefs.screenshotsFolderURL),
                    kind: .screenshots,
                    url: prefs.screenshotsFolderURL
                )
            }
        }
    }

    private func folderRow(title: String, detail: String, kind: CaptureFolderKind, url: URL) -> some View {
        HStack(spacing: 12) {
            GoatIcon(symbol: "folder", size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(GoatTheme.mutedText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Button("Reveal") { app.reveal(url) }
                .buttonStyle(SecondaryButtonStyle())
            Button("Choose…") { app.chooseFolder(for: kind) }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    // MARK: - About

    private var aboutCard: some View {
        GoatCard(padding: 18) {
            HStack(spacing: 14) {
                GoatLogo(size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Goatd")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                    Text("Version \(app.appVersion) · Loom-style recording, Shottr-style screenshots and keep-awake for macOS.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(GoatTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                StatusPill(text: "Local only · no account")
                if let release = app.updater.available {
                    Button(app.updater.phase == .idle ? "Update to \(release.version)" : app.updateDetail) { app.updater.install() }
                        .buttonStyle(PrimaryButtonStyle())
                        .fixedSize()
                        .disabled(app.updater.phase != .idle)
                } else {
                    Button(updateCheckTitle) { Task { await app.updater.check() } }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(app.updater.isChecking)
                        .help("Look for a newer version")
                }
            }
        }
    }

    private var updateCheckTitle: String {
        if app.updater.isChecking { return "Checking…" }
        if app.updater.checkFailed { return "Could not check. Try again" }
        return app.updater.lastCheck == nil ? "Check for updates" : "Up to date"
    }
}

/// Type-erased ButtonStyle so one row can switch between primary and
/// secondary styles without duplicating its body.
private struct AnyButtonStyle: ButtonStyle {
    private let makeBodyClosure: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        makeBodyClosure = { configuration in
            AnyView(style.makeBody(configuration: configuration))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        makeBodyClosure(configuration)
    }
}
