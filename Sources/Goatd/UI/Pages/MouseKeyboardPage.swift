import AppKit
import GoatdCore
import SwiftUI

/// Shares this Mac's mouse and keyboard with a second Mac that also runs Goatd.
/// The cards follow the order of setting it up: turn on, discover & approve, place.
struct MouseKeyboardPage: View {
    @EnvironmentObject private var app: AppState
    @ViewState private var confirmsUnpair = false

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
        .onDisappear {
            if sharing.isDiscovering, sharing.pairingState == .idle {
                sharing.stopDiscovery()
            }
        }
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

    // MARK: - Discovery & Pairing

    private var pairingCard: some View {
        GoatCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                switch sharing.pairingState {
                case .awaitingApproval(_, let peerName, let verificationCode, let isIncoming, let localApproved, let peerApproved):
                    approvalContent(
                        peerName: peerName,
                        verificationCode: verificationCode,
                        isIncoming: isIncoming,
                        localApproved: localApproved,
                        peerApproved: peerApproved
                    )
                case .connecting(_, let peerName):
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        SectionHeader(title: "Connecting to \(peerName)…", subtitle: "Preparing secure pairing.")
                        Spacer(minLength: 12)
                        Button("Cancel") { sharing.declinePairing() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                case .idle:
                    if sharing.isConnected {
                        connectedContent
                    } else if let connectingName = sharing.connectingPeerName {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            SectionHeader(
                                title: "Connecting to \(connectingName)…",
                                subtitle: "Both Macs approved. Establishing an encrypted connection."
                            )
                            Spacer(minLength: 12)
                        }
                    } else {
                        discoveryContent
                    }
                }
            }
        }
        .confirmationDialog("Unpair from \(sharing.peerName)?", isPresented: $confirmsUnpair) {
            Button("Unpair", role: .destructive) { sharing.unpair() }
        } message: {
            Text("Both Macs will need to pair again before sharing the mouse and keyboard.")
        }
    }

    private func approvalContent(
        peerName: String,
        verificationCode: String,
        isIncoming: Bool,
        localApproved: Bool,
        peerApproved: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: isIncoming ? "\(peerName) wants to connect" : "Approve pairing with \(peerName)",
                subtitle: "Check that this number matches on both Macs, then click Approve on each."
            )
            HStack(spacing: 14) {
                Text(verificationCode)
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .tracking(3)
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                if localApproved {
                    StatusPill(text: "Waiting for \(peerName)", isActive: false)
                } else if peerApproved {
                    StatusPill(text: "\(peerName) approved", isActive: true)
                } else {
                    StatusPill(text: "Approve on both Macs", isActive: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(GoatTheme.hairline, lineWidth: 1)
            )
            HStack(spacing: 10) {
                Spacer()
                Button(isIncoming && !localApproved ? "Decline" : "Cancel") {
                    sharing.declinePairing()
                }
                .buttonStyle(SecondaryButtonStyle())
                if localApproved {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Approved")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(GoatTheme.mutedText)
                    }
                    .padding(.horizontal, 8)
                } else {
                    Button("Approve") { sharing.approvePairing() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
    }

    private var connectedContent: some View {
        HStack(spacing: 14) {
            GoatIcon(symbol: "laptopcomputer", size: 36)
            SectionHeader(
                title: sharing.peerName,
                subtitle: "Paired and connected over your local network."
            )
            Spacer(minLength: 12)
            StatusPill(text: "Connected", isActive: true)
            Button("Unpair") { confirmsUnpair = true }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private var discoveryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SectionHeader(
                    title: "Nearby Macs",
                    subtitle: sharing.isDiscovering
                        ? "Pick another Mac on your network, then click Approve on both sides to connect."
                        : "Click Discover to find other Macs running Goatd on your local network."
                )
                Spacer(minLength: 12)
                if sharing.isDiscovering {
                    ProgressView().controlSize(.small)
                    Button("Stop") { sharing.stopDiscovery() }
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Discover") { sharing.startDiscovery() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            if sharing.isDiscovering {
                Divider().overlay(GoatTheme.hairline)
                if sharing.discoveredPeers.isEmpty {
                    HStack(spacing: 10) {
                        GoatIcon(symbol: "wifi", size: 28, isMuted: true)
                        Text("Looking for other Macs with Mouse & keyboard sharing turned on…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(GoatTheme.mutedText)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(sharing.discoveredPeers) { peer in
                            HStack(spacing: 12) {
                                GoatIcon(symbol: "laptopcomputer", size: 30)
                                Text(peer.name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 12)
                                Button("Pair") { sharing.requestPairing(with: peer.id) }
                                    .buttonStyle(PrimaryButtonStyle())
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(GoatTheme.field.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(GoatTheme.hairline, lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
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
