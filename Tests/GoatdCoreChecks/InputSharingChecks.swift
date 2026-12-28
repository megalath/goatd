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
}
