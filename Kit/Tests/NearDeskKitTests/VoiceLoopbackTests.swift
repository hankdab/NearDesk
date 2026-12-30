#if os(macOS)
import Foundation
import XCTest
@testable import NearDeskKit

/// Exercise actual TLS framing, probe, acknowledgements and control together.
/// The test owns the two protocol machines, not production session policy.
/// No loopback exception is added to the apps, no hardware or vault is opened.
final class VoiceLoopbackTests: XCTestCase {
    @MainActor func testSyntheticProbeSharesTLSWithDragAndEndsOnDisconnect() throws {
        let mac = try SessionIdentity(.mac), phone = try SessionIdentity(.phone)
        let window = try PairingWindow(identity: mac, phone: phone.fingerprint, local: .loopback)
        var server: Peer?, client: Peer?, clock: DispatchSourceTimer?
        var tx = VoiceSender(), rx = VoiceReceiver()
        let request = VoiceRequest(route: .probe)
        let receipt = expectation(description: "phone sees cumulative 150/150 receipt")
        let ended = expectation(description: "peer teardown clears grant and releases drag")
        var received: UInt32 = 0, lastAck: UInt32 = 0
        var actions: [LocalPointer] = []
        let gate = ControlGate(format: VideoSize(width: 800, height: 500),
            display: CGRect(x: 0, y: 0, width: 800, height: 500)) { actions.append($0) }
        defer { clock?.cancel(); clock = nil; window.cancel(); client?.stop(); server?.stop() }
        window.onInvite = { invite in
            do {
                XCTAssertEqual(invite.address, "127.0.0.1")
                let peer = try Peer.dial(invite, identity: phone, local: .loopback)
                client = peer
                peer.onReady = { [weak peer] in
                    XCTAssertFalse(peer?.allowsVoiceNegotiation ?? true)
                    peer?.send(.request)
                }
                peer.onPacket = { [weak peer] packet in
                    switch packet {
                    case .signal(.permission(let control?)):
                        XCTAssertTrue(tx.begin(request))
                        peer?.send(.voiceAsk(control, request))
                    case .signal(.voiceAllow(let id, let token)):
                        guard tx.accept(id, token: token), let lease = gate.grant else { return XCTFail() }
                        let tick = DispatchSource.makeTimerSource(queue: .main)
                        tick.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20))
                        tick.setEventHandler { [weak peer] in
                            guard let peer, peer.hasAudioCapacity,
                                  let message = tx.probePacket(for: id) else { return }
                            peer.send(message)
                            if case .voicePCM(_, let sequence, _) = message {
                                if sequence == 20 { peer.send(.pointer(lease, .down(10, 20))) }
                                if sequence == 90 { peer.send(.pointer(lease, .drag(40, 60))) }
                                if sequence == VoiceProbe.count { clock?.cancel(); clock = nil }
                            }
                        }
                        clock = tick
                        tick.resume()
                    case .signal(.voiceAck(let token, let sequence)):
                        XCTAssertTrue(tx.confirm(token, through: sequence))
                        lastAck = sequence
                        if sequence == VoiceProbe.count { receipt.fulfill() }
                    default: XCTFail("unexpected test response")
                    }
                }
                peer.onClose = { _ in tx.clear() }
                peer.start()
            } catch { XCTFail(error.localizedDescription) }
        }
        window.onAccept = { peer in
            server = peer
            XCTAssertEqual(peer.authenticatedPhone, phone.fingerprint)
            XCTAssertFalse(peer.allowsVoiceNegotiation)
            peer.onPacket = { [weak peer] packet in
                switch packet {
                case .signal(.request): peer?.send(.permission(gate.enableLocally()))
                case .signal(.voiceAsk(let control, let asked)):
                    guard asked == request, asked.route == .probe,
                          rx.ask(asked, control: control, current: gate.grant),
                          let token = rx.allow(asked, current: gate.grant) else { return XCTFail() }
                    peer?.send(.voiceAllow(asked.id, token: token))
                case .signal(.pointer(let lease, let event)):
                    XCTAssertTrue(gate.apply(event, grant: lease))
                case .signal(.voicePCM(let token, let sequence, let data)):
                    let verdict = rx.inspect(token, sequence: sequence, block: data,
                                             now: ProcessInfo.processInfo.systemUptime)
                    guard case .consume(let ack) = verdict else { return XCTFail("invalid synthetic frame") }
                    received += 1
                    if ack { peer?.send(.voiceAck(token, through: sequence)) }
                default: XCTFail("unexpected test signal")
                }
            }
            peer.onClose = { _ in
                rx.clear()
                gate.revoke()
                ended.fulfill()
            }
        }
        try window.start()
        wait(for: [receipt], timeout: 12)
        XCTAssertEqual(received, 150)
        XCTAssertEqual(lastAck, 150)
        XCTAssertTrue(gate.held)
        XCTAssertEqual(actions.count, 2)
        client?.stop()
        wait(for: [ended], timeout: 4)
        XCTAssertNil(tx.grant)
        XCTAssertNil(rx.grant)
        XCTAssertNil(gate.grant)
        XCTAssertEqual(actions, [.down(CGPoint(x: 10, y: 20)), .drag(CGPoint(x: 40, y: 60)),
                                 .up(CGPoint(x: 40, y: 60))])
    }
}
#endif
