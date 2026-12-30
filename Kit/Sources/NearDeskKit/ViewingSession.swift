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

    // Voice is optional and independent of control. Neither the discovery
    // request nor the direct-control preference authorizes a microphone.
    private var voiceBook: DeviceBook?
    private var voice = VoiceReceiver()
    private let voiceDeadline = VoiceDeadline()
    public var onVoiceRequest: (VoiceRequest) -> Void = { _ in }
    public var onVoiceBlock: (VoiceRequest, Data) -> Bool = { _, _ in false }
    public var onVoiceEnd: (VoiceEnd) -> Void = { _ in }

    private func receiveVoiceRequest(_ request: VoiceRequest, control: UUID) {
        guard let voiceBook, firstPicture, control == gate?.grant,
              voice.request == nil, peer.isSavedPair(in: voiceBook),
              voice.ask(request, control: control, current: gate?.grant) else {
            if request.id != voice.request?.id { peer.send(.voiceEnd(request.id, .declined)) }
            return
        }
        voiceDeadline.start { [weak self] in self?.endVoice(.timeout) }
        onVoiceRequest(request)
    }

    /// Host policy checks the live desktop, saved peer, control and selected sink.
    @discardableResult
    public func allowVoice(_ request: VoiceRequest) -> Bool {
        guard state == .viewing, firstPicture, hasControl, let voiceBook,
              voice.request == request, voice.grant == nil, peer.isSavedPair(in: voiceBook) else { return false }
        guard voiceDeadline.valid else { endVoice(.timeout); return false }
        guard let token = voice.allow(request, current: gate?.grant) else { return false }
        voiceDeadline.refresh(starting: true, probe: request.route == .probe)
        peer.send(.voiceAllow(request.id, token: token))
        return voice.grant == token
    }

    private func receiveVoiceBlock(_ id: UUID, _ sequence: UInt32, _ data: Data) {
        guard hasControl, firstPicture, let request = voice.request else { return }
        guard voiceDeadline.valid else { endVoice(.timeout); return }
        switch voice.inspect(id, sequence: sequence, block: data, now: ProcessInfo.processInfo.systemUptime) {
        case .discard: return
        case .invalid: endVoice(.invalid)
        case let .consume(acknowledge):
            guard onVoiceBlock(request, data) else { endVoice(.unavailable); return }
            guard voice.grant == id else { return }
            voiceDeadline.refresh()
            if acknowledge { peer.send(.voiceAck(id, through: sequence)) }
            if request.route == .probe, sequence == VoiceProbe.count {
                finishVoice(.stopped, notify: false)
            }
        }
    }

    public func endVoice(_ reason: VoiceEnd = .stopped) {
        finishVoice(reason, notify: true)
    }

    private func finishVoice(_ reason: VoiceEnd, notify: Bool) {
        guard let request = voice.request else { return }
        voice.clear()
        voiceDeadline.cancel()
        onVoiceEnd(reason)
        if notify && state == .viewing { peer.send(.voiceEnd(request.id, reason)) }
    }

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
        case .signal(.voiceAsk(let control, let request)) where state == .viewing:
            receiveVoiceRequest(request, control: control)
        case .signal(.voicePCM(let token, let sequence, let data)) where state == .viewing:
            receiveVoiceBlock(token, sequence, data)
        case .signal(.voiceEnd(let id, let reason)) where state == .viewing:
            if voice.request?.id == id { finishVoice(reason, notify: false) }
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

    public func approve(format: VideoSize, display: CGRect, demo: Bool, voiceBook: DeviceBook? = nil,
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
        if !demo, peer.allowsVoiceNegotiation, peer.authenticatedPhone != nil {
            self.voiceBook = voiceBook
        }
        peer.send(.viewing(format, demo: demo, rightClick: true, keyboard: true,
                           voiceVersion: self.voiceBook == nil ? nil : VoicePCM.version))
    }

    public func offer(_ image: CVPixelBuffer) {
        guard state == .viewing else { return }
        offeredFrames &+= 1
        sender?.offer(image)
    }

    public func setControl(_ enabled: Bool) {
        guard state == .viewing, firstPicture, let gate, enabled != hasControl else { return }
        if enabled { gate.enableLocally() }
        else {
            gate.revoke()
            endVoice()
        }
        peer.send(.permission(gate.grant))
    }

    public func stop(_ reason: DeskError = .closed) {
        guard state != .ended else { return }
        state = .ended
        finishVoice(.stopped, notify: false)
        voiceBook = nil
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

/// Keep only the latest absolute motion while two pointer writes are in flight.
/// Discrete actions are barriers. An up must follow the final drag, never precede it.
/// The buffer belongs to one control grant and is discarded on revoke or teardown.
struct PointerOutbox {
    private var latest: PointerCommand?
    private(set) var inFlight = 0

    mutating func submit(_ command: PointerCommand) -> [PointerCommand] {
        switch command {
        case .hover, .drag:
            if inFlight >= 2 { latest = command; return [] }
        default: break
        }
        let result = [latest, command].compactMap { $0 }
        latest = nil
        inFlight += result.count
        return result
    }

    mutating func sent() -> PointerCommand? {
        guard inFlight > 0 else { return nil }
        inFlight -= 1
        guard inFlight < 2 else { return nil }
        return flush()
    }

    mutating func flush() -> PointerCommand? {
        guard let command = latest else { return nil }
        latest = nil
        inFlight += 1
        return command
    }
}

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
    private var pointer = PointerOutbox()
    private var done = false
    private var decoding = 0
    private var maximumInFlight = 2
    private var firstPicture = false
    private var startup: DispatchWorkItem?

    public private(set) var supportsVoice = false
    private var voice = VoiceSender()
    private let voiceDeadline = VoiceDeadline()
    public var onVoiceAllowed: (VoiceRequest) -> Void = { _ in }
    private var probeTimer: Timer?
    public var onVoiceConfirmed: (VoiceRequest) -> Void = { _ in }
    public var onProbeComplete: () -> Void = {}
    public var onVoiceEnd: (VoiceEnd) -> Void = { _ in }

    private func startProbe(_ request: VoiceRequest) {
        guard request.route == .probe, voice.request == request, let token = voice.grant, probeTimer == nil else { return }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] tick in
            guard let self, self.probeTimer === tick, !self.done, self.grant != nil,
                  self.voice.request == request, self.voice.grant == token else { tick.invalidate(); return }
            guard self.voiceDeadline.valid else { self.endVoice(.timeout); return }
            guard self.peer.hasAudioCapacity, let packet = self.voice.probePacket(for: request.id) else { return }
            self.peer.send(packet)
        }
        probeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func canAskForVoice(in book: DeviceBook) -> Bool {
        !done && supportsVoice && firstPicture && grant != nil && peer.isSavedPair(in: book)
    }

    @discardableResult
    public func beginVoice(_ request: VoiceRequest, in book: DeviceBook) -> Bool {
        guard let grant, canAskForVoice(in: book), voice.begin(request) else { return false }
        voiceDeadline.start { [weak self] in self?.endVoice(.timeout) }
        peer.send(.voiceAsk(grant, request))
        return voice.request == request
    }

    /// A callback belonging to an old tap must not send on a later grant.
    public func sendVoice(_ block: Data, for request: VoiceRequest) {
        guard request.route.usesMicrophone, !done, grant != nil, firstPicture, voice.request == request, voice.grant != nil else { return }
        guard voiceDeadline.valid else { endVoice(.timeout); return }
        guard peer.hasAudioCapacity, let packet = voice.packet(for: request.id, block: block) else { return }
        peer.send(packet)
    }

    public func endVoice(_ reason: VoiceEnd = .stopped) {
        finishVoice(reason, notify: true)
    }

    private func finishVoice(_ reason: VoiceEnd, notify: Bool) {
        guard let request = voice.request else { return }
        probeTimer?.invalidate()
        probeTimer = nil
        voice.clear()
        voiceDeadline.cancel()
        onVoiceEnd(reason)
        if notify && !done { peer.send(.voiceEnd(request.id, reason)) }
    }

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
            if let motion = pointer.flush() { writePointer(motion, lease: lease) }
            peer.send(.keyboard(lease, input))
        }
    }

    public func send(_ input: PointerCommand) {
        guard !done, let grant, firstPicture else { return }
        // Older hosts reject unknown commands. Keep their stream usable.
        guard input != .rightClick || supportsRightClick else { return }
        for command in pointer.submit(input) { writePointer(command, lease: grant) }
    }

    private func writePointer(_ input: PointerCommand, lease: UUID) {
        guard !done, grant == lease else { return }
        peer.send(.pointer(lease, input)) { [weak self] in
            guard let self, !done, grant == lease, let motion = pointer.sent() else { return }
            writePointer(motion, lease: lease)
        }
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
        case .signal(.viewing(let format, let demo, let rightClick, let keyboard, let voiceVersion)) where decoder == nil && choices.isEmpty:
            guard let new = try? ScreenDecoder(format) else { stop(.codec); return }
            maximumInFlight = format.maximumInFlight
            decoder = new
            supportsRightClick = rightClick == true
            supportsKeyboard = keyboard == true
            supportsVoice = !demo && peer.allowsVoiceNegotiation && voiceVersion == VoicePCM.version
            onStart(format, demo)
        case .signal(.permission(let token)) where firstPicture:
            if token != grant {
                pointer = PointerOutbox()
                finishVoice(.stopped, notify: false)
            }
            grant = token
            onControl(token != nil)
        case .signal(.voiceAllow(let id, let token)) where supportsVoice:
            guard grant != nil, let request = voice.request, request.id == id else { return }
            guard voiceDeadline.valid else { endVoice(.timeout); return }
            guard voice.accept(id, token: token) else { return }
            voiceDeadline.refresh(starting: true, probe: request.route == .probe)
            onVoiceAllowed(request)
            if request.route == .probe { startProbe(request) }
        case .signal(.voiceAck(let token, let sequence)) where supportsVoice:
            guard grant != nil, let request = voice.request, voice.grant == token else { return }
            guard voiceDeadline.valid else { endVoice(.timeout); return }
            guard voice.confirm(token, through: sequence) else { return }
            voiceDeadline.refresh()
            if request.route == .probe {
                // Never accept a remote 'stopped' message as proof of success.
                guard sequence == VoiceProbe.count else { return }
                finishVoice(.stopped, notify: false)
                onProbeComplete()
            } else if sequence == 1 { onVoiceConfirmed(request) }
        case .signal(.voiceEnd(let id, let reason)) where supportsVoice:
            if voice.request?.id == id { finishVoice(reason, notify: false) }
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
        finishVoice(.stopped, notify: false)
        choices = []
        onDisplays = { _ in }
        startup?.cancel()
        grant = nil
        pointer = PointerOutbox()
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

    deinit { probeTimer?.invalidate(); startup?.cancel(); peer.stop() }
}
