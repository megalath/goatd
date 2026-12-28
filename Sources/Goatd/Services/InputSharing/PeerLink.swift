import CryptoKit
import Foundation
import GoatdCore
import IOKit
import Network

/// Finds the other Mac on the local network and keeps one encrypted connection to it.
///
/// The pairing code is the key of the TLS connection itself. A Mac without it
/// gets no further than the handshake, so nothing it sends is ever read. Each
/// connection also makes a key of its own (ECDHE), so recorded traffic, which
/// contains typed passwords, stays closed even if the code leaks later.
///
/// Everything here runs on `queue`.
final class PeerLink {
    enum State: Equatable {
        case searching
        /// Another Goatd was found, but it uses a different code.
        case wrongCode(name: String?)
        /// macOS does not let Goatd use the local network.
        case blocked
        case failed(String)
        case connected
    }

    var onState: (State) -> Void = { _ in }
    var onMessage: (InputMessage) -> Void = { _ in }
    /// The first message on every connection.
    var greeting: () -> InputMessage = { .ping }

    private static let service = "_goatd-input._tcp"
    private static let ecdhePSK = tls_ciphersuite_t(rawValue: 0xCCAC)! // ECDHE_PSK, CHACHA20_POLY1305, SHA256

    private let queue: DispatchQueue
    private let key: Data
    private let id: String
    private let name: String
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var found: [String: (name: String, endpoint: NWEndpoint, hasCode: Bool)] = [:]
    private var active: Channel?
    /// Connections that have not proved yet that they know the code.
    private var pending: [Channel] = []
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var problem: State?
    private var nextDialAt: TimeInterval = 0
    /// Since when a Mac with the same code is there but not connected.
    private var foundAt: TimeInterval?
    private static let patience: TimeInterval = 5
    /// True while the mouse is on another Mac. A lost connection must then give
    /// it back quickly. Otherwise checking rarely saves power.
    var isBusy = false {
        didSet {
            guard isBusy != oldValue else { return }
            busyChangedAt = ProcessInfo.processInfo.systemUptime
            schedule()
        }
    }
    private var busyChangedAt: TimeInterval = 0

    init(code: PairingCode, id: String, name: String, queue: DispatchQueue) {
        key = code.key
        self.id = id
        self.name = name
        self.queue = queue
    }

    func start() {
        onState(.searching)
        listen()
        browse()
        schedule()
    }

    func stop() {
        stopped = true
        timer?.cancel()
        listener?.cancel()
        browser?.cancel()
        ([active].compactMap { $0 } + pending).forEach { $0.close() }
        active = nil
        pending = []
    }

    func send(_ message: InputMessage) { active?.send(message) }

    /// Ends the current connection. A new one follows on its own.
    func disconnect() {
        guard let channel = active else { return }
        active = nil
        if foundAt != nil { foundAt = ProcessInfo.processInfo.systemUptime }
        channel.close()
        if !stopped { onState(.searching) }
    }

    // MARK: Finding

    private func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        let hint = Data("goatd".utf8).withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        sec_protocol_options_add_pre_shared_key(options, secret, hint)
        sec_protocol_options_append_tls_ciphersuite(options, Self.ecdhePSK)
        // Network.framework offers this kind of key only up to TLS 1.2.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        // Send every small movement at once instead of collecting them.
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVoice
        return parameters
    }

    private func listen() {
        do {
            let listener = try NWListener(using: parameters())
            listener.service = NWListener.Service(name: "\(name) \(id.prefix(6))", type: Self.service, txtRecord: NWTXTRecord(["id": id, "name": name, "proof": proof(of: id)]))
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.pending.count < 8 else { return connection.cancel() }
                self.adopt(connection, peerName: nil)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .failed(let error):
                    self.report(Self.state(for: error))
                    listener.cancel()
                    self.listener = nil
                case .waiting(let error): self.report(Self.state(for: error))
                default: break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            report(.failed(error.localizedDescription))
        }
    }

    /// Announced with the name, so both Macs can say at once that their codes
    /// differ. A failed handshake only shows on one side. It lets nobody in:
    /// that takes the code itself, which this does not reveal.
    private func proof(of id: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("announce \(id)".utf8), using: SymmetricKey(data: key))
        return mac.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func browse() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.found = [:]
            for result in results {
                guard case .bonjour(let record) = result.metadata, let peer = record["id"], peer != self.id else { continue }
                self.found[peer] = (record["name"] ?? "The other Mac", result.endpoint, record["proof"] == self.proof(of: peer))
            }
            if let other = self.found.values.first, !self.found.values.contains(where: \.hasCode) {
                self.report(.wrongCode(name: other.name))
            } else if case .wrongCode = self.problem {
                self.report(.searching)
            }
            self.nextDialAt = 0
            let isThere = self.found.values.contains(where: \.hasCode)
            self.foundAt = isThere ? self.foundAt ?? ProcessInfo.processInfo.systemUptime : nil
            self.dial()
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, browser === self.browser else { return }
            switch state {
            case .failed(let error):
                self.report(Self.state(for: error))
                browser.cancel()
                self.browser = nil
            case .waiting(let error): self.report(Self.state(for: error))
            case .ready: if self.problem == .blocked { self.report(.searching) }
            default: break
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    /// The Mac with the smaller id calls. The other one only calls when that has
    /// not worked for a while: a managed Mac may refuse every incoming
    /// connection, and then it has to be the one that calls.
    private func dial() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !stopped, active == nil, !pending.contains(where: \.isOutgoing), now >= nextDialAt else { return }
        let waited = now - (foundAt ?? now)
        let peers = found.filter { $0.value.hasCode && (id < $0.key || waited > Self.patience) }
        guard !peers.isEmpty else { return }
        // Not the same interval on both, so they do not keep calling each other at once.
        nextDialAt = now + (peers.keys.contains { id < $0 } ? 4 : 5)
        for peer in peers.values {
            adopt(NWConnection(to: peer.endpoint, using: parameters()), peerName: peer.name)
        }
    }

    private func adopt(_ connection: NWConnection, peerName: String?) {
        let channel = Channel(connection, isOutgoing: peerName != nil)
        pending.append(channel)
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel else { return }
            channel.send(self.greeting())
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel else { return }
            if channel === self.active { return self.onMessage(message) }
            // The first message proves the other side has the code too.
            guard case .hello(let hello) = message, hello.id != self.id else { return channel.close() }
            self.pending.removeAll { $0 === channel }
            channel.peerID = hello.id
            if let active = self.active {
                // The same Mac again means the old connection died unnoticed.
                guard active.peerID == hello.id else { return channel.close() }
                self.disconnect()
            }
            self.active = channel
            self.problem = nil
            self.onState(.connected)
            self.onMessage(message)
        }
        channel.onEnd = { [weak self, weak channel] error in
            guard let self, let channel else { return }
            if channel === self.active { return self.disconnect() }
            self.pending.removeAll { $0 === channel }
            if case .tls = error { self.report(.wrongCode(name: peerName ?? self.found.values.first?.name)) }
        }
        channel.start(on: queue)
    }

    private func report(_ state: State) {
        problem = state == .searching ? nil : state
        if active == nil, !stopped { onState(state) }
    }

    private static func state(for error: NWError) -> State {
        // kDNSServiceErr_PolicyDenied: the Local Network switch is off.
        if case .dns(let code) = error, code == -65570 { return .blocked }
        return .failed(error.localizedDescription)
    }

    // MARK: Staying connected

    private func schedule() {
        timer?.cancel()
        guard !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = isBusy ? 0.5 : 2.0
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(isBusy ? 50 : 500))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        pending.filter { now - $0.lastHeardAt > 6 }.forEach { $0.end(nil) }
        if let active {
            // Until just now the other Mac had no reason to answer this often.
            let heardAt = max(active.lastHeardAt, busyChangedAt)
            if now - heardAt > (isBusy ? 2 : 7) { disconnect() } else { active.send(.ping) }
        }
        if listener == nil { listen() }
        if browser == nil { browse() }
        dial()
    }

    /// The same on every start and different on a Mac set up from another one's
    /// backup, which a saved id would not be.
    static let thisMacID: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let hardware = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        // Hashed, because it is announced on the network.
        let digest = SHA256.hash(data: Data("goatd \(hardware ?? UUID().uuidString)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }()
}

/// One connection that carries messages.
private final class Channel {
    let isOutgoing: Bool
    var peerID: String?
    var onReady: () -> Void = {}
    var onMessage: (InputMessage) -> Void = { _ in }
    var onEnd: (NWError?) -> Void = { _ in }
    private(set) var lastHeardAt = ProcessInfo.processInfo.systemUptime

    private let connection: NWConnection
    private var framer = MessageFramer()
    private var unsent = 0
    /// Movement that waits for the network, added up into one message.
    private var waitingMove: InputEvent?
    private var ended = false

    init(_ connection: NWConnection, isOutgoing: Bool) {
        self.connection = connection
        self.isOutgoing = isOutgoing
    }

    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onReady()
                self?.receive()
            // Waiting would try the same address or code again and again.
            case .waiting(let error), .failed(let error): self?.end(error)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func send(_ message: InputMessage) {
        if case .input(let event) = message, case .move = event.action {
            if let waiting = waitingMove {
                if let merged = waiting.merged(with: event) { waitingMove = merged; return }
                flushMove()
            }
            // Two on their way keep it smooth; more would only add delay.
            if unsent >= 2 { waitingMove = event; return }
        } else {
            flushMove()
        }
        write(message)
    }

    func close() {
        ended = true
        connection.cancel()
    }

    func end(_ error: NWError?) {
        guard !ended else { return }
        close()
        onEnd(error)
    }

    private func flushMove() {
        guard let move = waitingMove else { return }
        waitingMove = nil
        write(.input(move))
    }

    private func write(_ message: InputMessage) {
        guard !ended else { return }
        do {
            let data = try MessageFramer.encode(message)
            unsent += 1
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.unsent -= 1
                if let error { self.end(error) } else { self.flushMove() }
            })
        } catch {
            NSLog("Goatd: could not encode an input message: \(error)")
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.ended else { return }
            if let data, !data.isEmpty {
                self.lastHeardAt = ProcessInfo.processInfo.systemUptime
                do {
                    for message in try self.framer.append(data) where !self.ended { self.onMessage(message) }
                } catch {
                    NSLog("Goatd: the other Mac sent something unreadable: \(error)")
                    return self.end(nil)
                }
            }
            if isComplete || error != nil { return self.end(error) }
            self.receive()
        }
    }
}
