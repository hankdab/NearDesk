#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
import Foundation
import Network
import Security
import CryptoKit

enum Fault: Error { case identity, packet, video }
struct Credentials {
    let local: sec_identity_t
    let root: SecCertificate
    let peer: Data
    var fingerprint: String { SHA256.hash(data: peer).map { String(format: "%02X", $0) }.joined() }
    init(_ folder: URL) throws {
        func read(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
        var items: CFArray?
        guard #available(iOS 18, macOS 15, *) else { throw Fault.identity }
        let opts = [kSecImportExportPassphrase: "lab-only" as CFString, kSecImportToMemoryOnly: kCFBooleanTrue!] as CFDictionary
        guard SecPKCS12Import(try read("local.p12") as CFData, opts, &items) == errSecSuccess,
              let first = (items as? [[String:Any]])?.first,
              let raw = first[kSecImportItemIdentity as String],
              let id = sec_identity_create(raw as! SecIdentity),
              let ca = SecCertificateCreateWithData(nil, try read("root.der") as CFData) else { throw Fault.identity }
        local = id
        root = ca
        peer = try read("peer.der")
    }
    func parameters(server: Bool, paired: Bool = true) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_local_identity(options, local)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        if !server { sec_protocol_options_set_tls_server_name(options, "localhost") }
        sec_protocol_options_set_verify_block(options, { _, object, complete in
            let trust = sec_trust_copy_ref(object).takeRetainedValue()
            let policy = SecPolicyCreateSSL(!server, server ? nil : "localhost" as CFString)
            let verified = SecTrustSetPolicies(trust, policy) == errSecSuccess &&
                SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess &&
                SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess &&
                SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess &&
                SecTrustEvaluateWithError(trust, nil)
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
            let pinned = leaf.map { SecCertificateCopyData($0) as Data == peer } ?? false
            if !verified || !pinned || !paired { print("DENY trust=\(verified) pin=\(pinned) paired=\(paired)") }
            complete(verified && pinned && paired)
        }, .global())
        let p = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        p.requiredInterfaceType = .loopback
        if server { p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        return p
    }
}

enum Message: Codable {
    case request, rejected, view, control, blocked, released
    case down(Int,Int,Bool), move(Int,Int), up
    case hover(Int,Int), wheel(Int), rightClick
    case position(Int,Int,Int)
    case video(Int,Data,Data,Data)
}

// All state callbacks run on the main queue. Bound packets before allocating payloads.
final class Link {
    let socket: NWConnection
    var received: (Message) -> Void = { _ in }
    var closed: () -> Void = {}
    private var done = false
    init(_ socket: NWConnection) { self.socket = socket }
    convenience init(_ credentials: Credentials, _ port: UInt16) {
        self.init(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                               using: credentials.parameters(server: false)))
    }
    func start() {
        socket.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.read(4, header: true)
            case .failed, .cancelled, .waiting: self?.stop()
            default: break
            }
        }
        socket.start(queue: .main)
    }
    func stop() {
        guard !done else { return }
        done = true
        socket.cancel()
        closed()
        closed = {}
        received = { _ in }
    }
    func send(_ message: Message, then: @escaping () -> Void = {}) {
        guard !done, let body = try? JSONEncoder().encode(message), body.count <= 524288 else { stop(); return }
        var size = UInt32(body.count).bigEndian
        let packet = withUnsafeBytes(of: &size) { Data($0) } + body
        socket.send(content: packet, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.stop() } else { then() }
        })
    }
    private func read(_ count: Int, header: Bool) {
        socket.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
            guard let self, !done else { return }
            guard error == nil, let data, data.count == count else { stop(); return }
            if header {
                let n = data.reduce(0) { $0 * 256 + Int($1) }
                guard (1...524288).contains(n) else { stop(); return }
                read(n, header: false)
            } else {
                guard let msg = try? JSONDecoder().decode(Message.self, from: data) else { stop(); return }
                received(msg)
                if !done { read(4, header: true) }
            }
        }
    }
}
#endif
