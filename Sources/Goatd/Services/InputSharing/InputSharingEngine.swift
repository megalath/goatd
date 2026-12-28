import AppKit
import ApplicationServices
import Carbon
import Foundation
import GoatdCore

/// Connects the parts: this Mac's mouse and keyboard, the rules in
/// `InputSession`, and the other Mac.
///
/// It has a queue of its own and not the main thread, because each key and each
/// movement passes through here and must not wait for the interface.
final class InputSharingEngine {
    struct Status: Equatable {
        var link = PeerLink.State.searching
        var peerName: String?
        var phase = InputSession.Phase.local
        /// Whether macOS allows it here and there (Accessibility).
        var isReady = false
        var peerIsReady = false
        /// The two Goatds are too different to work together.
        var isOutdated = false
    }

    struct Settings: Equatable {
        var arrangement: Arrangement?
        var span: EdgeSpan
        var needsPush: Bool
        var shortcut: KeyCombo?
        var sharesClipboard: Bool
    }

    enum Notice {
        case lostWhileControlling
        /// An app protects its password field. The keyboard then skips every other app.
        case keyboardIsProtected(app: String?)
        case clipboardTooLarge
    }

    /// All called on the main thread.
    var onStatus: (Status) -> Void = { _ in }
    var onArrangement: (Arrangement) -> Void = { _ in }
    var onNotice: (Notice) -> Void = { _ in }

    private let queue = DispatchQueue(label: "goatd.input-sharing", qos: .userInteractive)
    private let capture = InputCapture()
    private let player = InputPlayer()
    private let clipboard: ClipboardCarrier
    private var clipSender = ClipSender()
    private var clipReceiver = ClipReceiver()
    private let link: PeerLink
    private let id: String
    private let name: String
    private var session = InputSession()
    private var settings: Settings
    private var status = Status()
    private var trustTimer: DispatchSourceTimer?
    private var hasWarnedAboutKeyboard = false
    private var stopped = false

    init(code: PairingCode, settings: Settings, displays: [CGRect], id: String = PeerLink.thisMacID, name: String, clipboard: ClipboardCarrier = ClipboardCarrier()) {
        self.clipboard = clipboard
        self.id = id
        self.name = name
        self.settings = settings
        link = PeerLink(code: code, id: id, name: name, queue: queue)
        session.layout = ScreenLayout(displays: displays)
        applySettings()

        capture.onMove = { [weak self] point, movement in
            let now = ProcessInfo.processInfo.systemUptime
            self?.queue.async {
                guard let self, !self.stopped else { return }
                self.perform(self.session.localMove(to: point, dx: movement.dx, dy: movement.dy, at: now))
            }
        }
        capture.onEvent = { [weak self] event in
            guard let self else { return false }
            return self.queue.sync { self.take(event) }
        }
        capture.onInterrupted = { [weak self] in
            self?.queue.async { self?.capture.resume() }
        }
        link.greeting = { [weak self] in
            guard let self else { return .ping }
            return .hello(.init(id: self.id, name: self.name, isReady: self.session.isReady, arrangement: self.settings.arrangement?.mirrored))
        }
        link.onState = { [weak self] in self?.linkChanged($0) }
        link.onMessage = { [weak self] in self?.received($0) }
    }

    func start() {
        queue.async { [self] in
            checkTrust()
            link.start()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.checkTrust() }
            timer.resume()
            trustTimer = timer
        }
    }

    /// Returns once this Mac has its mouse back and the other one was told.
    func stop() {
        queue.sync {
            guard !stopped else { return }
            if session.phase != .local { perform(session.toggle()) }
            stopped = true
            trustTimer?.cancel()
            link.stop()
            capture.remove()
        }
    }

    func update(_ new: Settings) {
        queue.async { [self] in
            guard new != settings else { return }
            let isNewChoice = new.arrangement != settings.arrangement
            settings = new
            applySettings()
            if isNewChoice, let arrangement = new.arrangement { link.send(.arrange(arrangement.mirrored)) }
        }
    }

    func update(displays: [CGRect]) {
        queue.async { [self] in
            guard session.layout.displays != displays else { return }
            // Undocked, or the lid was closed. Whoever does that wants to use
            // this Mac now, and may have no screen left that shows where the mouse is.
            if session.phase == .controlling { perform(session.toggle()) }
            session.layout = ScreenLayout(displays: displays)
        }
    }

    func toggle() {
        queue.async { [self] in perform(session.toggle()) }
    }

    /// Brings the mouse home before this Mac sleeps or locks.
    func bringBack() {
        queue.async { [self] in
            if session.phase == .controlling { perform(session.toggle()) }
        }
    }

    /// After sleep the old connection is dead, but looks alive for a while.
    func reconnect() {
        queue.async { [self] in link.disconnect() }
    }

    // MARK: On the queue

    private func applySettings() {
        session.edge = settings.arrangement?.edge
        session.span = settings.span
        session.needsPush = settings.needsPush
        updateWatching()
    }

    private func updateWatching() {
        capture.setWatching(session.phase == .local && session.peerIsReady && session.edge != nil)
    }

    /// Accessibility can be given or taken away at any time, and macOS does not tell.
    private func checkTrust() {
        let isReady = AXIsProcessTrusted() && capture.install()
        if isReady != session.isReady {
            session.isReady = isReady
            if !isReady {
                if session.phase != .local { perform(session.toggle()) }
                capture.remove()
            }
            link.send(.ready(isReady))
            publish()
        }
        if session.phase == .controlling, IsSecureEventInputEnabled(), !hasWarnedAboutKeyboard {
            hasWarnedAboutKeyboard = true
            notify(.keyboardIsProtected(app: Self.protectingApp))
        }
    }

    /// The app that protects its password field, when macOS says which.
    private static var protectingApp: String? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? Int32 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.localizedName
    }

    private func take(_ event: InputEvent) -> Bool {
        guard !stopped else { return false }
        // Goatd's own shortcut never fires while its keys are being taken.
        if session.phase == .controlling, case .key(let code, true, let isRepeat) = event.action,
           let shortcut = settings.shortcut, shortcut.matches(code: code, eventFlags: event.flags) {
            if !isRepeat { perform(session.toggle()) }
            return true
        }
        let result = session.captured(session.phase == .controlling ? capture.hold(event) : event)
        perform(result.effects)
        return result.isTaken
    }

    private func received(_ message: InputMessage) {
        switch message {
        case .hello(let hello):
            status.peerName = hello.name
            status.isOutdated = hello.version != InputMessage.version
            session.winsTies = id < hello.id
            session.peerIsReady = hello.isReady && !status.isOutdated
            if let arrangement = hello.arrangement { adopt(arrangement) }
        case .ready(let isReady):
            session.peerIsReady = isReady && !status.isOutdated
            if !isReady, session.phase == .controlling { perform(session.toggle()) }
        case .arrange(let arrangement):
            adopt(arrangement)
        case .ping:
            return
        case .clip(let part):
            link.send(.clipArrived(id: part.id, bytes: part.data.count))
            if let clip = clipReceiver.add(part), settings.sharesClipboard { clipboard.write(clip) }
            return
        case .clipArrived(let id, let bytes):
            if let next = clipSender.partArrived(id: id, bytes: bytes) { link.send(.clip(next)) }
            return
        case .enter, .input, .leave, .release:
            guard !status.isOutdated else { return }
            perform(session.received(message, pointer: CGEvent(source: nil)?.location ?? .zero, at: ProcessInfo.processInfo.systemUptime))
            if case .input = message { return }
        }
        publish()
    }

    private func adopt(_ arrangement: Arrangement) {
        if let own = settings.arrangement, own.chosenAt >= arrangement.chosenAt { return }
        settings.arrangement = arrangement
        applySettings()
        DispatchQueue.main.async { [onArrangement] in onArrangement(arrangement) }
    }

    private func linkChanged(_ state: PeerLink.State) {
        status.link = state
        if state != .connected {
            if session.phase == .controlling { notify(.lostWhileControlling) }
            perform(session.disconnected())
            if clipSender.isSending { clipboard.forgetShared() }
            clipSender.cancel()
            clipReceiver.cancel()
            status.peerName = nil
            status.isOutdated = false
        }
        publish()
    }

    private func perform(_ effects: [InputSession.Effect]) {
        for effect in effects {
            switch effect {
            case .send(let message): link.send(message)
            case .capture:
                hasWarnedAboutKeyboard = false
                capture.beginTaking()
            case .stopCapture(let pointer): capture.endTaking(pointer: pointer)
            case .showPointer(let point): player.showPointer(at: point)
            case .play(let event, let point): player.play(event, at: point)
            }
        }
        if session.phase != status.phase {
            // The mouse leaves this Mac, so whatever is pasted next is pasted there.
            if session.phase == .controlling || status.phase == .controlled { shareClipboard() }
            link.isBusy = session.phase != .local
            publish()
            if session.phase == .controlling { checkTrust() }
        }
    }

    /// Only when the mouse changes Macs, not with every copy: the other Mac
    /// should not get what the user never meant to paste there.
    private func shareClipboard() {
        guard settings.sharesClipboard, status.link == .connected, !status.isOutdated else { return }
        clipboard.readNew { [weak self] copied in
            self?.queue.async {
                guard let self, !self.stopped else { return }
                switch copied {
                case .tooLarge: self.notify(.clipboardTooLarge)
                case .clip(let clip):
                    guard self.status.link == .connected else { return self.clipboard.forgetShared() }
                    for part in self.clipSender.start(clip) { self.link.send(.clip(part)) }
                }
            }
        }
    }

    private func publish() {
        updateWatching()
        var new = status
        new.phase = session.phase
        new.isReady = session.isReady
        new.peerIsReady = session.peerIsReady
        status = new
        DispatchQueue.main.async { [onStatus] in onStatus(new) }
    }

    private func notify(_ notice: Notice) {
        DispatchQueue.main.async { [onNotice] in onNotice(notice) }
    }
}

private extension KeyCombo {
    func matches(code: UInt16, eventFlags: UInt64) -> Bool {
        let flags = CGEventFlags(rawValue: eventFlags)
        return self == KeyCombo(
            keyCode: UInt32(code), command: flags.contains(.maskCommand), shift: flags.contains(.maskShift),
            option: flags.contains(.maskAlternate), control: flags.contains(.maskControl)
        )
    }
}
