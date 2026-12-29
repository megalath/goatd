import AppKit
import Combine
import GoatdCore
import SwiftUI

/// Screenshots home: the capture shortcuts, what happens after
/// a capture, and recent captures that can be reopened with their marks.
struct CapturePage: View {
    @EnvironmentObject private var app: AppState
    @StateObject private var shottr = ShottrWatcher()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    PageTitle(title: "Screenshots", subtitle: "Use a shortcut or the menu bar to take a screenshot.")
                    Spacer(minLength: 12)
                    Menu("Edit an image") {
                        Button("Choose a file…") { app.chooseImageToEdit() }
                        Button("From the clipboard") { app.screenshots.editClipboard() }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                }
                if !app.permissions.screenRecording { permissionBanner }
                if !blockedElsewhere.isEmpty { blockedBanner }
                if let running = shottr.running { shottrBanner(running) }
                GoatCard {
                    HStack(alignment: .top, spacing: 20) {
                        shortcuts.frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                        captureSettings.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                RecentCaptures(history: app.screenshots.history)
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear {
            app.hotKeyNotice = nil
            app.permissions.refresh()
        }
        .onDisappear { app.cancelHotKeyCapture() }
    }

    // MARK: Problems that stop captures

    private var permissionBanner: some View {
        banner("Allow Screen Recording", "Turn on Goatd under Privacy & Security → Screen & System Audio Recording, then relaunch. If it is already on, remove it with − and add it again: the switch can belong to an older build.") {
            Button("Open System Settings") {
                app.requestScreenRecordingAccess()
                app.openPrivacySettings(.screenRecording)
            }.buttonStyle(PrimaryButtonStyle())
            Button("Relaunch Goatd") { app.relaunch() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    /// Refused shortcuts that have no row here. The rows report their own.
    private var blockedElsewhere: [HotKeyAction] {
        HotKeyAction.allCases.filter { action in
            app.blockedHotKeys.contains(.action(action)) && !Self.rows.contains { $0.action == action }
        }
    }

    private var blockedBanner: some View {
        let names = blockedElsewhere.map(\.title).joined(separator: ", ")
        return banner("Some shortcuts are taken", "Another app is using the shortcut for: \(names). Quit that app or choose another shortcut.") {
            Button("Open Hotkeys") { app.section = .hotkeys }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private func shottrBanner(_ running: NSRunningApplication) -> some View {
        banner("Shottr is running", "It uses the same shortcuts as Goatd. Quit it, and turn off its launch at login.") {
            Button("Quit Shottr") { running.terminate() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private func banner<Buttons: View>(_ title: String, _ detail: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 12) {
            GoatIcon(symbol: "exclamationmark.triangle", size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(GoatTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons()
        }
        .padding(18)
        .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(GoatTheme.hairline, lineWidth: 1))
    }

    // MARK: Shortcuts

    private static let rows: [(action: HotKeyAction, detail: String)] = [
        (.shootArea, "Drag, or click a window"),
        (.shootScrolling, "A whole page, one image"),
        (.shootText, "Text or a QR code"),
        (.shootFullScreen, "Display under the pointer"),
        (.repeatArea, "Same area as last time"),
    ]

    /// These rows only change shortcuts. Captures start from the shortcuts
    /// themselves or the menu bar, so a click here never takes a screenshot.
    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Shortcuts", subtitle: shortcutStatus)
            VStack(spacing: 0) {
                ForEach(Self.rows, id: \.action) { ShortcutRow(action: $0.action, detail: $0.detail) }
            }
            // Extend hover feedback past the text without indenting the labels.
            .padding(.horizontal, -8)
        }
    }

    private var shortcutStatus: String {
        app.hotKeyNotice ?? (app.capturingHotKey == nil ? "Click a row to change its shortcut." : "Esc cancels. Delete clears.")
    }

    // MARK: Behavior

    private var captureSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "Capture options")
            toggle("Copy to clipboard before editing", \.copyScreenshotToClipboard)
            toggle("Save automatically", \.autoSaveScreenshot)
            toggle("Include mouse pointer", \.screenshotIncludeCursor)
            toggle("Play shutter sound", \.screenshotPlaySound)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Save folder").font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 4)
                    Button("Reveal") { app.reveal(app.prefs.screenshotsFolderURL) }
                    Button("Choose…") { app.chooseFolder(for: .screenshots) }
                }
                .buttonStyle(SecondaryButtonStyle())
                let path = app.abbreviatedPath(app.prefs.screenshotsFolderURL)
                Text(path)
                    .font(.system(size: 12))
                    .foregroundStyle(GoatTheme.mutedText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
        }
    }

    private func toggle(_ title: String, _ keyPath: WritableKeyPath<AppPreferences, Bool>) -> some View {
        SettingRow(title: title) {
            Toggle(title, isOn: app.binding(keyPath)).labelsHidden().toggleStyle(.goat).controlSize(.small)
        }
    }
}

/// `@State` is a macro in this SDK, and the Command Line Tools ship without its
/// plugin. The alias names the property wrapper, so the app builds without Xcode.
typealias ViewState = SwiftUI.State

/// One capture action and its shortcut. A click listens for new keys.
private struct ShortcutRow: View {
    @EnvironmentObject private var app: AppState
    @ViewState private var isHovered = false
    let action: HotKeyAction
    /// Shown as a tooltip: how the capture works is not visible anywhere else.
    let detail: String

    var body: some View {
        let listening = app.capturingHotKey == .action(action)
        let taken = app.blockedHotKeys.contains(.action(action))
        let combo = app.prefs.hotkey(for: action)?.displayString
        let keys = combo ?? "Not set"
        Button {
            if listening { app.cancelHotKeyCapture() } else { app.beginHotKeyCapture(for: .action(action)) }
        } label: {
            HStack(spacing: 10) {
                // Narrower than the icon's own frame, so the glyph starts where
                // the header text does.
                GoatIcon(symbol: action.symbol, size: 28).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title).font(.system(size: 13, weight: .medium))
                    if taken, !listening {
                        Label("Used by another app", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(GoatTheme.ink)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(listening ? "Press keys…" : keys)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(listening ? GoatTheme.paper : (combo != nil && !taken ? GoatTheme.ink : GoatTheme.mutedText))
                    .padding(.horizontal, 8)
                    .frame(minWidth: 52, minHeight: 24)
                    .background(listening ? GoatTheme.ink : (isHovered ? GoatTheme.card : GoatTheme.field),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .layoutPriority(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                listening || isHovered ? GoatTheme.field : .clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(listening ? GoatTheme.ink : .clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(detail)
        .accessibilityLabel("\(action.title) shortcut, \(listening ? "press new keys" : keys)\(taken ? ", used by another app" : "")")
    }
}

/// Observes the history directly, so thumbnails update while the editor saves.
private struct RecentCaptures: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var history: CaptureHistory
    @ViewState private var showsAll = false
    @ViewState private var selection = GridSelection<UUID>()
    private static let preview = 12

    var body: some View {
        let entries = history.entries.prefix(showsAll ? .max : Self.preview)
        let visible = entries.map(\.id)
        let selected = selection.selected(in: visible)
        if !history.entries.isEmpty {
            GoatCard(padding: 18) {
                // Pinned, so Delete and Cancel stay in reach in a long list.
                LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders]) {
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                            ForEach(entries) { entry in
                                let targets = selection.targets(for: entry.id, in: visible)
                                RecentCard(
                                    entry: entry,
                                    image: history.thumbnail(entry.id),
                                    isSelected: selected.contains(entry.id),
                                    isSelecting: !selected.isEmpty,
                                    deleteCount: targets.count,
                                    canDelete: !targets.allSatisfy(history.isOpen),
                                    onClick: { if selection.click(entry.id, in: visible) { app.screenshots.reopen(entry.id) } },
                                    onSelect: { selection.mark(entry.id, in: visible) },
                                    onEdit: { app.screenshots.reopen(entry.id) },
                                    onDelete: { app.deleteCaptures(targets) }
                                )
                            }
                        }
                    } header: {
                        header(selected)
                            // Taller than the title with its subtitle, so nothing moves when a selection starts.
                            .frame(minHeight: 38)
                            .padding(.vertical, 8)
                            .background(GoatTheme.card)
                    }
                }
                .padding(.top, -8)
            }
            .onChange(of: visible) { _, now in selection.keep(only: now) }
        }
    }

    @ViewBuilder
    private func header(_ selected: [UUID]) -> some View {
        if selected.isEmpty {
            HStack {
                SectionHeader(title: "Recent screenshots", subtitle: "Click to reopen with your edits.")
                Spacer(minLength: 12)
                if history.entries.count > Self.preview {
                    Button(showsAll ? "Show fewer" : "Show all \(history.entries.count)") { showsAll.toggle() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        } else {
            SelectionBar(
                count: selected.count, total: history.entries.count,
                onSelectAll: {
                    showsAll = true
                    selection.selectAll(history.entries.map(\.id))
                },
                onDelete: { app.deleteCaptures(selected) },
                onCancel: { selection.clear() }
            )
        }
    }
}

private struct RecentCard: View {
    let entry: CaptureHistory.Entry
    let image: NSImage?
    let isSelected: Bool
    let isSelecting: Bool
    let deleteCount: Int
    let canDelete: Bool
    let onClick: () -> Void
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @ViewState private var isHovered = false

    private var date: String { entry.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }

    var body: some View {
        Button(action: onClick) {
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "photo").foregroundStyle(GoatTheme.mutedText)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 96)
                .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected || isHovered ? GoatTheme.ink : GoatTheme.hairline, lineWidth: isSelected ? 2 : 1)
                )
                Text(date)
                    .font(.system(size: 11))
                    .foregroundStyle(GoatTheme.mutedText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date)
        .overlay(alignment: .topTrailing) {
            if isHovered || isSelecting { SelectionMark(name: date, isSelected: isSelected, action: onSelect) }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            if deleteCount > 1 {
                Button("Delete \(deleteCount) Captures", action: onDelete).disabled(!canDelete)
            } else {
                Button("Edit", action: onEdit)
                Button("Delete", action: onDelete).disabled(!canDelete)
            }
        }
    }
}

/// Knows whether Shottr, the app Goatd replaces, is running.
///
/// Goatd uses Shottr's shortcuts by default. macOS accepts the same shortcut
/// from two apps without an error, so the clash cannot be seen when registering.
/// Looking for the app itself is the only way to explain a double response.
@MainActor
private final class ShottrWatcher: ObservableObject {
    @Published private(set) var running: NSRunningApplication?
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        refresh()
        // Launch and quit notifications are not sent for menu bar apps such as
        // Shottr, which left this banner up after it quit. The list covers them.
        NSWorkspace.shared.publisher(for: \.runningApplications)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &subscriptions)
    }

    private func refresh() {
        running = NSRunningApplication.runningApplications(withBundleIdentifier: "cc.ffitch.shottr").first { !$0.isTerminated }
    }
}
