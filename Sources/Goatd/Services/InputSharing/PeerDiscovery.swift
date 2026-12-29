import Foundation
import GoatdCore
import Network

/// Discovers other Macs running Goatd on the local network and runs the
/// mutual-approval pairing handshake (`PairingSession`) with one at a time.
///
/// Everything internal runs on `queue`; callbacks always arrive on the main queue.
final class PeerDiscovery {
    struct DiscoveredPeer: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    enum PairingState: Equatable, Sendable {
        case idle
        case connecting(peerID: String, peerName: String)
        case awaitingApproval(
            peerID: String,
            peerName: String,
            verificationCode: String,
            isIncoming: Bool,
            localApproved: Bool,
            peerApproved: Bool
        )
    }

    enum Event: Equatable, Sendable {
        case paired(code: PairingCode, peerName: String)
        case declined(peerName: String)
        case timedOut(peerName: String)
        case outdated(peerName: String)
        case failed(String)
        case blocked
    }

    /// All called on the main queue.
    var onPeers: ([DiscoveredPeer]) -> Void = { _ in }
    var onPairingState: (PairingState) -> Void = { _ in }
    var onEvent: (Event) -> Void = { _ in }

    private static let service = "_goatd-pair._tcp"
    private static let handshakeTimeout: TimeInterval = 10
    private static let approvalTimeout: TimeInterval = 60
    private static let declineCooldown: TimeInterval = 15

    private let queue = DispatchQueue(label: "goatd.input-discovery", qos: .userInitiated)
    private let id: String
    private let name: String

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var wantsListening = false
    private var wantsBrowsing = false
    private var found: [String: (name: String, endpoint: NWEndpoint)] = [:]
    private var active: Attempt?
    /// Incoming connections waiting for their first `.commit` frame.
    private var incoming: [Attempt] = []
    /// Completed connections finishing their final `.approve` flush before closing.
    private var draining: [Attempt] = []
    private var declinedUntil: [String: TimeInterval] = [:]
    private var timer: DispatchSourceTimer?
    private var lastPublishedState = PairingState.idle
    private var stopped = false

    init(id: String = PeerLink.thisMacID, name: String) {
        self.id = id
        self.name = name
    }

    func setListening(_ enabled: Bool) {
        queue.async { [self] in
            guard !stopped, wantsListening != enabled else { return }
            wantsListening = enabled
            if enabled {
                startListener()
                ensureTimer()
            } else {
                listener?.cancel()
                listener = nil
                incoming.forEach { $0.close() }
                incoming = []
                if let active, active.isIncoming {
                    cancelActive(sendDecline: true)
                }
                stopTimerIfIdle()
            }
        }
    }

    func setBrowsing(_ enabled: Bool) {
        queue.async { [self] in
            guard !stopped, wantsBrowsing != enabled else { return }
            wantsBrowsing = enabled
            if enabled {
                startBrowser()
                ensureTimer()
            } else {
                browser?.cancel()
                browser = nil
                found = [:]
                publishPeers()
                stopTimerIfIdle()
            }
        }
    }

    func requestPairing(with peerID: String) {
        queue.async { [self] in
            guard !stopped, let peer = found[peerID] else { return }
            declinedUntil.removeValue(forKey: peerID)
            if active != nil { cancelActive(sendDecline: true) }
            let connection = NWConnection(to: peer.endpoint, using: tcpParameters())
            let attempt = Attempt(
                connection: connection,
                isIncoming: false,
                peerID: peerID,
                peerName: peer.name,
                session: PairingSession(id: id, name: name)
            )
            active = attempt
            publishState()
            ensureTimer()
            start(attempt)
        }
    }

    func approve() {
        queue.async { [self] in
            guard !stopped, let attempt = active else { return }
            let effects = attempt.session.approve()
            apply(effects, to: attempt)
        }
    }

    func decline() {
        queue.async { [self] in
            guard !stopped, let attempt = active else { return }
            if attempt.isIncoming, let peerID = attempt.peerID {
                declinedUntil[peerID] = ProcessInfo.processInfo.systemUptime + Self.declineCooldown
            }
            cancelActive(sendDecline: true)
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            wantsListening = false
            wantsBrowsing = false
            timer?.cancel()
            timer = nil
            listener?.cancel()
            listener = nil
            browser?.cancel()
            browser = nil
            found = [:]
            active?.close()
            active = nil
            incoming.forEach { $0.close() }
            incoming = []
            draining.forEach { $0.close() }
            draining = []
        }
    }

    // MARK: - Bonjour

    private func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        return NWParameters(tls: nil, tcp: tcp)
    }

    private func startListener() {
        guard listener == nil, wantsListening, !stopped else { return }
        do {
            let listener = try NWListener(using: tcpParameters())
            listener.service = NWListener.Service(
                name: "\(name) \(id.prefix(6))",
                type: Self.service,
                txtRecord: NWTXTRecord(["id": id, "name": name])
            )
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, !self.stopped, self.wantsListening, self.incoming.count < 4 else {
                    return connection.cancel()
                }
                let attempt = Attempt(
                    connection: connection,
                    isIncoming: true,
                    peerID: nil,
                    peerName: "Another Mac",
                    session: PairingSession(id: self.id, name: self.name)
                )
                self.incoming.append(attempt)
                self.ensureTimer()
                self.start(attempt)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .failed(let error):
                    self.reportNetworkError(error)
                    listener.cancel()
                    self.listener = nil
                case .waiting(let error):
                    self.reportNetworkError(error)
                default: break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            emit(.failed(error.localizedDescription))
        }
    }

    private func startBrowser() {
        guard browser == nil, wantsBrowsing, !stopped else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.stopped else { return }
            self.found = [:]
            for result in results {
                guard case .bonjour(let record) = result.metadata,
                      let peerID = record["id"],
                      !peerID.isEmpty,
                      peerID != self.id else { continue }
                let peerName = (record["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                self.found[peerID] = (peerName.isEmpty ? "Another Mac" : peerName, result.endpoint)
            }
            self.publishPeers()
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, browser === self.browser else { return }
            switch state {
            case .failed(let error):
                self.reportNetworkError(error)
                browser.cancel()
                self.browser = nil
            case .waiting(let error):
                self.reportNetworkError(error)
            default: break
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    private func reportNetworkError(_ error: NWError) {
        if case .dns(let code) = error, code == -65570 {
            emit(.blocked)
        }
    }

    // MARK: - Pairing connections

    private func start(_ attempt: Attempt) {
        attempt.connection.stateUpdateHandler = { [weak self, weak attempt] state in
            guard let self, let attempt, !attempt.ended else { return }
            switch state {
            case .ready:
                // Only initiate `.commit` immediately for outgoing connections;
                // incoming connections send `.commit` + `.reveal` after receiving the
                // peer's `.commit` so we can check cooldown and busy state first.
                if !attempt.isIncoming {
                    let effects = attempt.session.start()
                    self.apply(effects, to: attempt)
                }
                self.receive(on: attempt)
            case .waiting(let error), .failed(let error):
                self.handleConnectionEnded(attempt, error: error)
            default: break
            }
        }
        attempt.connection.start(queue: queue)
    }

    private func receive(on attempt: Attempt) {
        attempt.connection.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1024) { [weak self, weak attempt] data, _, isComplete, error in
            guard let self, let attempt, !attempt.ended else { return }
            if let data, !data.isEmpty {
                do {
                    for message in try attempt.framer.append(data) where !attempt.ended {
                        self.handle(message, on: attempt)
                    }
                } catch {
                    self.handleConnectionEnded(attempt, error: nil)
                    return
                }
            }
            if isComplete || error != nil {
                self.handleConnectionEnded(attempt, error: error)
                return
            }
            self.receive(on: attempt)
        }
    }

    private func handle(_ message: PairingMessage, on attempt: Attempt) {
        guard !attempt.isDraining else { return }

        if incoming.contains(where: { $0 === attempt }) {
            guard case .commit(let commit) = message else {
                removeIncoming(attempt)
                attempt.close()
                return
            }
            removeIncoming(attempt)
            let now = ProcessInfo.processInfo.systemUptime
            if let until = declinedUntil[commit.id], until > now {
                sendAndClose(.decline, on: attempt)
                return
            }
            if let existing = active {
                if existing.peerID == commit.id, !existing.isIncoming, existing.session.phase == .handshaking {
                    // Both Macs clicked Pair at the same time: the smaller ID keeps its outgoing attempt.
                    if id < commit.id {
                        attempt.close()
                        return
                    }
                    existing.close()
                    active = nil
                } else {
                    sendAndClose(.decline, on: attempt)
                    return
                }
            }
            attempt.peerID = commit.id
            let trimmed = commit.name.trimmingCharacters(in: .whitespacesAndNewlines)
            attempt.peerName = trimmed.isEmpty ? "Another Mac" : trimmed
            active = attempt
        }

        guard attempt === active else { return }
        let effects = attempt.session.received(message)
        apply(effects, to: attempt)
    }

    private func apply(_ effects: [PairingSession.Effect], to attempt: Attempt) {
        let phase = attempt.session.phase

        if case .awaitingApproval = phase, attempt.awaitingSince == nil {
            attempt.awaitingSince = ProcessInfo.processInfo.systemUptime
        }

        var shouldCloseAfterSend = false
        var sentMessages: [PairingMessage] = []
        for effect in effects {
            switch effect {
            case .send(let message): sentMessages.append(message)
            case .close: shouldCloseAfterSend = true
            }
        }

        if case .completed(let code, _, let peerName) = phase {
            active = nil
            publishState()
            if let last = sentMessages.last {
                // We approved second: flush `.approve` to the peer before closing so they complete too.
                attempt.isDraining = true
                draining.append(attempt)
                for message in sentMessages.dropLast() {
                    write(message, on: attempt) {}
                }
                write(last, on: attempt) { [weak self, weak attempt] in
                    guard let self else { return }
                    self.emit(.paired(code: code, peerName: peerName))
                    if let attempt {
                        self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self, weak attempt] in
                            guard let self, let attempt else { return }
                            attempt.close()
                            self.draining.removeAll { $0 === attempt }
                        }
                    }
                }
            } else {
                attempt.close()
                emit(.paired(code: code, peerName: peerName))
            }
            stopTimerIfIdle()
            return
        }

        if case .failed(let reason) = phase {
            let peerName = attempt.peerName
            let notify = !attempt.isIncoming || attempt.awaitingSince != nil
            active = nil
            publishState()
            if let last = sentMessages.last {
                sendAndClose(last, on: attempt)
            } else {
                attempt.close()
            }
            switch reason {
            case .declined: if notify { emit(.declined(peerName: peerName)) }
            case .outdated: emit(.outdated(peerName: peerName))
            case .invalidMessage: if notify { emit(.failed("Could not verify \(peerName). Try pairing again.")) }
            case .cancelled: break
            }
            stopTimerIfIdle()
            return
        }

        for (index, message) in sentMessages.enumerated() {
            let isLast = index == sentMessages.count - 1
            write(message, on: attempt) {
                if isLast && shouldCloseAfterSend { attempt.close() }
            }
        }
        if sentMessages.isEmpty && shouldCloseAfterSend {
            attempt.close()
        }
        publishState()
    }

    private func handleConnectionEnded(_ attempt: Attempt, error: NWError?) {
        attempt.close()
        if incoming.contains(where: { $0 === attempt }) {
            removeIncoming(attempt)
            stopTimerIfIdle()
            return
        }
        if draining.contains(where: { $0 === attempt }) {
            draining.removeAll { $0 === attempt }
            return
        }
        guard attempt === active else { return }
        let peerName = attempt.peerName
        let notify = !attempt.isIncoming || attempt.awaitingSince != nil
        active = nil
        publishState()
        if let error {
            reportNetworkError(error)
        }
        if notify {
            emit(.failed("Lost connection to \(peerName) before pairing finished."))
        }
        stopTimerIfIdle()
    }

    private func cancelActive(sendDecline: Bool) {
        guard let attempt = active else { return }
        let shouldSend = sendDecline && {
            if case .awaitingApproval = attempt.session.phase { return true }
            return false
        }()
        active = nil
        publishState()
        if shouldSend {
            _ = attempt.session.decline()
            sendAndClose(.decline, on: attempt)
        } else {
            attempt.close()
        }
        stopTimerIfIdle()
    }

    private func sendAndClose(_ message: PairingMessage, on attempt: Attempt) {
        attempt.isDraining = true
        draining.append(attempt)
        write(message, on: attempt) { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            attempt.close()
            self.draining.removeAll { $0 === attempt }
        }
    }

    private func write(_ message: PairingMessage, on attempt: Attempt, completion: @escaping () -> Void) {
        guard !attempt.ended else { return completion() }
        do {
            let data = try PairingFramer.encode(message)
            attempt.connection.send(content: data, completion: .contentProcessed { _ in completion() })
        } catch {
            completion()
        }
    }

    private func removeIncoming(_ attempt: Attempt) {
        incoming.removeAll { $0 === attempt }
    }

    // MARK: - Timer & publishing

    private func ensureTimer() {
        guard timer == nil, !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func stopTimerIfIdle() {
        guard !wantsListening, !wantsBrowsing, active == nil, incoming.isEmpty else { return }
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        declinedUntil = declinedUntil.filter { $0.value > now }

        for stale in incoming where now - stale.startedAt > Self.handshakeTimeout {
            stale.close()
        }
        incoming.removeAll { $0.ended }

        if let attempt = active {
            let timedOut: Bool = if let since = attempt.awaitingSince {
                now - since > Self.approvalTimeout
            } else {
                now - attempt.startedAt > Self.handshakeTimeout
            }
            if timedOut {
                let peerName = attempt.peerName
                let notify = !attempt.isIncoming || attempt.awaitingSince != nil
                cancelActive(sendDecline: true)
                if notify { emit(.timedOut(peerName: peerName)) }
            }
        }

        if wantsListening && listener == nil { startListener() }
        if wantsBrowsing && browser == nil { startBrowser() }
    }

    private func publishPeers() {
        let peers = found
            .map { DiscoveredPeer(id: $0.key, name: $0.value.name) }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        DispatchQueue.main.async { [onPeers] in onPeers(peers) }
    }

    private func publishState() {
        let state: PairingState
        if let attempt = active {
            switch attempt.session.phase {
            case .handshaking:
                state = .connecting(peerID: attempt.peerID ?? "", peerName: attempt.peerName)
            case .awaitingApproval(let approval):
                state = .awaitingApproval(
                    peerID: approval.peerID,
                    peerName: approval.peerName,
                    verificationCode: approval.verificationCode,
                    isIncoming: attempt.isIncoming,
                    localApproved: approval.localApproved,
                    peerApproved: approval.peerApproved
                )
            case .completed, .failed:
                state = .idle
            }
        } else {
            state = .idle
        }
        guard state != lastPublishedState else { return }
        lastPublishedState = state
        DispatchQueue.main.async { [onPairingState] in onPairingState(state) }
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [onEvent] in onEvent(event) }
    }
}

private final class Attempt {
    let connection: NWConnection
    let isIncoming: Bool
    var peerID: String?
    var peerName: String
    var session: PairingSession
    var framer = PairingFramer()
    let startedAt = ProcessInfo.processInfo.systemUptime
    var awaitingSince: TimeInterval?
    var isDraining = false
    private(set) var ended = false

    init(connection: NWConnection, isIncoming: Bool, peerID: String?, peerName: String, session: PairingSession) {
        self.connection = connection
        self.isIncoming = isIncoming
        self.peerID = peerID
        self.peerName = peerName
        self.session = session
    }

    func close() {
        guard !ended else { return }
        ended = true
        connection.cancel()
    }
}
