import XCTest
import Foundation
@testable import NearDeskKit

/// Synthetic data only. No TLS sockets, device records or audio units.
final class VoiceTests: XCTestCase {
    private let block = Data(repeating: 0xff, count: VoicePCM.bytes)

    func testProbeUsesRealPacketShapeAndFinalCumulativeReceipt() throws {
        XCTAssertEqual(VoicePCM.version, 2)
        XCTAssertFalse(VoiceRoute.probe.usesMicrophone)
        XCTAssertTrue(VoiceRoute.meter.usesMicrophone)
        XCTAssertTrue(VoiceRoute.blackHole2ch.usesMicrophone)
        XCTAssertNil(VoiceProbe.block(0))
        XCTAssertNil(VoiceProbe.block(151))
        XCTAssertNil(VoiceProbe.block(.max))
        XCTAssertEqual(VoiceProbe.count, 150)
        var tx = VoiceSender(), rx = VoiceReceiver()
        let request = VoiceRequest(route: .probe), control = UUID()
        XCTAssertTrue(tx.begin(request))
        XCTAssertNil(tx.probePacket(for: request.id))
        XCTAssertFalse(rx.ask(request, control: control, current: nil))
        XCTAssertTrue(rx.ask(request, control: control, current: control))
        let token = try XCTUnwrap(rx.allow(request, current: control))
        XCTAssertTrue(tx.accept(request.id, token: token))
        XCTAssertNil(tx.packet(for: request.id, block: block))
        XCTAssertNil(tx.probePacket(for: UUID()))
        XCTAssertFalse(tx.confirm(token, through: VoiceProbe.count))
        var distinct = Set<Data>()
        var lastReceipt: UInt32 = 0
        for i in 1...VoiceProbe.count {
            let value = try XCTUnwrap(tx.probePacket(for: request.id))
            let encoded = try Packet.signal(value).encoded()
            let (kind, size) = try Packet.header(Data(encoded.prefix(5)))
            XCTAssertEqual(size, encoded.count - 5)
            XCTAssertLessThanOrEqual(size, 2048)
            guard case let .signal(.voicePCM(id, seq, payload)) = try Packet.decode(Data(encoded.dropFirst(5)), kind: kind)
            else { return XCTFail("unexpected packet") }
            XCTAssertEqual(id, token)
            XCTAssertEqual(seq, i)
            XCTAssertEqual(payload.count, VoicePCM.bytes)
            XCTAssertTrue(distinct.insert(payload).inserted)
            let ack = i == 1 || i.isMultiple(of: 4) || i == 150
            XCTAssertEqual(rx.inspect(id, sequence: seq, block: payload, now: Double(i) * 0.02), .consume(acknowledge: ack))
            if ack {
                XCTAssertTrue(tx.confirm(token, through: i))
                lastReceipt = i
            }
        }
        XCTAssertEqual(lastReceipt, 150)
        XCTAssertEqual(distinct.count * VoicePCM.bytes, 96_000)
        XCTAssertNil(tx.probePacket(for: request.id))
        XCTAssertFalse(tx.confirm(token, through: 150))
        XCTAssertEqual(rx.inspect(token, sequence: 151, block: block, now: 3.1), .invalid)
        tx.clear()
        rx.clear()
        XCTAssertFalse(tx.confirm(token, through: 150))
        XCTAssertEqual(rx.inspect(token, sequence: 1, block: block, now: 4), .discard)
    }

    func testProbeRejectsChangedBytesReplaysAndNoProgress() throws {
        var rx = VoiceReceiver(), tx = VoiceSender()
        let request = VoiceRequest(route: .probe), control = UUID()
        XCTAssertTrue(rx.ask(request, control: control, current: control))
        let token = try XCTUnwrap(rx.allow(request, current: control))
        let frame = try XCTUnwrap(VoiceProbe.block(1))
        var changed = frame
        changed[changed.startIndex] ^= 1
        XCTAssertEqual(rx.inspect(token, sequence: 1, block: changed, now: 1), .invalid)
        XCTAssertEqual(rx.inspect(token, sequence: 2, block: frame, now: 1), .invalid)
        XCTAssertEqual(rx.inspect(token, sequence: 1, block: frame, now: 1), .consume(acknowledge: true))
        XCTAssertEqual(rx.inspect(token, sequence: 1, block: frame, now: 1), .invalid)
        XCTAssertEqual(rx.inspect(token, sequence: 2, block: frame, now: 1.02), .invalid)
        XCTAssertTrue(tx.begin(request))
        XCTAssertTrue(tx.accept(request.id, token: token))
        for _ in 1...12 { XCTAssertNotNil(tx.probePacket(for: request.id)) }
        XCTAssertNil(tx.probePacket(for: request.id))
        XCTAssertFalse(tx.confirm(UUID(), through: 1))
        XCTAssertTrue(tx.confirm(token, through: 1))
        XCTAssertEqual(tx.probePacket(for: request.id),
                       .voicePCM(token, sequence: 13, bytes: try XCTUnwrap(VoiceProbe.block(13))))
        tx.clear()
        let live = VoiceRequest(route: .meter)
        XCTAssertTrue(tx.begin(live))
        XCTAssertTrue(tx.accept(live.id, token: UUID()))
        XCTAssertNil(tx.probePacket(for: live.id))
        XCTAssertFalse(tx.confirm(token, through: 13))
    }

    @MainActor func testProbeHardDeadlineSurvivesRefreshButNotNewSession() {
        var now: TimeInterval = 0
        let deadline = VoiceDeadline(now: { now })
        deadline.start { XCTFail("No waiting") }
        defer { deadline.cancel() }
        deadline.refresh(starting: true, probe: true)
        for second in 1...9 {
            now = Double(second)
            XCTAssertTrue(deadline.valid)
            deadline.refresh()
        }
        now = 10
        XCTAssertFalse(deadline.valid)
        deadline.refresh()
        XCTAssertFalse(deadline.valid)
        deadline.start { XCTFail("No waiting") }
        deadline.refresh(starting: true)
        now = 14
        XCTAssertTrue(deadline.valid)
    }

    func testOldViewersIgnoreVoiceAndOldHostsDoNotAdvertiseIt() throws {
        enum Legacy: Codable, Equatable {
            case viewing(VideoSize, demo: Bool, rightClick: Bool?, keyboard: Bool?)
        }
        let size = VideoSize(width: 1280, height: 800, framesPerSecond: 60)
        let old = Legacy.viewing(size, demo: false, rightClick: true, keyboard: true)
        let current = Signal.viewing(size, demo: false, rightClick: true, keyboard: true, voiceVersion: VoicePCM.version)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(Legacy.self, from: encoder.encode(current)), old)
        XCTAssertEqual(try decoder.decode(Signal.self, from: encoder.encode(old)),
                       .viewing(size, demo: false, rightClick: true, keyboard: true))
    }

    func testWireFitsExistingSignalLimitEvenWithEscapedBase64() throws {
        let request = VoiceRequest(route: .blackHole2ch)
        let grant = UUID()
        let messages: [Signal] = [
            .voiceAsk(UUID(), request), .voiceAllow(request.id, token: grant),
            .voicePCM(grant, sequence: UInt32.max, bytes: block),
            .voiceAck(grant, through: 8), .voiceEnd(request.id, .interrupted)
        ]
        for message in messages {
            let wire = try Packet.signal(message).encoded()
            let (kind, size) = try Packet.header(Data(wire.prefix(5)))
            XCTAssertEqual(kind, .signal)
            XCTAssertEqual(size, wire.count - 5)
            XCTAssertLessThanOrEqual(size, 2048)
            guard case let .signal(value) = try Packet.decode(Data(wire.dropFirst(5)), kind: kind) else {
                return XCTFail("Expected a signal")
            }
            XCTAssertEqual(value, message)
        }
        XCTAssertThrowsError(try Packet.signal(.voicePCM(grant, sequence: 1, bytes: block + block + block)).encoded())
    }

    func testPhoneIntentAndLiveGrantRequiredAndStaleCallbacksCannotReopenAudio() throws {
        var phone = VoiceSender(), mac = VoiceReceiver()
        let control = UUID()
        let ask = VoiceRequest(route: .meter)
        XCTAssertFalse(phone.accept(ask.id, token: UUID()))
        XCTAssertTrue(phone.begin(ask))
        XCTAssertFalse(phone.begin(ask))
        XCTAssertNil(phone.packet(for: ask.id, block: block))
        XCTAssertFalse(mac.ask(ask, control: control, current: nil))
        XCTAssertFalse(mac.ask(ask, control: UUID(), current: control))
        XCTAssertNil(mac.allow(ask, current: control))
        XCTAssertTrue(mac.ask(ask, control: control, current: control))
        XCTAssertFalse(mac.ask(VoiceRequest(route: .blackHole2ch), control: control, current: control))
        XCTAssertNil(mac.allow(VoiceRequest(route: .blackHole2ch), current: control))
        XCTAssertEqual(mac.inspect(control, sequence: 1, block: block, now: 1), .discard)
        XCTAssertNil(mac.allow(ask, current: nil))
        XCTAssertNil(mac.allow(ask, current: UUID()))
        let first = try XCTUnwrap(mac.allow(ask, current: control))
        XCTAssertNotEqual(first, control)
        XCTAssertNil(mac.allow(ask, current: control))
        XCTAssertFalse(phone.accept(UUID(), token: first))
        XCTAssertTrue(phone.accept(ask.id, token: first))
        XCTAssertFalse(phone.accept(ask.id, token: UUID()))
        XCTAssertEqual(phone.packet(for: ask.id, block: block), .voicePCM(first, sequence: 1, bytes: block))
        XCTAssertEqual(mac.inspect(first, sequence: 1, block: block, now: 1), .consume(acknowledge: true))
        mac.clear()
        phone.clear()
        XCTAssertNil(phone.packet(for: ask.id, block: block))
        XCTAssertFalse(phone.accept(ask.id, token: first))
        XCTAssertNil(mac.allow(ask, current: control))
        let next = VoiceRequest(route: .meter)
        XCTAssertTrue(phone.begin(next))
        XCTAssertTrue(mac.ask(next, control: control, current: control))
        let second = try XCTUnwrap(mac.allow(next, current: control))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(phone.accept(ask.id, token: first))
        XCTAssertTrue(phone.accept(next.id, token: second))
        XCTAssertNil(phone.packet(for: ask.id, block: block))
        XCTAssertEqual(mac.inspect(first, sequence: 2, block: block, now: 2), .discard)
        XCTAssertEqual(mac.inspect(second, sequence: 1, block: block, now: 2), .consume(acknowledge: true))
    }

    func testNoUnboundedBacklogOrForgedAcknowledgement() {
        var sender = VoiceSender()
        let ask = VoiceRequest(route: .meter), grant = UUID()
        XCTAssertTrue(sender.begin(ask))
        XCTAssertTrue(sender.accept(ask.id, token: grant))
        XCTAssertNil(sender.packet(for: ask.id, block: Data()))
        for seq in 1...12 {
            XCTAssertEqual(sender.packet(for: ask.id, block: block),
                           .voicePCM(grant, sequence: UInt32(seq), bytes: block))
        }
        XCTAssertNil(sender.packet(for: ask.id, block: block))
        XCTAssertFalse(sender.confirm(UUID(), through: 4))
        XCTAssertFalse(sender.confirm(grant, through: 13))
        XCTAssertTrue(sender.confirm(grant, through: 4))
        XCTAssertFalse(sender.confirm(grant, through: 4))
        XCTAssertFalse(sender.confirm(grant, through: 1))
        XCTAssertEqual(sender.packet(for: ask.id, block: block), .voicePCM(grant, sequence: 13, bytes: block))
    }

    @MainActor func testDelayedTimerAndStaleRefreshCannotReviveMicrophone() {
        var now: TimeInterval = 50
        let deadline = VoiceDeadline(now: { now })
        XCTAssertFalse(deadline.valid)
        deadline.start { XCTFail("No actual waiting required") }
        defer { deadline.cancel() }
        now = 79.99
        XCTAssertTrue(deadline.valid)
        now = 80
        XCTAssertFalse(deadline.valid)
        deadline.refresh(starting: true)
        XCTAssertFalse(deadline.valid)
        deadline.start { XCTFail("No actual waiting required") }
        deadline.refresh(starting: true)
        now += 4
        XCTAssertTrue(deadline.valid)
        deadline.refresh()
        now += 2
        XCTAssertFalse(deadline.valid)
        deadline.cancel()
        deadline.refresh()
        XCTAssertFalse(deadline.valid)
    }

    func testLengthOrderBurstAndPeak() throws {
        var mac = VoiceReceiver()
        let ask = VoiceRequest(route: .meter), control = UUID()
        XCTAssertTrue(mac.ask(ask, control: control, current: control))
        let id = try XCTUnwrap(mac.allow(ask, current: control))
        for length in [0, 639, 641, 2048] {
            XCTAssertEqual(mac.inspect(id, sequence: 1, block: Data(repeating: 0, count: length), now: 0), .invalid)
        }
        XCTAssertEqual(mac.inspect(id, sequence: 2, block: block, now: 0), .invalid)
        for seq in UInt32(1)...16 {
            XCTAssertEqual(mac.inspect(id, sequence: seq, block: block, now: 0),
                           .consume(acknowledge: seq == 1 || seq.isMultiple(of: 4)))
        }
        XCTAssertEqual(mac.inspect(id, sequence: 16, block: block, now: 0), .invalid)
        XCTAssertEqual(mac.inspect(id, sequence: 17, block: block, now: 0), .invalid)
        XCTAssertEqual(mac.inspect(id, sequence: 17, block: block, now: 0.02), .consume(acknowledge: false))
        var data = Data(repeating: 0, count: 640)
        XCTAssertEqual(VoicePCM.peak(data), 0)
        data[639] = 0x40
        XCTAssertEqual(VoicePCM.peak(data), 0.5)
        data[1] = 0x80
        XCTAssertEqual(VoicePCM.peak(data), 1)
        XCTAssertNil(VoicePCM.peak(Data(data.dropLast())))
    }
}
