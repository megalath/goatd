import AppKit
import Foundation
import GoatdCore
import SystemConfiguration

/// The interface's side of sharing the mouse and keyboard with a second Mac.
/// It starts and stops the engine and discovery service, and holds what the page shows.
@MainActor
final class InputSharingManager: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var status = InputSharingEngine.Status()
    /// Nil until it was read from the keychain.
    @Published private(set) var code: PairingCode?
    @Published private(set) var lastError: String?
    @Published private(set) var isDiscovering = false
    @Published private(set) var discoveredPeers: [PeerDiscovery.DiscoveredPeer] = []
    @Published private(set) var pairingState = PeerDiscovery.PairingState.idle
    /// Set briefly right after mutual approval while `PeerLink` connects with the new key.
    @Published private(set) var connectingPeerName: String?

    /// The side was chosen on the other Mac.
    var onArrangement: (Arrangement) -> Void = { _ in }
    var onNotice: (String) -> Void = { _ in }
    /// Fired when another Mac initiates a pairing request awaiting approval here.
    var onIncomingPairing: (String) -> Void = { _ in }

    private var engine: InputSharingEngine?
    private var discovery: PeerDiscovery?
    private var connectingTask: Task<Void, Never>?
    private let shield = PointerShield()
    private var settings = InputSharingEngine.Settings(arrangement: nil, span: .whole, needsPush: true, shortcut: nil, sharesClipboard: true)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var isConnected: Bool { status.link == .connected }
    /// The mouse can move to the other Mac right now.
    var canSwitch: Bool { isConnected && !status.isOutdated && status.isReady && status.peerIsReady }

    var peerName: String { status.peerName ?? "the other Mac" }

    var hasIncomingPairingRequest: Bool { incomingPairingPeerName != nil }

    var incomingPairingPeerName: String? {
        if case .awaitingApproval(_, let name, _, isIncoming: true, localApproved: false, _) = pairingState {
            return name
        }
        return nil
    }

    /// What is going on, or what is missing, in one sentence.
    var summary: String {
        if let lastError { return lastError }
        if case .awaitingApproval(_, let name, _, _, let localApproved, _) = pairingState {
            return localApproved
                ? "Waiting for \(name) to approve pairing."
                : "Check the number on both Macs and click Approve on each."
        }
        if case .connecting(_, let name) = pairingState {
            return "Connecting to \(name) to pair…"
        }
        if let connectingPeerName, !isConnected {
            return "Connecting to \(connectingPeerName)…"
        }
        switch status.link {
        case .searching:
            return isDiscovering
                ? "Looking for nearby Macs on this network."
                : "Not connected yet. Click Discover to find another Mac."
        case .wrongCode(let name):
            return "Found \(name ?? "another Mac"), but it is not paired with this Mac. Click Discover to pair."
        case .blocked:
            return "macOS blocks the local network for Goatd. Turn it on in System Settings, Privacy & Security, Local Network."
        case .failed(let reason):
            return "The network is not available: \(reason)"
        case .connected:
            break
        }
        if status.isOutdated { return "Install the same version of Goatd on both Macs." }
        if !status.isReady { return "Allow Accessibility for Goatd on this Mac." }
        if !status.peerIsReady { return "Allow Accessibility for Goatd on \(peerName)." }
        switch status.phase {
        case .local: return "Connected to \(peerName)."
        case .controlling: return "Your mouse and keyboard are on \(peerName)."
        case .controlled: return "\(peerName) is using this Mac."
        }
    }

    func apply(_ preferences: AppPreferences) {
        settings = .init(
            arrangement: preferences.otherMac, span: preferences.otherMacSpan,
            needsPush: preferences.otherMacNeedsPush, shortcut: preferences.hotkey(for: .switchMac),
            sharesClipboard: preferences.sharesClipboard
        )
        engine?.update(settings)
        guard preferences.sharesInput != isOn else { return }
        isOn = preferences.sharesInput
        if isOn { turnOn() } else { turnOff() }
    }

    func toggleMac() { engine?.toggle() }

    func startDiscovery() {
        guard isOn else { return }
        isDiscovering = true
        discovery?.setListening(true)
        discovery?.setBrowsing(true)
    }

    func stopDiscovery() {
        guard isDiscovering else { return }
        isDiscovering = false
        discovery?.setBrowsing(false)
        discovery?.setListening(isOn && !isConnected)
    }

    func requestPairing(with peerID: String) {
        guard isOn else { return }
        discovery?.requestPairing(with: peerID)
    }

    func approvePairing() {
        discovery?.approve()
    }

    func declinePairing() {
        discovery?.decline()
    }

    /// Cuts off the paired Mac so this Mac can pair with another one.
    func unpair() {
        clearConnecting()
        stopDiscovery()
        use(.random())
    }

    /// macOS lists Goatd in System Settings only after it has asked once.
    func requestClipboard(then done: @escaping @MainActor () -> Void) {
        ClipboardCarrier().askForAccess { MainActor.assumeIsolated { done() } }
    }

    /// Gives the mouse back and tells the other Mac before Goatd quits.
    func prepareToQuit() {
        discovery?.stop()
        engine?.stop()
    }

    private func use(_ new: PairingCode) {
        Task.detached(priority: .userInitiated) {
            let result = Result { try PairingCodeStore.save(new) }
            await self.finishLoading(result.map { new })
        }
    }

    private func turnOn() {
        installObservers()
        startDiscoveryService()
        Task.detached(priority: .userInitiated) {
            let result = Result { try PairingCodeStore.load() }
            await self.finishLoading(result)
        }
    }

    private func finishLoading(_ result: Result<PairingCode, Error>) {
        switch result {
        case .success(let new):
            lastError = nil
            code = new
            if isOn { startEngine(new) }
        case .failure(let error):
            NSLog("Goatd: the pairing code is not available: \(error)")
            lastError = "The keychain did not give Goatd the pairing code: \(error.localizedDescription)"
        }
    }

    private func turnOff() {
        clearConnecting()
        discovery?.stop()
        discovery = nil
        isDiscovering = false
        discoveredPeers = []
        pairingState = .idle
        engine?.stop()
        shield.setShown(false)
        engine = nil
        status = .init()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
    }

    private func startDiscoveryService() {
        discovery?.stop()
        let service = PeerDiscovery(name: Self.computerName)
        service.onPeers = { [weak self, weak service] peers in
            MainActor.assumeIsolated {
                guard let self, self.discovery === service else { return }
                self.discoveredPeers = peers
            }
        }
        service.onPairingState = { [weak self, weak service] newState in
            MainActor.assumeIsolated {
                guard let self, self.discovery === service else { return }
                let oldIncomingID: String? = if case .awaitingApproval(let id, _, _, isIncoming: true, localApproved: false, _) = self.pairingState {
                    id
                } else {
                    nil
                }
                self.pairingState = newState
                if case .awaitingApproval(let id, let name, _, isIncoming: true, localApproved: false, _) = newState,
                   id != oldIncomingID {
                    self.onIncomingPairing(name)
                }
            }
        }
        service.onEvent = { [weak self, weak service] event in
            MainActor.assumeIsolated {
                guard let self, self.discovery === service else { return }
                self.handleDiscoveryEvent(event)
            }
        }
        discovery = service
        service.setListening(true)
    }

    private func handleDiscoveryEvent(_ event: PeerDiscovery.Event) {
        switch event {
        case .paired(let newCode, let peerName):
            isDiscovering = false
            discovery?.setBrowsing(false)
            beginConnecting(to: peerName)
            use(newCode)
        case .declined(let peerName):
            onNotice("\(peerName) declined the pairing request.")
        case .timedOut(let peerName):
            onNotice("Pairing with \(peerName) timed out.")
        case .outdated(let peerName):
            onNotice("Install the same version of Goatd on both Macs to pair with \(peerName).")
        case .failed(let message):
            onNotice(message)
        case .blocked:
            onNotice("macOS blocks the local network for Goatd. Turn it on in System Settings, Privacy & Security, Local Network.")
        }
    }

    private func beginConnecting(to peerName: String) {
        connectingTask?.cancel()
        connectingPeerName = peerName
        connectingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.connectingPeerName = nil
        }
    }

    private func clearConnecting() {
        connectingTask?.cancel()
        connectingTask = nil
        connectingPeerName = nil
    }

    private func startEngine(_ code: PairingCode) {
        engine?.stop()
        shield.setShown(false)
        let engine = InputSharingEngine(code: code, settings: settings, displays: Self.displays(), name: Self.computerName)
        engine.onStatus = { [weak self, weak engine] status in
            MainActor.assumeIsolated {
                guard let self, self.engine === engine, self.status != status else { return }
                if (status.phase == .controlling) != (self.status.phase == .controlling) {
                    self.shield.setShown(status.phase == .controlling)
                }
                self.status = status
                if status.link == .connected {
                    self.clearConnecting()
                    if self.isDiscovering {
                        self.isDiscovering = false
                        self.discovery?.setBrowsing(false)
                    }
                    self.discovery?.setListening(false)
                } else {
                    self.discovery?.setListening(self.isOn)
                }
            }
        }
        engine.onArrangement = { [weak self] arrangement in MainActor.assumeIsolated { self?.onArrangement(arrangement) } }
        engine.onNotice = { [weak self] notice in
            MainActor.assumeIsolated {
                let text = switch notice {
                case .lostWhileControlling: "Lost the other Mac. Your mouse and keyboard are back here."
                case .keyboardIsProtected(let app): "Typing stays on this Mac, because \(app ?? "an app here") is protecting a password field. The mouse still works on the other Mac."
                case .clipboardTooLarge: "What you copied is too large to carry over. The limit is 32 MB."
                }
                self?.onNotice(text)
            }
        }
        self.engine = engine
        status = .init()
        discovery?.setListening(isOn)
        engine.start()
    }

    private func installObservers() {
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (InputSharingManager) -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }))
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.engine?.update(displays: Self.displays()) }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { $0.engine?.bringBack() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { $0.engine?.reconnect() }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.engine?.bringBack() }
    }

    private static var computerName: String {
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    }

    /// The main display first, in the coordinates mouse events use.
    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(count)).sorted { a, b in a == main && b != main }.map(CGDisplayBounds)
    }
}
