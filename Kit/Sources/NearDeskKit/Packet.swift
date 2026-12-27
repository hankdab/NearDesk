import Foundation

public struct VideoFrame {
    public let sequence: UInt32
    public let sps: Data
    public let pps: Data
    public let bytes: Data
}

public enum Packet {
    case signal(Signal)
    case video(VideoFrame)

    static let limit = 4 * 1024 * 1024
    static let signalLimit = 2048
    enum Kind: UInt8 { case signal = 1, video = 2 }

    /// Five-byte header, type followed by an unsigned big-endian payload length.
    static func header(_ data: Data) throws -> (Kind, Int) {
        guard data.count == 5, let id = data.first, let kind = Kind(rawValue: id) else {
            throw DeskError.protocolViolation
        }
        let length = Int(data.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard length > 0, length <= (kind == .video ? limit : signalLimit) else {
            throw DeskError.protocolViolation
        }
        return (kind, length)
    }

    func encoded() throws -> Data {
        var data = Data(repeating: 0, count: 5)
        switch self {
        case .signal(let message):
            data[0] = Kind.signal.rawValue
            data.append(try JSONEncoder().encode(message))
            guard data.count - 5 <= Self.signalLimit else { throw DeskError.protocolViolation }
        case .video(let frame):
            data[0] = Kind.video.rawValue
            guard (1...4096).contains(frame.sps.count), (1...4096).contains(frame.pps.count),
                  !frame.bytes.isEmpty, frame.bytes.count <= Self.limit else { throw DeskError.codec }
            data.append(integer: frame.sequence)
            data.append(integer: UInt16(frame.sps.count))
            data.append(integer: UInt16(frame.pps.count))
            data.append(frame.sps)
            data.append(frame.pps)
            data.append(frame.bytes)
        }
        guard data.count - 5 <= Self.limit else { throw DeskError.protocolViolation }
        var count = UInt32(data.count - 5).bigEndian
        withUnsafeBytes(of: &count) { data.replaceSubrange(1..<5, with: $0) }
        return data
    }

    static func decode(_ data: Data, kind: Kind) throws -> Packet {
        switch kind {
        case .signal:
            guard data.count <= signalLimit else { throw DeskError.protocolViolation }
            return .signal(try JSONDecoder().decode(Signal.self, from: data))
        case .video:
            guard data.count > 8, data.count <= limit else { throw DeskError.protocolViolation }
            let seq = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let a = data.dropFirst(4).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
            let b = data.dropFirst(6).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
            guard (1...4096).contains(a), (1...4096).contains(b), 8 + a + b < data.count else {
                throw DeskError.protocolViolation
            }
            let frame = VideoFrame(sequence: seq, sps: Data(data.dropFirst(8).prefix(a)),
                pps: Data(data.dropFirst(8+a).prefix(b)), bytes: Data(data.dropFirst(8+a+b)))
            return .video(frame)
        }
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(integer: T) {
        var value = integer.bigEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
