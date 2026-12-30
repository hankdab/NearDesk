import Foundation

/// Voice v2 sends one 20 ms block per message. The pin, the control grant and the
/// short-lived audio grant have separate purposes. Nothing here is persisted.
public enum VoiceRoute: String, Codable {
    case probe, meter, blackHole2ch

    public var usesMicrophone: Bool { self != .probe }
}

public enum VoiceEnd: String, Codable {
    case stopped, declined, unavailable, timeout, invalid, interrupted
}

public struct VoiceRequest: Codable, Equatable, Identifiable {
    public let id: UUID
    public let route: VoiceRoute

    public init(route: VoiceRoute) {
        id = UUID()
        self.route = route
    }
}

public enum VoicePCM {
    public static let version = 2
    public static let rate = 16_000
    public static let samples = rate / 50
    public static let bytes = samples * 2

    /// Signed little-endian PCM, mono. Avoid alignment assumptions about Data.
    public static func peak(_ block: Data) -> Float? {
        guard block.count == bytes else { return nil }
        return block.withUnsafeBytes { raw in
            var high = 0
            for offset in stride(from: 0, to: bytes, by: 2) {
                let sample = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                high = max(high, abs(Int(Int16(littleEndian: sample))))
            }
            return Float(high) / 32768
        }
    }
}

/// A 3 s transport fixture. These bytes are never routed to an audio device.
/// The receiver computes the exact same data independently from the sequence.
public enum VoiceProbe {
    public static let count: UInt32 = 150

    static func block(_ sequence: UInt32) -> Data? {
        guard (1...count).contains(sequence) else { return nil }
        var data = Data(capacity: VoicePCM.bytes)
        for sample in 0..<VoicePCM.samples {
            let value = (Int(sequence) * 257 + sample * 37) % 8192 - 4096
            data.append(UInt8(truncatingIfNeeded: value))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        return data
    }
}

/// Bind one phone-selected route to the current control grant. Clearing
/// the route makes late audio inert, even if the peer reconnects.
struct VoiceReceiver {
    enum Verdict: Equatable { case discard, invalid, consume(acknowledge: Bool) }
    private(set) var request: VoiceRequest?
    private(set) var grant: UUID?
    private var controlID: UUID?
    private var received: UInt32 = 0
    private var credit: Double = 0
    private var previous: TimeInterval = 0

    mutating func ask(_ value: VoiceRequest, control: UUID, current: UUID?) -> Bool {
        guard current == control, request == nil else { return false }
        controlID = control
        request = value
        return true
    }

    mutating func allow(_ value: VoiceRequest, current: UUID?) -> UUID? {
        guard let current, current == controlID, request == value, grant == nil else { return nil }
        let token = UUID()
        grant = token
        return token
    }

    mutating func inspect(_ token: UUID, sequence: UInt32, block: Data, now: TimeInterval) -> Verdict {
        guard token == grant else { return .discard }
        guard block.count == VoicePCM.bytes, received < UInt32.max, sequence == received + 1 else { return .invalid }
        let probe = request?.route == .probe
        if probe, VoiceProbe.block(sequence) != block { return .invalid }
        // Allow small scheduling bursts, never an unbounded flood.
        credit = min(16, credit + max(0, now - previous) * 55)
        if received == 0 { credit = 16 }
        previous = now
        guard credit >= 1 else { return .invalid }
        credit -= 1
        received = sequence
        return .consume(acknowledge: sequence == 1 || sequence.isMultiple(of: 4)
                        || (probe && sequence == VoiceProbe.count))
    }

    mutating func clear() { self = VoiceReceiver() }
}

/// Count only frames actually admitted for transmission. Congestion drops
/// fresh microphone data instead of building a queue ahead of pointer events.
struct VoiceSender {
    private(set) var request: VoiceRequest?
    private(set) var grant: UUID?
    private var sent: UInt32 = 0
    private var acknowledged: UInt32 = 0

    mutating func begin(_ value: VoiceRequest) -> Bool {
        guard request == nil else { return false }
        request = value
        return true
    }

    mutating func accept(_ id: UUID, token: UUID) -> Bool {
        guard id == request?.id, grant == nil else { return false }
        grant = token
        return true
    }

    mutating func packet(for id: UUID, block: Data) -> Signal? {
        guard request?.route.usesMicrophone == true else { return nil }
        return enqueue(id, block: block)
    }

    mutating func probePacket(for id: UUID) -> Signal? {
        guard request?.route == .probe, sent < VoiceProbe.count,
              let block = VoiceProbe.block(sent + 1) else { return nil }
        return enqueue(id, block: block)
    }

    private mutating func enqueue(_ id: UUID, block: Data) -> Signal? {
        guard id == request?.id, let grant, block.count == VoicePCM.bytes,
              sent < UInt32.max, sent - acknowledged < 12 else { return nil }
        sent += 1
        return .voicePCM(grant, sequence: sent, bytes: block)
    }

    mutating func confirm(_ token: UUID, through sequence: UInt32) -> Bool {
        guard token == grant, sequence > acknowledged, sequence <= sent else { return false }
        acknowledged = sequence
        return true
    }

    mutating func clear() { self = VoiceSender() }
}

/// Deliberately separate from the desktop's heartbeat. A stalled audio path
/// must not leave the phone recording merely because video is still arriving.
final class VoiceDeadline {
    private var timer: Timer?
    private var expiry = TimeInterval.zero
    private var hardStop = TimeInterval.infinity
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    // Timers may be delayed by a busy run loop. Each incoming approval,
    // acknowledgment or frame must also check the monotonic deadline.
    var valid: Bool { timer != nil && now() < expiry }

    func start(onTimeout: @escaping () -> Void) {
        cancel()
        expiry = now() + 30
        let clock = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else { timer.invalidate(); return }
            if !valid {
                cancel()
                onTimeout()
            }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    func refresh(starting: Bool = false, probe: Bool = false) {
        guard valid else { return }
        if starting && probe { hardStop = min(hardStop, now() + 10) }
        expiry = min(hardStop, now() + (starting ? 5 : 2))
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        hardStop = .infinity
    }

    deinit { timer?.invalidate() }
}
