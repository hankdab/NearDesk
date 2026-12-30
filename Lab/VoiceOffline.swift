#if NEARDESK_OFFLINE_VOICE
import Foundation

/// In-memory path through the same framer, signal codec, grants, resampler
/// and stereo ring used by the apps. No device, settings, network or TLS.
@main
struct VoiceOffline {
    private enum Failure: Error { case check(String) }

    private static func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw Failure.check(label) }
    }

    private static func wire(_ signal: Signal) throws -> Signal {
        let packet = try Packet.signal(signal).encoded()
        let (kind, size) = try Packet.header(Data(packet.prefix(5)))
        try check(kind == .signal && size <= 2048 && size == packet.count - 5, "packet bound")
        guard case let .signal(decoded) = try Packet.decode(Data(packet.dropFirst(5)), kind: kind),
              decoded == signal else { throw Failure.check("signal round trip") }
        return decoded
    }

    private static func oneRun(_ rate: Int) throws {
        var tx = VoiceSender(), rx = VoiceReceiver()
        let request = VoiceRequest(route: .blackHole2ch)
        let control = UUID()
        try check(tx.begin(request), "local choice")
        try check(tx.packet(for: request.id, block: Data(repeating: 0, count: 640)) == nil, "no approval")
        guard case let .voiceAsk(lease, inbound) = try wire(.voiceAsk(control, request)) else {
            throw Failure.check("request")
        }
        try check(!rx.ask(inbound, control: lease, current: nil), "read-only")
        try check(rx.ask(inbound, control: lease, current: control), "control")
        guard let token = rx.allow(inbound, current: control),
              case let .voiceAllow(id, permit) = try wire(.voiceAllow(inbound.id, token: token)),
              tx.accept(id, token: permit) else { throw Failure.check("approval") }
        let framer = MicrophoneFramer()
        let resampler = try VoiceResampler(rate: Double(rate))
        let ring = VoiceRing(capacity: rate / 10)
        defer { resampler.clear(); ring.close() }
        var tick = 0
        var lastAck: UInt32 = 0
        var total: Int = 0, crossings = 0, measured = 0
        var energy = 0.0
        var previous: Float = 0
        let frameCount = 150
        for index in 0..<frameCount {
            let now = Double(index) * 0.02
            var frame = Data(capacity: VoicePCM.bytes)
            for _ in 0..<VoicePCM.samples {
                let v = Int((16384 * sin(2 * Double.pi * Double(tick) / 16)).rounded())
                frame.append(UInt8(truncatingIfNeeded: v))
                frame.append(UInt8(truncatingIfNeeded: v >> 8))
                tick = (tick + 1) % 16
            }
            func part(_ bytes: Data, time: TimeInterval) -> Data? {
                bytes.withUnsafeBytes { framer.push($0.baseAddress!, count: bytes.count, now: time) }
            }
            let cut = 2 * (1 + (index * 29) % 319)
            try check(part(Data(frame.prefix(cut)), time: now) == nil, "partial frame")
            guard let joined = part(Data(frame.dropFirst(cut)), time: now + 0.01),
                  joined == frame, VoicePCM.peak(joined) == 0.5,
                  let signal = tx.packet(for: request.id, block: joined),
                  case let .voicePCM(grant, seq, pcm) = try wire(signal),
                  case let .consume(ack) = rx.inspect(grant, sequence: seq, block: pcm, now: now) else {
                throw Failure.check("frame assembly / transport admission")
            }
            try check(seq == UInt32(index + 1), "sequence")
            let written = resampler.convert(pcm) { buffer, count in
                guard count > 0, count <= rate / 10 else { return false }
                ring.push(buffer, count: count)
                var left = Array(repeating: Float.zero, count: count)
                var right = left
                ring.render(left: &left, right: &right, frames: count)
                guard left == right else { return false }
                for value in left {
                    guard value.isFinite, abs(value) <= 1 else { return false }
                    if total >= rate / 10 {
                        energy += Double(value * value)
                        if previous <= 0 && value > 0 { crossings += 1 }
                        measured += 1
                    }
                    previous = value
                    total += 1
                }
                return true
            }
            try check(written, "stereo conversion")
            if ack {
                guard case let .voiceAck(key, through) = try wire(.voiceAck(grant, through: seq)),
                      tx.confirm(key, through: through) else { throw Failure.check("receipt") }
                lastAck = through
            }
        }
        // This run uses the live voice cadence (one receipt every four).
        // Only the separate .probe route has a special final receipt at 150.
        try check(lastAck == 148 && total > 0 && measured > 0, "receipt cadence")
        try check(abs(3 * rate - total) <= rate / 50, "sample count")
        let rms = sqrt(energy / Double(measured))
        let hz = Double(crossings * rate) / Double(measured)
        try check(abs(rms - 0.354) <= 0.03 && abs(hz - 1000) <= 4, "tone")
        let metrics = ring.counters
        try check(metrics.consumed == UInt64(total) && metrics.dropped == 0 && metrics.queued == 0, "buffer")
        rx.clear()
        tx.clear()
        ring.close()
        let stale = Data(repeating: 0xff, count: VoicePCM.bytes)
        try check(rx.inspect(token, sequence: 151, block: stale, now: 3) == .discard, "late packet")
        try check(!tx.confirm(permit, through: 150) && tx.packet(for: id, block: stale) == nil, "late receipt")
        var left: [Float] = [1], right: [Float] = [1]
        ring.render(left: &left, right: &right, frames: 1)
        try check(left == [0] && right == [0], "post-stop silence")
        print("PASS rate=\(rate) frames=\(frameCount) lastAck=\(lastAck) samples=\(total) rms=\(rms) hz=\(hz) drops=0 stopped=true")
    }

    private static func probe() throws {
        let request = VoiceRequest(route: .probe)
        var tx = VoiceSender(), rx = VoiceReceiver()
        let control = UUID()
        guard tx.begin(request), rx.ask(request, control: control, current: control),
              let token = rx.allow(request, current: control), tx.accept(request.id, token: token) else {
            throw Failure.check("probe start")
        }
        var lastAck: UInt32 = 0
        let bad = Data(repeating: 0, count: VoicePCM.bytes)
        try check(tx.packet(for: request.id, block: bad) == nil, "live data on probe")
        try check(rx.inspect(token, sequence: 1, block: bad, now: 0) == .invalid, "probe changed")
        for i in 1...VoiceProbe.count {
            guard let outgoing = tx.probePacket(for: request.id),
                  case let .voicePCM(key, seq, block) = try wire(outgoing), i == seq,
                  case let .consume(ack) = rx.inspect(key, sequence: seq, block: block, now: Double(i) / 50) else {
                throw Failure.check("probe payload")
            }
            if ack {
                guard case let .voiceAck(grant, n) = try wire(.voiceAck(key, through: seq)),
                      tx.confirm(grant, through: n) else { throw Failure.check("probe ack") }
                lastAck = seq
            }
        }
        try check(lastAck == 150 && tx.probePacket(for: request.id) == nil, "probe terminal receipt")
        print("PASS probe=150/150 syntheticBytes=96000 finalAck=\(lastAck)")
    }

    static func main() {
        do {
            try probe()
            try oneRun(44_100)
            try oneRun(48_000)
            print("PASS offline only. Hardware, TLS, microphone and Skydive remain unverified.")
        } catch {
            print("FAIL offline check \(error)")
            exit(1)
        }
    }
}
#endif
