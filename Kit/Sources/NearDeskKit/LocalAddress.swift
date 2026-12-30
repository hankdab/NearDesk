import Foundation
import Network
import Darwin

public struct LocalAddress: Hashable {
    let ip: IPv4Address
    let mask: UInt32
    public var text: String { ip.rawValue.map(String.init).joined(separator: ".") }
    static let loopback = LocalAddress(ip: .loopback, mask: 0xffffffff)

    static func number(_ ip: IPv4Address) -> UInt32 {
        ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    static func isPrivate(_ ip: IPv4Address) -> Bool {
        let bytes = [UInt8](ip.rawValue)
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    func permits(_ candidate: IPv4Address) -> Bool {
        if self == Self.loopback { return candidate == .loopback }
        let local = Self.number(ip), remote = Self.number(candidate)
        return Self.isPrivate(candidate) && remote != local && mask != 0
            && (remote & mask) == (local & mask)
            && remote & ~mask != 0 && remote & ~mask != ~mask
    }

    /// Read only local interface configuration. No discovery traffic or probes.
    public static func available() -> [LocalAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        var result: [LocalAddress] = []
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let current = node {
            let entry = current.pointee
            node = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: entry.ifa_name).hasPrefix("en"),
                  let address = entry.ifa_addr, let netmask = entry.ifa_netmask,
                  address.pointee.sa_family == AF_INET else { continue }
            func ip(_ pointer: UnsafeMutablePointer<sockaddr>) -> IPv4Address? {
                var raw = pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                return IPv4Address(Data(bytes: &raw, count: 4))
            }
            guard let host = ip(address), let mask = ip(netmask), isPrivate(host),
                  number(mask).nonzeroBitCount >= 8, number(mask).nonzeroBitCount <= 30 else { continue }
            let local = LocalAddress(ip: host, mask: number(mask))
            if !result.contains(local) { result.append(local) }
        }
        return result
    }
}

public struct Invitation {
    public let address: String
    public let port: UInt16
    public let mac: Fingerprint
    let phone: Fingerprint
    public let deadline: Date

    init(address: String, port: UInt16, mac: Fingerprint, phone: Fingerprint, deadline: Date) {
        self.address = address
        self.port = port
        self.mac = mac
        self.phone = phone
        self.deadline = deadline
    }

    public var text: String {
        ["NDVL1",address,String(port),mac.value,phone.value,String(Int(deadline.timeIntervalSince1970))].joined(separator: "|")
    }

    public init(text: String, for phone: SessionIdentity) throws {
        try self.init(text: text, for: phone, now: Date(), testLoopback: false)
    }

    init(text: String, for phone: SessionIdentity, now: Date, testLoopback: Bool) throws {
        guard text.utf8.count <= 256, phone.role == .phone, phone.expires > now else { throw DeskError.invitation }
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "|")
        guard fields.count == 6, fields[0] == "NDVL1",
              let ip = IPv4Address(fields[1]), ip.rawValue.map(String.init).joined(separator: ".") == fields[1],
              (testLoopback ? ip == .loopback : LocalAddress.isPrivate(ip)),
              let port = UInt16(fields[2]), port > 1023,
              let pin = Fingerprint(fields[3]), pin != phone.fingerprint,
              fields[4] == phone.fingerprint.value,
              let expiry = Int(fields[5]) else { throw DeskError.invitation }
        let deadline = Date(timeIntervalSince1970: TimeInterval(expiry))
        guard deadline > now, deadline.timeIntervalSince(now) <= 150 else { throw DeskError.invitation }
        self.init(address: fields[1], port: port, mac: pin, phone: phone.fingerprint, deadline: deadline)
    }
}
