import Foundation
import Network

/// All callbacks and public operations are serialized on the main queue.
/// This class never creates a listener. It owns one authenticated TLS stream.
public final class Peer {
    public var onReady: () -> Void = {}
    public var onPacket: (Packet) -> Void = { _ in }
    public var onClose: (DeskError) -> Void = { _ in }
    private let socket: NWConnection
    private let expiry: Date
    private let accepting: Bool
    private var ready = false
    fileprivate var expectedPhone: Fingerprint?
    /// Available only for a live inbound stream after the pinned TLS handshake.
    public var authenticatedPhone: Fingerprint? {
        accepting && ready && !done ? expectedPhone : nil
    }
    private var done = false
    // A live LAN session already authenticated both keys by the time
    // this is queried. Read the existing owner + peer records, never create
    // an identity, change a trust decision, or enable loopback fixtures.
    private let localKey: Fingerprint
    private let lan: Bool
    private var expectedMac: Fingerprint?
    func isSavedPair(in book: DeviceBook) -> Bool {
        guard ready, !done, lan, book.role == (accepting ? .mac : .phone),
              let pin = accepting ? authenticatedPhone : expectedMac,
              let devices = try? book.list() else { return false }
        return devices.contains { $0.owner == localKey && $0.peer == pin }
    }

    var hasAudioCapacity: Bool { !accepting && ready && !done && pending < 4 }
    var allowsVoiceNegotiation: Bool { lan && ready && !done }
    private var pending = 0
    private var timer: DispatchSourceTimer?
    private var lastHeard = ProcessInfo.processInfo.systemUptime
    private var lastPing = ProcessInfo.processInfo.systemUptime

    init(socket: NWConnection, identity: SessionIdentity, local: LocalAddress) {
        localKey = identity.fingerprint
        lan = LocalAddress.isPrivate(local.ip)
        self.socket = socket
        expiry = identity.expires
        accepting = identity.role == .mac
    }

    public static func connect(_ invitation: Invitation, identity: SessionIdentity) throws -> Peer {
        guard let ip = IPv4Address(invitation.address), LocalAddress.isPrivate(ip),
              let local = LocalAddress.available().first(where: { $0.permits(ip) }) else { throw DeskError.network }
        return try dial(invitation, identity: identity, local: local)
    }

    static func dial(_ invitation: Invitation, identity: SessionIdentity, local: LocalAddress) throws -> Peer {
        guard identity.role == .phone, identity.fingerprint == invitation.phone, invitation.deadline > Date(),
              identity.expires > Date(), let ip = IPv4Address(invitation.address), local.permits(ip),
              let port = NWEndpoint.Port(rawValue: invitation.port), invitation.port > 1023 else {
            throw DeskError.invitation
        }
        let socket = NWConnection(host: .ipv4(ip), port: port, using: identity.parameters(peer: invitation.mac, local: local))
        let peer = Peer(socket: socket, identity: identity, local: local)
        peer.expectedMac = invitation.mac
        return peer
    }

    public func start() {
        guard !done, timer == nil else { return }
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, !done else { return }
            switch state {
            case .ready:
                guard !ready else { return }
                guard expiry > Date() else { stop(.identity); return }
                ready = true
                lastHeard = ProcessInfo.processInfo.systemUptime
                onReady()
                receive(5)
            case .waiting(.tls), .failed(.tls): stop(.identity)
            case .waiting where ready: stop(.transport)
            case .failed: stop(.transport)
            case .cancelled: stop(.closed)
            default: break
            }
        }
        socket.viabilityUpdateHandler = { [weak self] viable in
            guard let self, ready, !viable else { return }
            stop(.transport)
        }
        lastHeard = ProcessInfo.processInfo.systemUptime
        let clock = DispatchSource.makeTimerSource(queue: .main)
        clock.schedule(deadline: .now() + 1, repeating: 1)
        clock.setEventHandler { [weak self] in
            guard let self, !done else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // Certificate validity is enforced during every TLS handshake.
            // A live, authenticated connection only needs the heartbeat.
            guard (ready || expiry > Date()), now - lastHeard < (ready ? 7 : 20) else { stop(.timeout); return }
            if ready && now - lastPing >= 1.5 {
                lastPing = now
                send(.ping)
            }
        }
        timer = clock
        clock.resume()
        socket.start(queue: .main)
    }

    public func stop(_ error: DeskError = .closed) {
        guard !done else { return }
        done = true
        timer?.cancel()
        timer = nil
        socket.cancel()
        let callback = onClose
        onReady = {}
        onPacket = { _ in }
        onClose = { _ in }
        callback(error)
    }

    public func send(_ signal: Signal, then: @escaping () -> Void = {}) {
        transmit(.signal(signal), then: then)
    }

    public func sendVideo(_ frame: VideoFrame) {
        guard accepting else { stop(.protocolViolation); return }
        transmit(.video(frame), then: {})
    }

    private func transmit(_ packet: Packet, then: @escaping () -> Void) {
        guard !done else { return }
        guard ready, pending < 128, let data = try? packet.encoded() else { stop(.protocolViolation); return }
        pending += 1
        socket.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !done else { return }
            pending -= 1
            if error == nil { then() } else { stop(.transport) }
        })
    }

    private func receive(_ count: Int, kind: Packet.Kind? = nil) {
        guard !done else { return }
        socket.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] bytes, _, _, error in
            guard let self, !done else { return }
            guard error == nil, let bytes, bytes.count == count else { stop(.closed); return }
            do {
                if let kind {
                    let packet = try Packet.decode(bytes, kind: kind)
                    lastHeard = ProcessInfo.processInfo.systemUptime
                    switch packet {
                    case .signal(.ping): send(.pong)
                    case .signal(.pong): break
                    case .signal(.end): stop(.closed)
                    default: onPacket(packet)
                    }
                    receive(5)
                } else {
                    let (kind, length) = try Packet.header(bytes)
                    guard !(accepting && kind == .video) else { throw DeskError.protocolViolation }
                    receive(length, kind: kind)
                }
            } catch { stop(.protocolViolation) }
        }
    }

    deinit { timer?.cancel(); socket.cancel() }
}

#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
/// Only created in response to a local action with a complete phone pin.
/// A failed handshake cannot take ownership of the invitation.
public final class PairingWindow {
    public var onInvite: (Invitation) -> Void = { _ in }
    public var onAccept: (Peer) -> Void = { _ in }
    public var onError: (DeskError) -> Void = { _ in }
    private let identity: SessionIdentity
    private let phone: Fingerprint
    private let local: LocalAddress
    private var listener: NWListener?
    private var port: NWEndpoint.Port = .any
    private var candidate: Peer?
    private var expiry: DispatchWorkItem?
    private var finished = false

    public convenience init(identity: SessionIdentity, phone: Fingerprint, on local: LocalAddress, preferredPort: UInt16? = nil) throws {
        guard LocalAddress.available().contains(local), LocalAddress.isPrivate(local.ip) else { throw DeskError.network }
        try self.init(identity: identity, phone: phone, local: local, reuse: preferredPort)
    }

    init(identity: SessionIdentity, phone: Fingerprint, local: LocalAddress, reuse: UInt16? = nil) throws {
        guard identity.role == .mac, phone != identity.fingerprint, identity.expires > Date() else { throw DeskError.identity }
        self.identity = identity
        self.phone = phone
        self.local = local
        if let reuse {
            guard reuse > 1023, let desired = NWEndpoint.Port(rawValue: reuse) else { throw DeskError.invitation }
            port = desired
        }
    }

    public func start() throws {
        guard listener == nil, !finished else { throw DeskError.closed }
        let socket = try NWListener(using: identity.parameters(peer: phone, local: local, port: port))
        listener = socket
        let deadline = Date().addingTimeInterval(120)
        let timeout = DispatchWorkItem { [weak self] in self?.fail(.timeout) }
        expiry = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, !finished else { return }
            switch state {
            case .ready:
                guard let port = listener?.port?.rawValue, port > 1023 else { fail(.network); return }
                onInvite(Invitation(address: local.text, port: port, mac: identity.fingerprint,
                                    phone: phone, deadline: deadline))
            case .failed, .cancelled: fail(.network)
            default: break
            }
        }
        socket.newConnectionHandler = { [weak self] connection in
            guard let self, !finished, candidate == nil, Date() < deadline,
                  case let .hostPort(.ipv4(ip), _) = connection.endpoint, local.permits(ip) else {
                connection.cancel()
                return
            }
            let peer = Peer(socket: connection, identity: identity, local: local)
            peer.expectedPhone = phone
            candidate = peer
            peer.onClose = { [weak self] _ in self?.candidate = nil }
            peer.onReady = { [weak self, weak peer] in
                guard let self, let peer, !finished, Date() < deadline else { peer?.stop(); return }
                candidate = nil
                peer.onReady = {}
                peer.onClose = { _ in }
                let accept = onAccept
                cancel()
                accept(peer)
            }
            peer.start()
        }
        socket.start(queue: .main)
    }

    public func cancel() {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        candidate?.stop()
        candidate = nil
        expiry?.cancel()
        expiry = nil
        onInvite = { _ in }
        onAccept = { _ in }
        onError = { _ in }
    }

    private func fail(_ error: DeskError) {
        let handler = onError
        cancel()
        handler(error)
    }

    deinit { expiry?.cancel(); listener?.cancel(); candidate?.stop() }
}
#endif

#if (targetEnvironment(simulator) || os(macOS)) && DEBUG
extension PairingWindow {
    public static func testHost(identity: SessionIdentity, phone: Fingerprint) throws -> PairingWindow {
        try PairingWindow(identity: identity, phone: phone, local: .loopback)
    }
}

extension Peer {
    public static func testPhone(_ invite: Invitation, identity: SessionIdentity) throws -> Peer {
        try dial(invite, identity: identity, local: .loopback)
    }
}

extension Invitation {
    public static func testInvitation(_ text: String, identity: SessionIdentity) throws -> Invitation {
        try Invitation(text: text, for: identity, now: Date(), testLoopback: true)
    }
}
#endif
