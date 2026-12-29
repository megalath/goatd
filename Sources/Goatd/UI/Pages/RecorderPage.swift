import GoatdCore
import SwiftUI

/// The recording studio: choose camera, screen or both; preview the live
/// camera and bubble placement; start/stop takes; and tune every recording
/// preference in one scrollable page.
struct RecorderPage: View {
    @EnvironmentObject private var app: AppState

    private var recorder: RecordingCoordinator { app.recorder }
    private var prefs: AppPreferences { app.prefs }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                modeRow
                permissionSection
                controlCard
                if let error = recorder.lastError {
                    errorBanner(error)
                }
                settingsGrid
            }
            .frame(maxWidth: 1060, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear { app.beginCameraPreviewIfNeeded() }
        .onDisappear { app.endCameraPreviewIfNeeded() }
    }

    // MARK: - Header and modes

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            PageTitle(
                title: "Recorder",
                subtitle: "Choose what to record and check your audio."
            )
            Spacer(minLength: 12)
            StatusPill(text: statusText, isActive: recorder.phase != .idle)
                .padding(.top, 6)
        }
    }

    private var statusText: String {
        switch recorder.phase {
        case .idle: "Ready"
        case .countdown(let remaining): "Starts in \(remaining)s"
        case .preparing: "Preparing"
        case .recording: "Recording \(DurationFormat.clock(recorder.elapsed))"
        case .stopping: "Finishing"
        case .exporting: "Exporting"
        }
    }

    private var modeRow: some View {
        HStack(spacing: 12) {
            ForEach(RecordingMode.allCases) { mode in
                OptionTile(
                    title: mode.title,
                    subtitle: modeHint(mode),
                    symbol: mode.symbolName,
                    isSelected: prefs.recordingMode == mode
                ) {
                    guard !recorder.isBusy, prefs.recordingMode != mode else { return }
                    app.prefs.recordingMode = mode
                }
            }
        }
        .disabled(recorder.isBusy)
        .opacity(recorder.isBusy ? 0.68 : 1)
        .animation(.easeOut(duration: 0.16), value: prefs.recordingMode)
    }

    private func modeHint(_ mode: RecordingMode) -> String {
        switch mode {
        case .camera: "Video from your camera"
        case .screen: "Full display or selected area"
        case .screenAndCamera: "Screen with a camera bubble"
        }
    }

    // MARK: - Permissions

    private enum MissingPermission: String, Identifiable {
        case screen
        case camera
        case microphone

        var id: String { rawValue }
    }

    private var missingPermissions: [MissingPermission] {
        var result: [MissingPermission] = []
        let mode = prefs.recordingMode
        if mode.recordsScreen, !app.permissions.screenRecording {
            result.append(.screen)
        }
        if mode.recordsCamera, !app.permissions.cameraGranted {
            result.append(.camera)
        }
        if prefs.captureMicrophone, !app.permissions.microphoneGranted {
            result.append(.microphone)
        }
        return result
    }

    @ViewBuilder
    private var permissionSection: some View {
        if !missingPermissions.isEmpty {
            VStack(spacing: 10) {
                ForEach(missingPermissions) { permission in
                    permissionBanner(for: permission)
                }
            }
        }
    }

    @ViewBuilder
    private func permissionBanner(for permission: MissingPermission) -> some View {
        switch permission {
        case .screen:
            RecorderPermissionBanner(
                symbol: "rectangle.dashed.badge.record",
                title: "Screen Recording access is off",
                detail: "Enable Goatd under Privacy & Security → Screen Recording, then relaunch Goatd.",
                primaryTitle: "Open Settings",
                primaryAction: { app.openPrivacySettings(.screenRecording) },
                secondaryTitle: app.permissions.screenRecording ? nil : "Request Access",
                secondaryAction: { app.requestScreenRecordingAccess() }
            )
        case .camera:
            RecorderPermissionBanner(
                symbol: "video.slash.fill",
                title: "Camera access is off",
                detail: app.permissions.camera == .notDetermined
                    ? "Allow Goatd to preview and record your camera."
                    : "Enable Goatd in System Settings → Privacy & Security → Camera. If you just granted it, relaunch Goatd.",
                primaryTitle: app.permissions.camera == .notDetermined ? "Allow Camera" : "Open Settings",
                primaryAction: {
                    if app.permissions.camera == .notDetermined {
                        Task { await app.requestCameraAccess() }
                    } else {
                        app.openPrivacySettings(.camera)
                    }
                },
                secondaryTitle: app.permissions.camera == .notDetermined ? "Open Settings" : nil,
                secondaryAction: app.permissions.camera == .notDetermined ? { app.openPrivacySettings(.camera) } : nil
            )
        case .microphone:
            RecorderPermissionBanner(
                symbol: "mic.slash.fill",
                title: "Microphone access is off",
                detail: app.permissions.microphone == .notDetermined
                    ? "Allow access or turn off Microphone under Audio."
                    : "Allow Goatd under Privacy & Security → Microphone or turn off Microphone under Audio.",
                primaryTitle: app.permissions.microphone == .notDetermined ? "Allow Microphone" : "Open Settings",
                primaryAction: {
                    if app.permissions.microphone == .notDetermined {
                        Task { await app.requestMicrophoneAccess() }
                    } else {
                        app.openPrivacySettings(.microphone)
                    }
                },
                secondaryTitle: app.permissions.microphone == .notDetermined ? "Open Settings" : nil,
                secondaryAction: app.permissions.microphone == .notDetermined ? { app.openPrivacySettings(.microphone) } : nil
            )
        }
    }

    // MARK: - Control card

    private var controlCard: some View {
        GoatCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 20) {
                    Color.black
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay { previewCanvas }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(minWidth: 340)
                    controlsColumn
                        .frame(minWidth: 264, maxWidth: 388, alignment: .leading)
                }
                if prefs.recordingMode.recordsScreen {
                    Divider().overlay(GoatTheme.hairline)
                    displayRow
                }
            }
        }
    }

    private var previewCanvas: some View {
        ZStack {
            switch prefs.recordingMode {
            case .camera:
                cameraOnlyPreview
            case .screen:
                screenOnlyPreview
            case .screenAndCamera:
                bubbleCompositionPreview
            }
        }
        .overlay(alignment: .topLeading) {
            if prefs.recordingMode == .camera && prefs.mirrorCamera && app.permissions.cameraGranted && !app.camera.cameraDevices.isEmpty {
                Label("Mirrored", systemImage: "arrow.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(12)
            }
        }
    }

    @ViewBuilder
    private var cameraOnlyPreview: some View {
        if app.permissions.cameraGranted {
            if app.camera.cameraDevices.isEmpty {
                cameraPlaceholder(
                    symbol: "video.slash",
                    title: "No camera found",
                    detail: "Connect a camera or use your iPhone via Continuity Camera, then reopen Goatd."
                )
            } else {
                CameraPreviewView(service: app.camera, mirror: prefs.mirrorCamera)
                    .background(Color.black)
            }
        } else if app.permissions.camera == .notDetermined {
            cameraPlaceholder(
                symbol: "person.crop.circle",
                title: "Preview yourself here",
                detail: "Allow camera access to see your live camera feed.",
                buttonTitle: "Allow Camera",
                action: { Task { await app.requestCameraAccess() } }
            )
        } else {
            cameraPlaceholder(
                symbol: "video.slash.fill",
                title: "Camera access is off",
                detail: "Enable Goatd in System Settings → Privacy & Security → Camera.",
                buttonTitle: "Open Settings",
                action: { app.openPrivacySettings(.camera) }
            )
        }
    }

    private func cameraPlaceholder(
        symbol: String,
        title: String,
        detail: String,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.white)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.80))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 290)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(PrimaryButtonStyle())
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color(white: 0.13), Color(white: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var activeDisplay: DisplayOption? {
        if let id = recorder.selectedDisplayID, let match = recorder.displays.first(where: { $0.id == id }) {
            return match
        }
        return recorder.displays.first
    }

    private var screenOnlyPreview: some View {
        ZStack {
            previewBackground
            VStack(spacing: 8) {
                Image(systemName: "display")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                if let display = activeDisplay {
                    Text(display.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("\(Int(display.pixelSize.width)) × \(Int(display.pixelSize.height)) px · full display")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.80))
                } else {
                    Text("No display available")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .padding(16)
            .multilineTextAlignment(.center)
        }
    }

    private var bubbleCompositionPreview: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let rect = CameraBubbleLayout.rect(
                in: size,
                position: prefs.cameraBubblePosition,
                diameterFraction: prefs.cameraBubbleSize
            )
            ZStack(alignment: .topLeading) {
                desktopBackdrop
                Group {
                    if app.permissions.cameraGranted && !app.camera.cameraDevices.isEmpty {
                        CameraPreviewView(service: app.camera, mirror: prefs.mirrorCamera)
                            .frame(width: rect.width, height: rect.height)
                            .background(Color.black)
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [Color(white: 0.24), Color(white: 0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: app.permissions.cameraGranted ? "video.slash" : "person.fill")
                                .font(.system(size: max(16, rect.width * 0.38), weight: .semibold))
                                .foregroundStyle(.white.opacity(0.80))
                        }
                        .frame(width: rect.width, height: rect.height)
                    }
                }
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.92), lineWidth: 2))
                .shadow(color: .black.opacity(0.4), radius: 7, y: 3)
                .offset(x: rect.minX, y: rect.minY)
                .animation(.easeOut(duration: 0.2), value: rect)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    private var previewBackground: some View {
        LinearGradient(
            colors: [Color(white: 0.17), Color(white: 0.11)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Stand-in window for positioning the camera without recording the screen.
    private var desktopBackdrop: some View {
        ZStack {
            previewBackground
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Circle().fill(Color.white.opacity(0.24)).frame(width: 7, height: 7)
                    Circle().fill(Color.white.opacity(0.24)).frame(width: 7, height: 7)
                    Circle().fill(Color.white.opacity(0.24)).frame(width: 7, height: 7)
                }
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.18)).frame(width: 150, height: 10)
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.09)).frame(width: 220, height: 8)
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.09)).frame(width: 184, height: 8)
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.09)).frame(width: 204, height: 8)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 300, height: 168, alignment: .topLeading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
            )
        }
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch recorder.phase {
            case .idle:
                idleControls
            case .countdown, .preparing:
                busyStatus(
                    title: recorder.phaseLabel,
                    detail: "Get ready. Press Esc or the shortcut to cancel."
                )
                Button("Cancel") { recorder.cancel() }
                    .buttonStyle(SecondaryButtonStyle())
            case .recording:
                HStack(spacing: 10) {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(GoatTheme.ink)
                        .symbolEffect(.pulse, options: .repeating)
                    Text(DurationFormat.clock(recorder.elapsed))
                        .font(.system(size: 36, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                Text("Recording \(prefs.recordingMode.title.lowercased())\(activeAreaSuffix)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
                Button {
                    recorder.stopRecording()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                        Text("Stop recording")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                Text("Stop from the floating pill, the menu bar, or \(toggleShortcut).")
                    .font(.system(size: 11))
                    .foregroundStyle(GoatTheme.mutedText)
            case .stopping, .exporting:
                busyStatus(
                    title: recorder.phaseLabel,
                    detail: prefs.recordingMode == .camera
                        ? "Finalizing your camera recording as an MP4."
                        : "Finishing the capture and writing your MP4."
                )
            }

            HStack(spacing: 8) {
                if prefs.recordingMode.recordsScreen {
                    Button {
                        app.recordArea()
                    } label: {
                        Label("Record area…", systemImage: "viewfinder")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(recorder.isBusy || app.screenshots.isInteracting)
                    .help("Drag over part of the screen and record just that area.")
                }
                Button {
                    app.section = .library
                } label: {
                    Label("Library", systemImage: "square.stack.3d.up")
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(summaryLine)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if recorder.phase == .idle {
                    Label(app.abbreviatedPath(prefs.recordingsFolderURL), systemImage: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(GoatTheme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(prefs.recordingsFolderURL.path)
                }
            }
        }
    }

    private var activeAreaSuffix: String {
        if let size = recorder.activeAreaSize {
            return " · area \(Int(size.width))×\(Int(size.height)) pt"
        }
        return ""
    }

    private var toggleShortcut: String {
        prefs.hotkey(for: .toggleRecording)?.displayString ?? "the shortcut"
    }

    private var idleControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                app.toggleRecording()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Start recording")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(app.screenshots.isInteracting)

            if let shortcut = prefs.hotkey(for: .toggleRecording) {
                Text("Global shortcut  \(shortcut.displayString)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
            }
        }
    }

    private func busyStatus(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
            }
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(GoatTheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summaryLine: String {
        var parts: [String] = []
        switch prefs.recordingMode {
        case .camera:
            parts.append(prefs.captureMicrophone ? "Microphone audio" : "No audio")
        case .screen, .screenAndCamera:
            parts.append("\(prefs.recordingQuality.title) · \(prefs.recordingFrameRate) fps")
            parts.append(audioSummary)
            parts.append(prefs.showCursor ? "Pointer shown" : "Pointer hidden")
        }
        return parts.joined(separator: " · ")
    }

    private var audioSummary: String {
        switch (prefs.captureMicrophone, prefs.captureSystemAudio) {
        case (true, true): "Mic + system audio"
        case (true, false): "Microphone only"
        case (false, true): "System audio only"
        case (false, false): "Silent"
        }
    }

    private var displayRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "display")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(GoatTheme.mutedText)
            if recorder.displays.count > 1 {
                Text("Display")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
                Picker("Display", selection: Binding(
                    get: { recorder.selectedDisplayID ?? recorder.displays.first?.id ?? 0 },
                    set: { app.selectDisplay($0) }
                )) {
                    ForEach(recorder.displays) { display in
                        Text("\(display.name) · \(Int(display.pixelSize.width))×\(Int(display.pixelSize.height))")
                            .tag(display.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 320)
                .disabled(recorder.isBusy)
            } else if let display = activeDisplay {
                Text("Display · \(display.name) · \(Int(display.pixelSize.width))×\(Int(display.pixelSize.height)) px")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
            } else {
                Text("No display detected")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
            }
            Spacer(minLength: 12)
            if let size = recorder.activeAreaSize {
                StatusPill(text: "Area \(Int(size.width)) × \(Int(size.height)) pt")
            } else {
                Text(prefs.recordingMode == .screen ? "Records the whole display" : "Bubble sits inside the full display")
                    .font(.system(size: 11.5))
                    .foregroundStyle(GoatTheme.mutedText)
            }
        }
    }

    // MARK: - Error

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(GoatTheme.ink)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(GoatTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Settings

    private var settingsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 330), spacing: 14, alignment: .top)],
            alignment: .leading,
            spacing: 14
        ) {
            if prefs.recordingMode.recordsScreen {
                screenCaptureCard
            }
            audioCard
            if prefs.recordingMode.recordsCamera {
                cameraCard
            }
            countdownFolderCard
        }
    }

    private var screenCaptureCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Screen capture")
                SettingRow(title: "Quality") {
                    Picker("", selection: app.binding(\.recordingQuality)) {
                        ForEach(RecordingQuality.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 136)
                }
                SettingRow(title: "Frame rate") {
                    Picker("", selection: app.binding(\.recordingFrameRate)) {
                        Text("24 fps").tag(24)
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .labelsHidden()
                    .frame(width: 116)
                }
                SettingRow(title: "Show pointer") {
                    Toggle("", isOn: app.binding(\.showCursor))
                        .labelsHidden()
                        .toggleStyle(.goat)
                        .controlSize(.small)
                }
                SettingRow(title: "Exclude Goatd windows") {
                    Toggle("", isOn: app.binding(\.excludeGoatdWindows))
                        .labelsHidden()
                        .toggleStyle(.goat)
                        .controlSize(.small)
                }
            }
        }
        .disabled(recorder.isBusy)
        .opacity(recorder.isBusy ? 0.75 : 1)
    }

    private var audioCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Audio")
                SettingRow(title: "Microphone") {
                    Toggle("", isOn: Binding(
                        get: { app.prefs.captureMicrophone },
                        set: { app.setCaptureMicrophone($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.goat)
                    .controlSize(.small)
                }
                SettingRow(title: "Input device") {
                    Picker("", selection: app.binding(\.microphoneDeviceID)) {
                        Text("System default").tag(String?.none)
                        ForEach(app.camera.microphoneDevices) { device in
                            Text(device.name).tag(String?.some(device.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 186)
                    .disabled(!prefs.captureMicrophone || app.camera.microphoneDevices.isEmpty)
                }
                if prefs.recordingMode.recordsScreen {
                    SettingRow(title: "System audio", detail: "Sound from apps and calls on this Mac.") {
                        Toggle("", isOn: app.binding(\.captureSystemAudio))
                            .labelsHidden()
                            .toggleStyle(.goat)
                            .controlSize(.small)
                    }
                    Text("System audio requires Screen Recording access. On macOS 27, both sources share one track.")
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Select a screen mode to include system audio.")
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(recorder.isBusy)
        .opacity(recorder.isBusy ? 0.75 : 1)
    }

    private var cameraCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Camera")
                SettingRow(title: "Camera device") {
                    Picker("", selection: app.binding(\.cameraDeviceID)) {
                        Text("System default").tag(String?.none)
                        ForEach(app.camera.cameraDevices) { device in
                            Text(device.name).tag(String?.some(device.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 186)
                }
                SettingRow(title: "Mirror camera", detail: "Flip the preview and recording horizontally.") {
                    Toggle("", isOn: app.binding(\.mirrorCamera))
                        .labelsHidden()
                        .toggleStyle(.goat)
                        .controlSize(.small)
                }
                if prefs.recordingMode == .screenAndCamera {
                    SettingRow(
                        title: "Bubble size",
                        detail: "\(Int((prefs.cameraBubbleSize * 100).rounded()))% of the recording height"
                    ) {
                        Slider(value: app.binding(\.cameraBubbleSize), in: 0.12...0.40, step: 0.01)
                            .frame(width: 148)
                    }
                    SettingRow(title: "Bubble position") {
                        Picker("", selection: app.binding(\.cameraBubblePosition)) {
                            ForEach(CameraBubblePosition.allCases) { position in
                                Text(position.title).tag(position)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 148)
                    }
                }
            }
        }
        .disabled(recorder.isBusy)
        .opacity(recorder.isBusy ? 0.75 : 1)
    }

    private var countdownFolderCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Countdown & saving")
                SettingRow(title: "Countdown") {
                    Picker("", selection: app.binding(\.countdownSeconds)) {
                        Text("Off").tag(0)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                        Text("10 seconds").tag(10)
                    }
                    .labelsHidden()
                    .frame(width: 136)
                }
                SettingRow(
                    title: "Recordings folder",
                    detail: app.abbreviatedPath(prefs.recordingsFolderURL)
                ) {
                    HStack(spacing: 6) {
                        Button("Choose…") { app.chooseFolder(for: .recordings) }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("Reveal") { app.reveal(prefs.recordingsFolderURL) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                SettingRow(title: "Record hotkey", detail: "Starts or stops a take from anywhere.") {
                    Text(prefs.hotkey(for: .toggleRecording)?.displayString ?? "Unassigned")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(GoatTheme.hairline, lineWidth: 1)
                        )
                }
            }
        }
        .disabled(recorder.isBusy)
        .opacity(recorder.isBusy ? 0.75 : 1)
    }
}

/// Inline permission callout used by the Recorder page when a required grant
/// is missing. Primary action comes last (right) to match macOS button order.
private struct RecorderPermissionBanner: View {
    let symbol: String
    let title: String
    let detail: String
    let primaryTitle: String
    let primaryAction: () -> Void
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            GoatIcon(symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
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
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(14)
        .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(GoatTheme.hairline, lineWidth: 1)
        )
    }
}
