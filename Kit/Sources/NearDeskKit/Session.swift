import Foundation
import CoreGraphics

public struct VideoSize: Codable, Equatable {
    public let width: Int
    public let height: Int
    // Missing in 0.5 and older. Preserve the original 30 fps format on decode.
    private let rate: Int?
    public var framesPerSecond: Int { rate ?? 30 }
    var timescale: Int32 { framesPerSecond == 60 ? 60 : 30 }
    // At either frame rate allow at most ~67 ms worth of sent frames
    // to cross Wi-Fi, decode and return an acknowledgement.
    var maximumInFlight: Int { framesPerSecond == 60 ? 4 : 2 }
    public var size: CGSize { CGSize(width: width, height: height) }
    public var isValid: Bool {
        (framesPerSecond == 30 || framesPerSecond == 60)
            && (128...1920).contains(width) && (128...1920).contains(height)
            && width.isMultiple(of: 2) && height.isMultiple(of: 2)
            && width * height <= 1920 * 1200
    }

    public init(width: Int, height: Int, framesPerSecond: Int = 30) {
        self.rate = framesPerSecond == 30 ? nil : framesPerSecond
        self.width = width
        self.height = height
    }

    public init(fitting points: CGSize, framesPerSecond: Int = 30) throws {
        guard points.width.isFinite, points.height.isFinite, points.width >= 128, points.height >= 128 else {
            throw DeskError.codec
        }
        let scale = min(1, 1920 / max(points.width, points.height), 1200 / min(points.width, points.height))
        self.init(width: Int(points.width * scale / 2) * 2, height: Int(points.height * scale / 2) * 2,
                  framesPerSecond: framesPerSecond)
        guard isValid else { throw DeskError.codec }
    }

    public func position(x: Int, y: Int, display: CGRect) -> CGPoint? {
        guard isValid, (0..<width).contains(x), (0..<height).contains(y),
              display.width > 1, display.height > 1, !display.isInfinite else { return nil }
        let dx = (CGFloat(x) * (display.width - 1) / CGFloat(width - 1)).rounded()
        let dy = (CGFloat(y) * (display.height - 1) / CGFloat(height - 1)).rounded()
        return CGPoint(x: display.minX + dx, y: display.minY + dy)
    }
}

public enum PointerCommand: Codable, Equatable {
    case hover(Int, Int), down(Int, Int), drag(Int, Int), up, wheel(Int), rightClick
}

/// A one-use selector, generated anew for each authenticated session. No
/// display identifier, user-chosen name, window title or screenshot is sent.
public struct DisplayOption: Identifiable, Codable, Equatable {
    public let id: UUID
    public let width: Int
    public let height: Int
    public let builtIn: Bool
    public let main: Bool

    public init(width: Int, height: Int, builtIn: Bool, main: Bool) {
        id = UUID()
        self.width = width
        self.height = height
        self.builtIn = builtIn
        self.main = main
    }

    public static func valid(_ list: [DisplayOption]) -> Bool {
        (1...12).contains(list.count) && Set(list.map(\.id)).count == list.count
            && list.filter(\.main).count <= 1
            && list.allSatisfy { (128...65535).contains($0.width) && (128...65535).contains($0.height) }
    }
}

public enum Signal: Codable, Equatable {
    case displayOptions([DisplayOption])
    case selectDisplay(UUID)
    case request
    case declined
    case viewing(VideoSize, demo: Bool, rightClick: Bool? = nil, keyboard: Bool? = nil, voiceVersion: Int? = nil)
    case voiceAsk(UUID, VoiceRequest)
    case voiceAllow(UUID, token: UUID)
    case voicePCM(UUID, sequence: UInt32, bytes: Data)
    case voiceAck(UUID, through: UInt32)
    case voiceEnd(UUID, VoiceEnd)
    case permission(UUID?)
    case pointer(UUID, PointerCommand)
    case keyboard(UUID, KeyboardInput)
    case displayed(UInt32)
    case ping, pong, end
}

public enum LocalPointer: Equatable {
    case hover(CGPoint), down(CGPoint), drag(CGPoint), up(CGPoint), wheel(Int, CGPoint), rightClick(CGPoint)
    case keyboard(KeyboardInput)
}

/// One instance per stream. Remote requests can never grant access.
public final class ControlGate {
    public private(set) var grant: UUID?
    public private(set) var held = false
    private var cursor: CGPoint
    private let format: VideoSize
    private let display: CGRect
    private let emit: (LocalPointer) -> Void

    public init(format: VideoSize, display: CGRect, emit: @escaping (LocalPointer) -> Void) {
        self.format = format
        self.display = display
        self.emit = emit
        cursor = CGPoint(x: display.midX, y: display.midY)
    }

    @discardableResult
    public func enableLocally() -> UUID {
        if let grant { return grant }
        let id = UUID()
        grant = id
        return id
    }

    public func revoke() {
        grant = nil
        if held {
            held = false
            emit(.up(cursor))
        }
    }

    @discardableResult
    public func type(_ input: KeyboardInput, grant id: UUID) -> Bool {
        guard grant == id, !held, input.isValid else { return false }
        emit(.keyboard(input))
        return true
    }

    @discardableResult
    public func apply(_ command: PointerCommand, grant id: UUID) -> Bool {
        guard grant == id else { return false }
        switch command {
        case let .hover(x, y), let .down(x, y), let .drag(x, y):
            guard let point = format.position(x: x, y: y, display: display) else { return false }
            switch command {
            case .hover where !held:
                cursor = point
                emit(.hover(point))
            case .down where !held:
                cursor = point
                held = true
                emit(.down(point))
            case .drag where held:
                cursor = point
                emit(.drag(point))
            default: return false
            }
        case .up:
            guard held else { return false }
            held = false
            emit(.up(cursor))
        case .rightClick:
            guard !held else { return false }
            emit(.rightClick(cursor))
        case .wheel(let dy):
            guard !held, (-360...360).contains(dy), dy != 0 else { return false }
            emit(.wheel(dy, cursor))
        }
        return true
    }
}
