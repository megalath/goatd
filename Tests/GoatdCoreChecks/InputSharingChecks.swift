import CoreGraphics
import Foundation
import GoatdCore

/// The rules for sharing a mouse and keyboard, with one wide monitor and the
/// other Mac below it.
func runInputSharingChecks(_ c: inout Checker) {
    let monitor = CGRect(x: 0, y: 0, width: 5120, height: 1440)
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)

    // Layout
    let wide = ScreenLayout(displays: [monitor])
    c.equal(wide.exit(at: CGPoint(x: 2560, y: 1439.99), edge: .bottom, span: .whole)?.fraction, 0.5, "the bottom edge, halfway")
    c.expect(wide.exit(at: CGPoint(x: 2560, y: 1400), edge: .bottom, span: .whole) == nil, "not at the edge")
    c.expect(wide.exit(at: CGPoint(x: 2560, y: 1439), edge: .bottom, span: .last) == nil, "outside the chosen part")
    c.expect(wide.exit(at: CGPoint(x: 5119, y: 1439), edge: .bottom, span: .last) != nil, "inside the chosen part")
    c.equal(wide.entry(fraction: 0, edge: .bottom, span: .last)?.x.rounded(), 3413, "comes back in the chosen part")
    let stacked = ScreenLayout(displays: [monitor, CGRect(x: 1000, y: 1440, width: 1512, height: 982)])
    c.expect(stacked.exit(at: CGPoint(x: 1500, y: 1439), edge: .bottom, span: .whole) == nil, "a display of this Mac is there")
    c.expect(stacked.exit(at: CGPoint(x: 4000, y: 1439), edge: .bottom, span: .whole) != nil, "nothing is below here")
    c.equal(stacked.moved(CGPoint(x: 1500, y: 1430), dx: 0, dy: 50), CGPoint(x: 1500, y: 1480), "moves to the next display")
    c.equal(stacked.moved(CGPoint(x: 4000, y: 1430), dx: 0, dy: 50), CGPoint(x: 4000, y: 1439), "stops at the edge")

    func session(_ displays: [CGRect], _ edge: ScreenEdge) -> InputSession {
        var session = InputSession()
        session.layout = ScreenLayout(displays: displays)
        session.edge = edge
        session.isReady = true
        session.peerIsReady = true
        return session
    }
    let bottom = CGPoint(x: 2560, y: 1439.99)
    func pushAcross(_ main: inout InputSession) -> [InputSession.Effect] {
        _ = main.localMove(to: bottom, dx: 0, dy: 50, at: 10)
        return main.localMove(to: bottom, dx: 0, dy: 50, at: 10.2)
    }

    // Crossing
    var main = session([monitor], .bottom)
    c.equal(main.localMove(to: bottom, dx: 0, dy: 400, at: 1), [], "a flick to the Dock stays")
    c.equal(main.localMove(to: bottom, dx: 0, dy: 5, at: 2), [], "a pause starts the push again")
    c.equal(pushAcross(&main), [.send(.enter(fraction: 0.5)), .capture], "a steady push crosses")
    c.equal(main.phase, .controlling, "controls the other Mac")
    var easy = session([monitor], .bottom)
    easy.needsPush = false
    c.equal(easy.localMove(to: bottom, dx: 0, dy: 1, at: 1).count, 2, "without push the edge is enough")
    for change in [{ (s: inout InputSession) in s.edge = nil }, { $0.peerIsReady = false }, { $0.isReady = false }] {
        var blocked = session([monitor], .bottom)
        change(&blocked)
        c.equal(pushAcross(&blocked), [], "does not cross before setup is complete")
        c.equal(blocked.phase, .local, "stays local")
    }

    // Keys around the crossing
    let up = InputEvent(.key(code: 0, isDown: false, isRepeat: false))
    let down = InputEvent(.key(code: 0, isDown: true, isRepeat: false))
    c.expect(!main.captured(up).isTaken, "a key pressed before crossing is released here")
    let held = main.captured(InputEvent(.key(code: 0, isDown: true, isRepeat: true)))
    c.expect(held.isTaken && held.effects.isEmpty, "and its repeats go nowhere")
    c.equal(main.captured(down).effects, [.send(.input(down))], "typing goes to the other Mac")
    c.expect(main.captured(up).isTaken, "and so does its release")

    // The other Mac
    var other = session([laptop], .top)
    c.equal(other.received(.enter(fraction: 0.5), pointer: .zero, at: 1), [.showPointer(at: CGPoint(x: 756, y: 4))], "arrives at the top")
    let move = InputEvent(.move(dx: 0, dy: 100))
    c.equal(other.received(.input(move), pointer: .zero, at: 1.1), [.play(move, at: CGPoint(x: 756, y: 104))], "moves")
    let press = InputEvent(.button(number: 0, isDown: true, clicks: 1)), release = InputEvent(.button(number: 0, isDown: false, clicks: 1))
    let away = InputEvent(.move(dx: 0, dy: -200))
    _ = other.received(.input(press), pointer: .zero, at: 1.2)
    for time in [1.3, 1.4, 1.6] { _ = other.received(.input(away), pointer: .zero, at: time) }
    c.equal(other.phase, .controlled, "a drag does not leave")
    _ = other.received(.input(release), pointer: .zero, at: 1.7)
    _ = other.received(.input(away), pointer: .zero, at: 1.8)
    let last = other.received(.input(away), pointer: .zero, at: 2).last
    c.equal(last, .send(.release(fraction: 0.5)), "a push gives the mouse back")
    c.equal(main.received(.release(fraction: 0.5), pointer: .zero, at: 3), [.stopCapture(pointer: CGPoint(x: 2560, y: 1436))], "and it returns at the same place")
    c.equal(main.phase, .local, "local again")
    c.equal(other.received(.input(down), pointer: .zero, at: 3), [], "late input is ignored")

    // Losing the connection
    _ = other.received(.enter(fraction: nil), pointer: CGPoint(x: 9, y: 9), at: 4)
    _ = other.received(.input(down), pointer: .zero, at: 4.1)
    c.equal(other.disconnected(), [.play(up, at: CGPoint(x: 9, y: 9))], "no key stays down")
    _ = pushAcross(&main)
    c.equal(main.disconnected(), [.stopCapture(pointer: nil)], "the mouse comes back")
    c.equal(main.toggle(), [], "no switching without the other Mac")

    // Both cross at once
    var winner = session([monitor], .bottom), loser = session([laptop], .top)
    winner.winsTies = true
    _ = winner.toggle()
    _ = loser.toggle()
    _ = winner.received(.enter(fraction: nil), pointer: .zero, at: 1)
    _ = loser.received(.enter(fraction: nil), pointer: .zero, at: 1)
    c.equal([winner.phase, loser.phase], [.controlling, .controlled], "one of them wins")

    // Messages
    do {
        let scroll = InputEvent(.scroll(.init(lines: [1, 0], points: [10.5, 0], fixed: [1.05, 0], isContinuous: true, phase: 2, momentum: 0)), flags: 0x100)
        let messages: [InputMessage] = [
            .hello(.init(id: "a", name: "Mac", isReady: true, arrangement: Arrangement(edge: .top, chosenAt: Date(timeIntervalSinceReferenceDate: 1)))),
            .enter(fraction: nil), .input(scroll), .input(down), .ping,
        ]
        let stream = try messages.map(MessageFramer.encode).reduce(Data(), +)
        var framer = MessageFramer()
        var received: [InputMessage] = []
        for byte in stream { received += try framer.append(Data([byte])) }
        c.equal(received, messages, "messages survive any split")
        var broken = MessageFramer()
        c.expect((try? broken.append(Data([255, 255, 255, 255]))) == nil, "an endless message is refused")
    } catch {
        c.expect(false, "messages threw \(error)")
    }
    c.equal(move.merged(with: away), InputEvent(.move(dx: 0, dy: -100)), "moves add up")
    c.expect(move.merged(with: down) == nil, "a key never merges")

    // Clipboard
    do {
        let clip = SharedClip(items: [["public.png": Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 / 7) })], ["public.html": Data("b".utf8)]])
        let encoded = try clip.encoded()
        var sender = ClipSender(), receiver = ClipReceiver()
        _ = receiver.add(sender.start(Data(count: 90_000))[0])
        var onTheWay = sender.start(encoded), most = 0
        var whole: Data?
        while !onTheWay.isEmpty {
            most = max(most, onTheWay.count)
            let part = onTheWay.removeFirst()
            c.expect(whole == nil, "nothing follows the last part")
            whole = receiver.add(part)
            if let next = sender.partArrived(id: part.id, bytes: part.data.count) { onTheWay.append(next) }
        }
        c.equal(try whole.map(SharedClip.init(encoded:)), clip, "a clip arrives whole, also after an unfinished one")
        c.equal(most, 8, "only a few parts are on the way at once")
        c.expect(!sender.isSending, "and then it is done")
        let part = sender.start(encoded)[0]
        c.expect(sender.isSending, "a clip that has not arrived is known")
        var framer = MessageFramer()
        c.equal(try framer.append(MessageFramer.encode(.clip(part))), [.clip(part)], "a part fits into a message")
        c.expect(receiver.add(ClipPart(id: 99, total: SharedClip.limit + 1, data: Data(count: 1))) == nil, "a clip that is too large is refused")
    } catch {
        c.expect(false, "the clipboard threw \(error)")
    }

    // Pairing code
    let code = PairingCode.random()
    c.equal(PairingCode(code.display.lowercased()), code, "a code can be typed as shown")
    c.equal(PairingCode("oil0-0000-0000-0000")?.text, "0110000000000000", "look-alike letters are read as digits")
    c.expect(PairingCode("1234") == nil, "a short code is refused")
    c.expect(PairingCode.random() != code && PairingCode.random().key != code.key, "codes differ")
    c.equal(code.key.count, 32, "key length")
    c.expect(PairingCode.derived(from: Data(count: 15)) == nil, "too little entropy is refused")
    let derivedA = PairingCode.derived(from: Data(0..<16))
    let derivedB = PairingCode.derived(from: Data(0..<16))
    c.expect(derivedA != nil && derivedA == derivedB, "derived pairing code is deterministic")

    // Pairing messages & framing
    do {
        let messages: [PairingMessage] = [
            .commit(.init(id: "mac-a", name: "Mac Studio", hash: Data(repeating: 0xAA, count: 32))),
            .reveal(.init(publicKey: Data(repeating: 0xBB, count: 32), nonce: Data(repeating: 0xCC, count: 16))),
            .approve(confirm: Data(repeating: 0xDD, count: 32)),
            .decline,
        ]
        let stream = try messages.map(PairingFramer.encode).reduce(Data(), +)
        var framer = PairingFramer()
        var received: [PairingMessage] = []
        for byte in stream { received += try framer.append(Data([byte])) }
        c.equal(received, messages, "pairing messages survive any split")
        var broken = PairingFramer()
        c.expect((try? broken.append(Data([0, 0, 0x20, 0]))) == nil, "an oversized pairing message is refused")
    } catch {
        c.expect(false, "pairing messages threw \(error)")
    }

    // Mutual-approval pairing session
    func exchange(_ initiator: inout PairingSession, _ responder: inout PairingSession) {
        var toResponder = initiator.start().compactMap { if case .send(let m) = $0 { m } else { nil } }
        var toInitiator: [PairingMessage] = []
        while !toResponder.isEmpty || !toInitiator.isEmpty {
            if !toResponder.isEmpty {
                let msg = toResponder.removeFirst()
                toInitiator += responder.received(msg).compactMap { if case .send(let m) = $0 { m } else { nil } }
            }
            if !toInitiator.isEmpty {
                let msg = toInitiator.removeFirst()
                toResponder += initiator.received(msg).compactMap { if case .send(let m) = $0 { m } else { nil } }
            }
        }
    }

    func deliver(_ effects: [PairingSession.Effect], to target: inout PairingSession) -> [PairingSession.Effect] {
        effects.flatMap { effect -> [PairingSession.Effect] in
            guard case .send(let message) = effect else { return [] }
            return target.received(message)
        }
    }

    // Initiator approves first, then responder approves
    var studio = PairingSession(id: "aaa111", name: "Mac Studio")
    var laptopPair = PairingSession(id: "bbb222", name: "MacBook Pro")
    exchange(&studio, &laptopPair)
    if case .awaitingApproval(let a) = studio.phase, case .awaitingApproval(let b) = laptopPair.phase {
        c.equal(a.verificationCode, b.verificationCode, "both Macs compute the same verification number")
        c.equal(a.verificationCode.count, 7, "verification number formatted as XXX XXX")
        c.equal(a.peerName, "MacBook Pro", "initiator sees responder name")
        c.equal(b.peerName, "Mac Studio", "responder sees initiator name")
        c.expect(!a.localApproved && !a.peerApproved && !b.localApproved && !b.peerApproved, "neither approved yet")
    } else {
        c.expect(false, "both Macs should await approval")
    }
    let studioApprove = studio.approve()
    c.expect({ if case .awaitingApproval(let a) = studio.phase { a.localApproved && !a.peerApproved } else { false } }(), "first approval waits for the other Mac")
    _ = deliver(studioApprove, to: &laptopPair)
    c.expect({ if case .awaitingApproval(let b) = laptopPair.phase { !b.localApproved && b.peerApproved } else { false } }(), "second Mac sees peer approved")
    let laptopApprove = laptopPair.approve()
    let finishEffects = deliver(laptopApprove, to: &studio)
    c.equal(finishEffects, [.close], "first Mac closes once peer approval arrives")
    var firstPairedCode: PairingCode?
    if case .completed(let codeA, let peerA, _) = studio.phase, case .completed(let codeB, let peerB, _) = laptopPair.phase {
        c.equal(codeA, codeB, "both Macs derive the exact same pairing code")
        c.equal(peerA, "bbb222", "initiator completed with responder ID")
        c.equal(peerB, "aaa111", "responder completed with initiator ID")
        firstPairedCode = codeA
    } else {
        c.expect(false, "both Macs should complete pairing")
    }

    // Simultaneous approval (messages cross in flight) and fresh ephemeral code
    var simA = PairingSession(id: "aaa111", name: "Mac Studio")
    var simB = PairingSession(id: "bbb222", name: "MacBook Pro")
    exchange(&simA, &simB)
    let approveA = simA.approve()
    let approveB = simB.approve()
    _ = deliver(approveA, to: &simB)
    _ = deliver(approveB, to: &simA)
    if case .completed(let codeA, _, _) = simA.phase, case .completed(let codeB, _, _) = simB.phase {
        c.equal(codeA, codeB, "simultaneous approval derives matching codes")
        c.expect(codeA != firstPairedCode, "each pairing generates a fresh code")
    } else {
        c.expect(false, "simultaneous approval should complete on both Macs")
    }

    // Decline cancels both sides
    var decA = PairingSession(id: "aaa111", name: "Mac Studio")
    var decB = PairingSession(id: "bbb222", name: "MacBook Pro")
    exchange(&decA, &decB)
    let declineEffects = decB.decline()
    c.equal(decB.phase, .failed(.cancelled), "declining side cancels")
    _ = deliver(declineEffects, to: &decA)
    c.equal(decA.phase, .failed(.declined), "other side sees declined")

    // Tampered reveal (broken commitment) is rejected
    var victim = PairingSession(id: "aaa111", name: "Mac Studio")
    _ = victim.start()
    _ = victim.received(.commit(.init(id: "bbb222", name: "Fake", hash: Data(repeating: 1, count: 32))))
    let tamperEffects = victim.received(.reveal(.init(publicKey: Data(repeating: 2, count: 32), nonce: Data(repeating: 3, count: 16))))
    c.equal(victim.phase, .failed(.invalidMessage), "mismatched commitment is rejected")
    c.equal(tamperEffects, [.close], "broken commitment closes immediately")

    // Tampered approval confirmation tag is rejected
    var badA = PairingSession(id: "aaa111", name: "Mac Studio")
    var badB = PairingSession(id: "bbb222", name: "MacBook Pro")
    exchange(&badA, &badB)
    let badTagEffects = badA.received(.approve(confirm: Data(repeating: 0xFF, count: 32)))
    c.equal(badA.phase, .failed(.invalidMessage), "forged approval tag is rejected")
    c.equal(badTagEffects, [.close], "forged approval closes immediately")

    // Version mismatch and self-ID are rejected
    var verCheck = PairingSession(id: "aaa111", name: "Mac Studio")
    _ = verCheck.start()
    _ = verCheck.received(.commit(.init(version: 99, id: "bbb222", name: "Future", hash: Data(count: 32))))
    c.equal(verCheck.phase, .failed(.outdated), "unknown pairing version is rejected as outdated")

    var selfCheck = PairingSession(id: "aaa111", name: "Mac Studio")
    _ = selfCheck.start()
    _ = selfCheck.received(.commit(.init(id: "aaa111", name: "Self", hash: Data(count: 32))))
    c.equal(selfCheck.phase, .failed(.invalidMessage), "pairing with own ID is refused")
}
