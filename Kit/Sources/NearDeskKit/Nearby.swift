import Foundation
import Network
import Darwin
import dnssd

/// DNS-SD records are untrusted hints. No TXT record grants trust, permits
/// input, or substitutes for a certificate or a local sharing decision.
public struct Nearby: Identifiable, Equatable {
    public enum Kind: String { case available = "m", request = "p", ready = "r" }
    public let kind: Kind
    public let id: UUID
    public let address: String
    public let pin: Fingerprint
    public let ticket: UUID?
    public let deadline: Date?
    let port: UInt16?
    // An opt-in transport capability only. This does not identify the caller.
    public private(set) var requestsLeaf = false

    public var title: String { "Mac · " + String(pin.value.prefix(6)) }
    /// A discovery record is a hint, never an authorization. Prioritize saved
    /// peers before the UI limit and collapse duplicate announcements by full pin.
    public static func availableMacs(_ items: [Nearby], saved: Set<Fingerprint>) -> [Nearby] {
        let offers = items.filter { $0.kind == .available }.sorted {
            let a = saved.contains($0.pin), b = saved.contains($1.pin)
            if a != b { return a }
            if $0.pin != $1.pin { return $0.pin.value < $1.pin.value }
            return $0.id.uuidString < $1.id.uuidString
        }
        var seen = Set<Fingerprint>()
        var result = [Nearby]()
        for offer in offers where seen.insert(offer.pin).inserted {
            result.append(offer)
            if result.count == 32 { break }
        }
        return result
    }

    public var expired: Bool { deadline.map { $0 <= Date() } ?? false }

    public static func mac(on local: LocalAddress, identity: SessionIdentity) throws -> Nearby {
        guard identity.role == .mac, identity.expires > Date(), LocalAddress.isPrivate(local.ip) else {
            throw DeskError.identity
        }
        return Nearby(kind: .available, id: UUID(), address: local.text, pin: identity.fingerprint,
                      ticket: nil, deadline: nil, port: nil)
    }

    public func request(from phone: SessionIdentity, on local: LocalAddress) throws -> Nearby {
        guard kind == .available, phone.role == .phone, phone.expires > Date(), phone.fingerprint != pin,
              let ip = IPv4Address(address), local.permits(ip) else { throw DeskError.network }
        return Nearby(kind: .request, id: id, address: local.text, pin: phone.fingerprint, ticket: UUID(),
                      deadline: Date().addingTimeInterval(90), port: nil)
    }

    public func matches(_ request: Nearby) -> Bool {
        kind == .available && request.kind == .request && id == request.id &&
            request.pin != pin && !request.expired && request.ticket != nil
    }

    public func ready(for request: Nearby, invitation: Invitation) throws -> Nearby {
        guard matches(request), let requestExpiry = request.deadline,
              invitation.phone == request.pin, invitation.mac == pin,
              address == invitation.address, invitation.deadline > Date(), invitation.port > 1023 else {
            throw DeskError.invitation
        }
        return Nearby(kind: .ready, id: id, address: address, pin: pin, ticket: request.ticket,
                      deadline: min(requestExpiry, invitation.deadline), port: invitation.port)
    }

    public func invitation(response: Nearby, to request: Nearby, phone: SessionIdentity) throws -> Invitation {
        guard matches(request), phone.role == .phone, phone.fingerprint == request.pin,
              phone.expires > Date(), response.kind == .ready, response.id == id,
              response.ticket == request.ticket, response.address == address, response.pin == pin,
              let until = response.deadline, until > Date(), let port = response.port, port > 1023 else {
            throw DeskError.invitation
        }
        return Invitation(address: address, port: port, mac: pin, phone: phone.fingerprint, deadline: until)
    }

    var fields: [String: String] {
        var record = ["v":"1", "kind":kind.rawValue, "id":id.uuidString, "addr":address, "pk":pin.value]
        if requestsLeaf { record["x"] = "leaf1" }
        if let ticket { record["ticket"] = ticket.uuidString }
        if let deadline { record["until"] = String(Int(deadline.timeIntervalSince1970)) }
        if let port { record["port"] = String(port) }
        return record
    }

    static func parse(_ fields: [String:String], on locals: [LocalAddress], now: Date = Date()) -> Nearby? {
        guard fields["v"] == "1", let kind = fields["kind"].flatMap(Kind.init(rawValue:)),
              let id = fields["id"].flatMap(UUID.init(uuidString:)),
              let address = fields["addr"], let ip = IPv4Address(address), LocalAddress.isPrivate(ip),
              ip.rawValue.map(String.init).joined(separator: ".") == address,
              locals.contains(where: { $0.permits(ip) }),
              let pin = fields["pk"].flatMap(Fingerprint.init) else { return nil }
        let ticket = fields["ticket"].flatMap(UUID.init(uuidString:))
        let until = fields["until"].flatMap(Int.init).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let port = fields["port"].flatMap(UInt16.init)
        switch kind {
        case .available:
            guard fields.count == 5 else { return nil }
        case .request, .ready:
            guard ticket != nil, let until, until > now, until.timeIntervalSince(now) <= 120 else { return nil }
            if kind == .request {
                guard port == nil, fields.count == 7 ||
                    (fields.count == 8 && fields["x"] == "leaf1") else { return nil }
            } else {
                guard fields.count == 8, let port, port > 1023 else { return nil }
            }
        }
        var message = Nearby(kind: kind, id: id, address: address, pin: pin, ticket: ticket, deadline: until, port: port)
        message.requestsLeaf = kind == .request && fields["x"] == "leaf1"
        return message
    }

    // The platform TLS client needs an explicit anchor *before* connecting.
    // Only a public, IP-bound leaf is shared. No keys, secrets or new listener.
    func announcement(leaf: SessionIdentity?) throws -> Data {
        guard let leaf else { return NWTXTRecord(fields).data }
        guard kind == .ready, !expired, leaf.role == .mac, leaf.fingerprint == pin,
              leaf.boundAddress == address, leaf.expires > Date() else { throw DeskError.identity }
        let base64 = Array(leaf.publicDER.base64EncodedString().utf8)
        var extended = fields
        extended["x"] = "leaf1"
        for start in stride(from: 0, to: base64.count, by: 220) {
            extended["c\(start / 220)"] = String(decoding: base64[start..<min(start + 220, base64.count)], as: UTF8.self)
        }
        let data = NWTXTRecord(extended).data
        guard data.count <= 1100, NWTXTRecord(data).dictionary == extended else { throw DeskError.identity }
        return data
    }
}

extension LocalAddress {
    public func reaches(_ address: String) -> Bool {
        guard let ip = IPv4Address(address) else { return false }
        return permits(ip)
    }

    public static func route(to address: String) -> LocalAddress? {
        guard let ip = IPv4Address(address) else { return nil }
        return available().first { $0.permits(ip) }
    }

    var interfaceIndex: UInt32? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(first) }
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let current = node {
            let entry = current.pointee
            node = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: entry.ifa_name).hasPrefix("en"),
                  let address = entry.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            var raw = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if IPv4Address(Data(bytes: &raw, count: 4)) == ip {
                let index = if_nametoindex(entry.ifa_name)
                if index != 0 { return index }
            }
        }
        return nil
    }
}

/// NWBrowser may briefly wait while Wi-Fi and Bonjour settle. This delay
/// only applies to discovery, never to TLS, control, or microphone teardown.
final class DiscoveryWait {
    private var ticket: UUID?
    private var task: DispatchWorkItem?

    func schedule(after delay: TimeInterval = 2, report: @escaping () -> Void) {
        guard ticket == nil else { return }
        let id = UUID()
        ticket = id
        let item = DispatchWorkItem { [weak self] in
            guard let self, ticket == id else { return }
            cancel()
            report()
        }
        task = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        ticket = nil
        task?.cancel()
        task = nil
    }
    deinit { task?.cancel() }
}

/// TXT-only discovery over the system's local mDNS service. Never creates a
/// TCP or UDP listener. DNS-SD is scoped to a single local hardware interface.
public final class NearbyService {
    public enum Source: String {
        case mac = "_neardesk._udp"
        case requests = "_nd-request._udp"
    }
    public var onChange: ([Nearby]) -> Void = { _ in }
    public var onProblem: () -> Void = {}
    public var onPublished: () -> Void = {}
    private var registered: DNSServiceRef?
    private var browser: NWBrowser?
    private let waiting = DiscoveryWait()
    public var onBrowserReady: () -> Void = {}
    private var published: Nearby?
    private var registrationIndex: UInt32?

    public init() {}

    public func browse(_ source: Source) {
        waiting.cancel()
        browser?.cancel()
        let params = NWParameters()
        params.prohibitedInterfaceTypes = [.cellular]
        params.includePeerToPeer = false
        let scan = NWBrowser(for: .bonjourWithTXTRecord(type: source.rawValue, domain: "local."), using: params)
        browser = scan
        scan.stateUpdateHandler = { [weak self, weak scan] state in
            guard let self, let scan, browser === scan else { return }
            switch state {
            case .waiting:
                waiting.schedule { [weak self, weak scan] in
                    guard let self, let scan, browser === scan else { return }
                    onProblem()
                }
            case .ready:
                waiting.cancel()
                onBrowserReady()
            case .failed:
                waiting.cancel()
                onProblem()
            default: break
            }
        }
        scan.browseResultsChangedHandler = { [weak self, weak scan] results, _ in
            guard let self, let scan, browser === scan else { return }
            let locals = LocalAddress.available()
            let items = results.compactMap { result -> Nearby? in
                guard case let .bonjour(txt) = result.metadata,
                      let message = Nearby.parse(txt.dictionary, on: locals),
                      (source == .requests) == (message.kind == .request) else { return nil }
                return message
            }
            onChange(items)
        }
        scan.start(queue: .main)
    }

    public func publish(_ message: Nearby, on local: LocalAddress) throws {
        guard local.text == message.address, !message.expired, let index = local.interfaceIndex,
              LocalAddress.available().contains(local) else { throw DeskError.network }
        try register(message, index: index)
    }

    func register(_ message: Nearby, index: UInt32, leaf: SessionIdentity? = nil) throws {
        guard index != 0 else { throw DeskError.network }
        unpublish()
        let type: Source = message.kind == .request ? .requests : .mac
        let data = try message.announcement(leaf: leaf)
        var ref: DNSServiceRef?
        // The only DNS-SD endpoint here is mDNS itself. The short-lived,
        // separately pinned TLS port is announced in a matching ready record.
        let name = "NearDesk-" + (message.ticket ?? message.id).uuidString
        let result = data.withUnsafeBytes { bytes in
            DNSServiceRegister(&ref, 0, index, name, type.rawValue, "local.", nil, UInt16(5353).bigEndian,
                               UInt16(bytes.count), bytes.baseAddress, { ref, _, code, _, _, _, context in
                guard let context else { return }
                let owner = Unmanaged<NearbyService>.fromOpaque(context).takeUnretainedValue()
                guard owner.registered == ref else { return }
                if code == 0 { owner.onPublished() } else { owner.onProblem() }
            }, Unmanaged.passUnretained(self).toOpaque())
        }
        guard result == 0, let ref else { throw DeskError.network }
        registered = ref
        published = message
        registrationIndex = index
        guard DNSServiceSetDispatchQueue(ref, .main) == 0 else { unpublish(); throw DeskError.network }
    }

    public func respond(_ response: Nearby, leaf: SessionIdentity? = nil) throws {
        guard registered != nil, let index = registrationIndex, let old = published, old.kind == .available,
              response.kind == .ready, !response.expired, old.id == response.id,
              old.pin == response.pin, old.address == response.address else { throw DeskError.invitation }
        // Announce a distinct service instance for this specific tap. Some
        // DNS-SD clients cache TXT mutations without notifying observers.
        // With a new name the response is a fresh browse result on all OSes.
        try register(response, index: index, leaf: leaf)
    }

    public func unpublish() {
        if let registered { DNSServiceRefDeallocate(registered) }
        registered = nil
        published = nil
        registrationIndex = nil
    }

    public func stop() {
        waiting.cancel()
        browser?.cancel()
        browser = nil
        unpublish()
    }

    deinit { stop() }
}
