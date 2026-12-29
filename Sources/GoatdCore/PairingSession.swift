import CryptoKit
import Foundation

/// Messages exchanged while two Macs pair over the local network.
public enum PairingMessage: Codable, Equatable, Sendable {
    public static let version = 1

    /// First message: commits to an ephemeral public key and nonce before seeing
    /// the other Mac's, so an attacker in the middle cannot grind keys to match
    /// the 6-digit verification number.
    case commit(Commit)
    /// Second message: reveals the committed public key and nonce.
    case reveal(Reveal)
    /// Sent once the user clicks Approve on this Mac. The tag proves both Macs
    /// arrived at the same shared secret and transcript.
    case approve(confirm: Data)
    /// Sent when the user clicks Decline or Cancel.
    case decline

    public struct Commit: Codable, Equatable, Sendable {
        public var version: Int
        public var id: String
        public var name: String
        public var hash: Data

        public init(version: Int = PairingMessage.version, id: String, name: String, hash: Data) {
            self.version = version
            self.id = id
            self.name = name
            self.hash = hash
        }
    }

    public struct Reveal: Codable, Equatable, Sendable {
        public var publicKey: Data
        public var nonce: Data

        public init(publicKey: Data, nonce: Data) {
            self.publicKey = publicKey
            self.nonce = nonce
        }
    }
}

/// Splits a byte stream into pairing messages: four bytes of length, then JSON.
public struct PairingFramer {
    public enum Failure: Error { case tooLong }
    /// Pairing messages are tiny; cap them tightly so an untrusted peer cannot
    /// consume memory.
    static let limit = 4 * 1024
    private var buffer = Data()

    public init() {}

    public static func encode(_ message: PairingMessage) throws -> Data {
        let body = try JSONEncoder().encode(message)
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: 4) + body
    }

    public mutating func append(_ data: Data) throws -> [PairingMessage] {
        buffer.append(data)
        var messages: [PairingMessage] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= Self.limit else { throw Failure.tooLong }
            guard buffer.count >= 4 + length else { break }
            messages.append(try JSONDecoder().decode(PairingMessage.self, from: buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return messages
    }
}

/// Pure state machine for mutual-approval pairing between two Macs.
///
/// Both Macs perform an ephemeral X25519 key agreement with commit-before-reveal,
/// derive a 6-digit verification number from the full transcript, and only emit
/// the shared `PairingCode` once both users have clicked Approve and exchanged
/// valid confirmation tags.
public struct PairingSession {
    public struct Approval: Equatable, Sendable {
        public var peerID: String
        public var peerName: String
        public var verificationCode: String
        public var localApproved: Bool
        public var peerApproved: Bool

        public init(peerID: String, peerName: String, verificationCode: String, localApproved: Bool, peerApproved: Bool) {
            self.peerID = peerID
            self.peerName = peerName
            self.verificationCode = verificationCode
            self.localApproved = localApproved
            self.peerApproved = peerApproved
        }
    }

    public enum Failure: Equatable, Sendable {
        case declined
        case cancelled
        case outdated
        case invalidMessage
    }

    public enum Phase: Equatable, Sendable {
        case handshaking
        case awaitingApproval(Approval)
        case completed(code: PairingCode, peerID: String, peerName: String)
        case failed(Failure)
    }

    public enum Effect: Equatable, Sendable {
        case send(PairingMessage)
        case close
    }

    private struct Derived {
        let transcript: Data
        let confirmKey: SymmetricKey
        let code: PairingCode
    }

    public private(set) var phase = Phase.handshaking

    private let id: String
    private let name: String
    private let privateKey: Curve25519.KeyAgreement.PrivateKey
    private let nonce: Data
    private var started = false
    private var peerCommit: PairingMessage.Commit?
    private var derived: Derived?

    public init(
        id: String,
        name: String,
        privateKey: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey(),
        nonce: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.privateKey = privateKey
        if let nonce, nonce.count == 16 {
            self.nonce = nonce
        } else {
            var generator = SystemRandomNumberGenerator()
            self.nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
        }
    }

    /// Sends this Mac's commitment once the pairing connection is ready.
    public mutating func start() -> [Effect] {
        guard !started, phase == .handshaking else { return [] }
        started = true
        let hash = Self.commitment(id: id, publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce)
        return [.send(.commit(.init(id: id, name: name, hash: hash)))]
    }

    /// Processes a message from the other Mac.
    public mutating func received(_ message: PairingMessage) -> [Effect] {
        switch message {
        case .commit(let commit):
            return handleCommit(commit)
        case .reveal(let reveal):
            return handleReveal(reveal)
        case .approve(let confirm):
            return handleApprove(confirm)
        case .decline:
            switch phase {
            case .handshaking, .awaitingApproval:
                phase = .failed(.declined)
                return [.close]
            case .completed, .failed:
                return []
            }
        }
    }

    /// Called when the user clicks Approve on this Mac.
    public mutating func approve() -> [Effect] {
        guard case .awaitingApproval(var approval) = phase, !approval.localApproved, let derived else { return [] }
        let tag = Self.approvalTag(for: id, transcript: derived.transcript, key: derived.confirmKey)
        approval.localApproved = true
        if approval.peerApproved {
            phase = .completed(code: derived.code, peerID: approval.peerID, peerName: approval.peerName)
        } else {
            phase = .awaitingApproval(approval)
        }
        return [.send(.approve(confirm: tag))]
    }

    /// Called when the user clicks Decline or Cancel on this Mac.
    public mutating func decline() -> [Effect] {
        switch phase {
        case .handshaking, .awaitingApproval:
            phase = .failed(.cancelled)
            return [.send(.decline), .close]
        case .completed, .failed:
            return []
        }
    }

    // MARK: - Steps

    private mutating func handleCommit(_ commit: PairingMessage.Commit) -> [Effect] {
        guard phase == .handshaking, peerCommit == nil else { return fail(.invalidMessage) }
        guard commit.version == PairingMessage.version else { return fail(.outdated) }
        guard !commit.id.isEmpty, commit.id != id, commit.hash.count == 32 else { return fail(.invalidMessage) }
        peerCommit = commit
        var effects: [Effect] = []
        if !started {
            started = true
            let hash = Self.commitment(id: id, publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce)
            effects.append(.send(.commit(.init(id: id, name: name, hash: hash))))
        }
        effects.append(.send(.reveal(.init(publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce))))
        return effects
    }

    private mutating func handleReveal(_ reveal: PairingMessage.Reveal) -> [Effect] {
        guard phase == .handshaking, let peerCommit, derived == nil else { return fail(.invalidMessage) }
        guard reveal.publicKey.count == 32, reveal.nonce.count == 16 else { return fail(.invalidMessage) }
        let expected = Self.commitment(id: peerCommit.id, publicKey: reveal.publicKey, nonce: reveal.nonce)
        guard expected == peerCommit.hash else { return fail(.invalidMessage) }

        do {
            let peerKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: reveal.publicKey)
            let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: peerKey)
            let transcript = Self.transcript(
                local: (id, privateKey.publicKey.rawRepresentation, nonce),
                peer: (peerCommit.id, reveal.publicKey, reveal.nonce)
            )
            let salt = Data(SHA256.hash(data: transcript))

            let verifyBytes = sharedSecret.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: salt,
                sharedInfo: Data("goatd pair verify 1".utf8),
                outputByteCount: 4
            ).withUnsafeBytes { Data($0) }
            let rawNumber = verifyBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
            let verificationCode = String(format: "%03d %03d", rawNumber / 1000, rawNumber % 1000)

            let confirmKey = sharedSecret.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: salt,
                sharedInfo: Data("goatd pair confirm 1".utf8),
                outputByteCount: 32
            )

            let codeEntropy = sharedSecret.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: salt,
                sharedInfo: Data("goatd pair code 1".utf8),
                outputByteCount: 16
            ).withUnsafeBytes { Data($0) }
            guard let code = PairingCode.derived(from: codeEntropy) else { return fail(.invalidMessage) }

            derived = Derived(transcript: transcript, confirmKey: confirmKey, code: code)
            let peerName = peerCommit.name.trimmingCharacters(in: .whitespacesAndNewlines)
            phase = .awaitingApproval(Approval(
                peerID: peerCommit.id,
                peerName: peerName.isEmpty ? "Another Mac" : peerName,
                verificationCode: verificationCode,
                localApproved: false,
                peerApproved: false
            ))
            return []
        } catch {
            return fail(.invalidMessage)
        }
    }

    private mutating func handleApprove(_ confirm: Data) -> [Effect] {
        guard case .awaitingApproval(var approval) = phase, !approval.peerApproved, let derived else {
            return fail(.invalidMessage)
        }
        let input = Self.approvalInput(for: approval.peerID, transcript: derived.transcript)
        guard HMAC<SHA256>.isValidAuthenticationCode(confirm, authenticating: input, using: derived.confirmKey) else {
            return fail(.invalidMessage)
        }
        approval.peerApproved = true
        if approval.localApproved {
            phase = .completed(code: derived.code, peerID: approval.peerID, peerName: approval.peerName)
            return [.close]
        }
        phase = .awaitingApproval(approval)
        return []
    }

    private mutating func fail(_ reason: Failure) -> [Effect] {
        phase = .failed(reason)
        return [.close]
    }

    // MARK: - Cryptography

    private static func commitment(id: String, publicKey: Data, nonce: Data) -> Data {
        var data = Data("goatd-pair-commit-v1".utf8)
        appendLengthPrefixed(Data(id.utf8), to: &data)
        data.append(publicKey)
        data.append(nonce)
        return Data(SHA256.hash(data: data))
    }

    private static func transcript(
        local: (id: String, publicKey: Data, nonce: Data),
        peer: (id: String, publicKey: Data, nonce: Data)
    ) -> Data {
        let ordered = local.id < peer.id ? [local, peer] : [peer, local]
        var data = Data("goatd-pair-transcript-v1".utf8)
        for side in ordered {
            appendLengthPrefixed(Data(side.id.utf8), to: &data)
            data.append(side.publicKey)
            data.append(side.nonce)
        }
        return data
    }

    private static func approvalInput(for senderID: String, transcript: Data) -> Data {
        var data = Data("goatd-pair-approve-v1".utf8)
        appendLengthPrefixed(Data(senderID.utf8), to: &data)
        data.append(transcript)
        return data
    }

    private static func approvalTag(for senderID: String, transcript: Data, key: SymmetricKey) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: approvalInput(for: senderID, transcript: transcript), using: key)
        return Data(mac)
    }

    private static func appendLengthPrefixed(_ bytes: Data, to target: inout Data) {
        var length = UInt32(bytes.count).bigEndian
        target.append(Data(bytes: &length, count: 4))
        target.append(bytes)
    }
}
