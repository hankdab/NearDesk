import Foundation
import CoreVideo

#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
/// The host owns the actual permission transition. Incoming messages never
/// trigger a system picker, a permission prompt or a grant.
public final class HostingSession {
    private enum State { case connecting, pending, choosing, viewing, declining, ended }
    private let peer: Peer
    private var state = State.connecting
    private var available = Set<UUID>()
    private var selected: ((UUID) -> Void)?
    private var sender: FrameSender?
    private var gate: ControlGate?
    private var firstPicture = false
    private var startup: DispatchWorkItem?
    public var onRequest: () -> Void = {}
    public var onFirstPicture: () -> Void = {}
    public var onClose: (DeskError) -> Void = { _ in }
    public var hasControl: Bool { gate?.grant != nil }
    public private(set) var decodedFrames: UInt32 = 0
    public private(set) var offeredFrames: UInt32 = 0
    public private(set) var transmittedFrames: UInt32 = 0

    public init(accepted peer: Peer) {
        self.peer = peer
        peer.onClose = { [weak self] error in self?.stop(error) }
        peer.onPacket = { [weak self] packet in self?.receive(packet) }
        setDeadline(12)
    }

    private func setDeadline(_ seconds: Double) {
        startup?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.stop(.timeout) }
        startup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func receive(_ packet: Packet) {
        switch packet {
        case .signal(.request) where state == .connecting:
            state = .pending
            setDeadline(90)
            onRequest()
        case .signal(.selectDisplay(let id)) where state == .choosing:
            guard available.contains(id), let selected else { stop(.protocolViolation); return }
            self.selected = nil
            available = []
            state = .pending
            setDeadline(15)
            selected(id)
        case .signal(.displayed(let sequence)) where state == .viewing:
            do { try sender?.acknowledge(sequence) } catch { stop(.protocolViolation); return }
            decodedFrames &+= 1
            if !firstPicture {
                firstPicture = true
                startup?.cancel()
                onFirstPicture()
            }
        case .signal(.keyboard(let token, let input)) where state == .viewing:
            guard firstPicture, let gate, gate.grant == token, !gate.held else { return }
            guard gate.type(input, grant: token) else { stop(.protocolViolation); return }
        case .signal(.pointer(let token, let command)) where state == .viewing:
            // A late event from a revoked grant must be harmless. For invalid
            // input in the active grant close the stream and release any drag.
            guard let gate, gate.grant == token else { return }
            if !gate.apply(command, grant: token) { stop(.protocolViolation) }
        default: stop(.protocolViolation)
        }
    }

    /// Called only after the host authorizes this phone. An invitation is
    /// single-use and a stale or fabricated token closes the session.
    public func presentDisplays(_ list: [DisplayOption], selected: @escaping (UUID) -> Void) throws {
        guard state == .pending, DisplayOption.valid(list) else { throw DeskError.protocolViolation }
        state = .choosing
        available = Set(list.map(\.id))
        self.selected = selected
        startup?.cancel()
        peer.send(.displayOptions(list))
    }

    public func decline() {
        guard state == .pending else { stop(); return }
        state = .declining
        setDeadline(2)
        peer.send(.declined) { [weak self] in self?.stop() }
    }

    public func approve(format: VideoSize, display: CGRect, demo: Bool,
                        emit: @escaping (LocalPointer) -> Void) throws {
        guard state == .pending, format.isValid, display.width > 1, display.height > 1 else {
            throw DeskError.protocolViolation
        }
        let output = try FrameSender(format)
        output.onFrame = { [weak self] frame in
            guard let self else { return }
            transmittedFrames &+= 1
            peer.sendVideo(frame)
        }
        output.onFailure = { [weak self] in self?.stop(.codec) }
        gate = ControlGate(format: format, display: display, emit: emit)
        sender = output
        state = .viewing
        setDeadline(15)
        peer.send(.viewing(format, demo: demo, rightClick: true, keyboard: true))
    }

    public func offer(_ image: CVPixelBuffer) {
        guard state == .viewing else { return }
        offeredFrames &+= 1
        sender?.offer(image)
    }

    public func setControl(_ enabled: Bool) {
        guard state == .viewing, firstPicture, let gate, enabled != hasControl else { return }
        if enabled { gate.enableLocally() } else { gate.revoke() }
        peer.send(.permission(gate.grant))
    }

    public func stop(_ reason: DeskError = .closed) {
        guard state != .ended else { return }
        state = .ended
        selected = nil
        available = []
        startup?.cancel()
        gate?.revoke()
        gate = nil
        sender?.stop()
        sender = nil
        peer.onClose = { _ in }
        peer.stop(reason)
        let callback = onClose
        onClose = { _ in }
        onRequest = {}
        onFirstPicture = {}
        callback(reason)
    }

    deinit { startup?.cancel(); gate?.revoke(); sender?.stop(); peer.stop() }
}
#endif

public final class ViewingSession {
    public var onWaiting: () -> Void = {}
    public var onDisplays: ([DisplayOption]) -> Void = { _ in }
    private var choices = Set<UUID>()
    private var menuReceived = false
    public var onDecline: () -> Void = {}
    public private(set) var supportsRightClick = false
    public private(set) var supportsKeyboard = false
    public var onStart: (VideoSize, Bool) -> Void = { _, _ in }
    public var onPicture: (CVPixelBuffer) -> Void = { _ in }
    public var onControl: (Bool) -> Void = { _ in }
    public var onClose: (DeskError) -> Void = { _ in }
    private let peer: Peer
    private let queue = DispatchQueue(label: "NearDesk.Decode", qos: .default)
    private var decoder: ScreenDecoder?
    private var grant: UUID?
    private var done = false
    private var decoding = 0
    private var maximumInFlight = 2
    private var firstPicture = false
    private var startup: DispatchWorkItem?

    public init(peer: Peer) { self.peer = peer }
    public func start() {
        guard !done, startup == nil else { return }
        let timeout = DispatchWorkItem { [weak self] in self?.stop(.timeout) }
        startup = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
        peer.onReady = { [weak self] in
            self?.onWaiting()
            self?.peer.send(.request)
        }
        peer.onPacket = { [weak self] packet in self?.receive(packet) }
        peer.onClose = { [weak self] reason in self?.stop(reason) }
        peer.start()
    }

    @discardableResult
    public func selectDisplay(_ id: UUID) -> Bool {
        guard !done, decoder == nil, choices.contains(id) else { return false }
        choices = []
        let timeout = DispatchWorkItem { [weak self] in self?.stop(.timeout) }
        startup = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
        peer.send(.selectDisplay(id))
        return true
    }

    /// Bind an input view to the exact permission that created it. Delayed
    /// IME callbacks from an old view must not type into a later grant.
    public func keyboardSender() -> ((KeyboardInput) -> Void)? {
        guard !done, supportsKeyboard, firstPicture, let lease = grant else { return nil }
        return { [weak self] input in
            guard let self, !done, grant == lease, input.isValid else { return }
            peer.send(.keyboard(lease, input))
        }
    }

    public func send(_ input: PointerCommand) {
        guard !done, let grant, firstPicture else { return }
        // Older hosts reject unknown commands. Keep their stream usable.
        guard input != .rightClick || supportsRightClick else { return }
        peer.send(.pointer(grant, input))
    }

    private func receive(_ packet: Packet) {
        guard !done else { return }
        switch packet {
        case .signal(.declined) where decoder == nil:
            onDecline()
            stop()
        case .signal(.displayOptions(let list)) where decoder == nil && !menuReceived:
            guard DisplayOption.valid(list) else { stop(.protocolViolation); return }
            menuReceived = true
            choices = Set(list.map(\.id))
            startup?.cancel()
            onDisplays(list)
        case .signal(.viewing(let format, let demo, let rightClick, let keyboard)) where decoder == nil && choices.isEmpty:
            guard let new = try? ScreenDecoder(format) else { stop(.codec); return }
            maximumInFlight = format.maximumInFlight
            decoder = new
            supportsRightClick = rightClick == true
            supportsKeyboard = keyboard == true
            onStart(format, demo)
        case .signal(.permission(let token)) where firstPicture:
            grant = token
            onControl(token != nil)
        case .video(let frame):
            guard let decoder, decoding < maximumInFlight else { stop(.protocolViolation); return }
            decoding += 1
            queue.async(flags: .enforceQoS) { [weak self] in
                let image = try? decoder.decode(frame)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !done else { return }
                    decoding -= 1
                    guard let image else { stop(.codec); return }
                    startup?.cancel()
                    firstPicture = true
                    onPicture(image)
                    peer.send(.displayed(frame.sequence))
                }
            }
        default: stop(.protocolViolation)
        }
    }

    public func stop(_ reason: DeskError = .closed) {
        guard !done else { return }
        done = true
        choices = []
        onDisplays = { _ in }
        startup?.cancel()
        grant = nil
        if let current = decoder {
            queue.async(qos: .utility, flags: .enforceQoS) { withExtendedLifetime(current) {} }
        }
        decoder = nil
        peer.onClose = { _ in }
        peer.stop(reason)
        let callback = onClose
        onClose = { _ in }
        onPicture = { _ in }
        onControl = { _ in }
        callback(reason)
    }

    deinit { startup?.cancel(); peer.stop() }
}
