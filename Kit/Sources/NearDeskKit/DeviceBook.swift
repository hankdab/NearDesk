import Foundation
import Security
import Network

/// A Mac may remember an explicit direct-control preference for one pair of
/// keys. Invitations, stream grants, selected screens and TLS sessions expire.
public struct SavedDevice: Equatable, Identifiable {
    public let peer: Fingerprint
    public let address: String
    public let port: UInt16
    public var id: String { peer.value }
    let owner: Fingerprint
    public fileprivate(set) var permitsDirectControl = false
    /// Phone-local presentation only. Never copied into discovery, invitations or grants.
    public fileprivate(set) var alias: String? = nil
    public var displayName: String { alias ?? "Mac · " + String(peer.value.prefix(6)) }

    public static func validAlias(_ name: String) -> Bool {
        let value = name.trimmingCharacters(in: .whitespaces)
        return value.count <= 28 && value.utf8.count <= 128 &&
            value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    public func destination(for identity: SessionIdentity) throws -> Invitation {
        guard identity.role == .phone, identity.fingerprint == owner, identity.expires > Date(),
              let ip = IPv4Address(address), LocalAddress.isPrivate(ip), port > 1023 else {
            throw DeskError.identity
        }
        return Invitation(address: address, port: port, mac: peer, phone: owner,
                          deadline: Date().addingTimeInterval(120))
    }
}

public final class DeviceBook {
    public let role: SessionIdentity.Role
    private let read: () throws -> Data?
    private let write: (Data) throws -> Void
    private let key: () throws -> SecKey

    public convenience init(_ role: SessionIdentity.Role) {
        let vault = LocalVault(role: role)
        self.init(role: role, read: vault.load, write: vault.save, key: vault.key)
    }

    init(role: SessionIdentity.Role, read: @escaping () throws -> Data?,
         write: @escaping (Data) throws -> Void, key: @escaping () throws -> SecKey) {
        self.role = role
        self.read = read
        self.write = write
        self.key = key
    }

    public func identity() throws -> SessionIdentity {
        try SessionIdentity(role, key: key())
    }

    private struct Entry: Codable {
        let owner, peer, address: String
        let port: UInt16
        // Missing from v0.7. New devices are always written with a decision.
        let permitsDirectControl: Bool?
        let alias: String?
        init(_ device: SavedDevice) {
            owner = device.owner.value
            peer = device.peer.value
            address = device.address
            port = device.port
            permitsDirectControl = device.permitsDirectControl
            alias = device.alias
        }
        func validated() throws -> SavedDevice {
            guard let other = Fingerprint(peer), let local = Fingerprint(owner), other != local,
                  let ip = IPv4Address(address), LocalAddress.isPrivate(ip),
                  ip.rawValue.map(String.init).joined(separator: ".") == address,
                  port > 1023, alias.map(SavedDevice.validAlias) ?? true else { throw DeskError.storage }
            return SavedDevice(peer: other, address: address, port: port, owner: local,
                               permitsDirectControl: permitsDirectControl == true, alias: alias)
        }
    }

    private func entries() throws -> [Entry] {
        guard let data = try read() else { return [] }
        guard let values = try? JSONDecoder().decode([Entry].self, from: data) else { throw DeskError.storage }
        return values
    }

    private func validated(_ values: [Entry]) throws -> [SavedDevice] {
        let devices = try values.map { try $0.validated() }
        guard Set(devices.map(\.peer)).count == devices.count else { throw DeskError.storage }
        return devices
    }

    public func list() throws -> [SavedDevice] { try validated(entries()) }

    #if os(macOS)
    /// Invoked only for the owner's requested personal upgrade. A normal
    /// install never infers control from trust or from a previous video frame.
    /// Materialize all undecided flags, even when there are multiple phones,
    /// so deleting devices later cannot implicitly promote the last one.
    @discardableResult
    public func adoptSoleLegacyPhone() throws -> Bool {
        guard role == .mac else { throw DeskError.identity }
        let old = try entries()
        guard old.contains(where: { $0.permitsDirectControl == nil }) else { return false }
        var devices = try validated(old)
        let eligible = devices.count == 1 && old[0].permitsDirectControl == nil
        if eligible {
            try verify(devices[0], identity: identity())
            devices[0].permitsDirectControl = true
        }
        try persist(devices)
        return eligible
    }

    @discardableResult
    public func setDirectControl(_ enabled: Bool, for saved: SavedDevice) throws -> [SavedDevice] {
        guard role == .mac else { throw DeskError.identity }
        let host = try identity()
        var devices = try list()
        guard saved.owner == host.fingerprint, let index = devices.firstIndex(of: saved) else {
            throw DeskError.identity
        }
        devices[index].permitsDirectControl = enabled
        try persist(devices)
        return devices
    }
    #endif

    private func persist(_ devices: [SavedDevice]) throws {
        try write(JSONEncoder().encode(devices.map(Entry.init)))
    }

    /// Called only after the first decoded video frame and in-person approval.
    public func remember(_ invite: Invitation, as identity: SessionIdentity) throws {
        let local = role == .phone ? invite.phone : invite.mac
        let other = role == .phone ? invite.mac : invite.phone
        guard identity.role == role, identity.fingerprint == local,
              try Fingerprint.publicKey(of: key()) == local else { throw DeskError.identity }
        let devices = try list()
        let previous = devices.first { $0.owner == local && $0.peer == other }
        let device = SavedDevice(peer: other, address: invite.address, port: invite.port, owner: local,
            permitsDirectControl: role == .mac && previous?.permitsDirectControl == true,
            alias: role == .phone ? previous?.alias : nil)
        _ = try Entry(device).validated()
        if devices.first == device { return }
        try persist([device] + devices.filter { $0.peer != other })
    }

    @discardableResult
    public func rename(_ device: SavedDevice, to name: String) throws -> [SavedDevice] {
        let value = name.trimmingCharacters(in: .whitespaces)
        guard role == .phone, SavedDevice.validAlias(value),
              try Fingerprint.publicKey(of: key()) == device.owner else { throw DeskError.identity }
        var devices = try list()
        guard let index = devices.firstIndex(of: device) else { throw DeskError.identity }
        devices[index].alias = value.isEmpty ? nil : value
        try persist(devices)
        return devices
    }

    public func forget(_ device: SavedDevice) throws {
        var devices = try list()
        guard let index = devices.firstIndex(where: { $0.owner == device.owner && $0.peer == device.peer }),
              role == .mac || devices[index] == device else { throw DeskError.identity }
        devices.remove(at: index)
        try persist(devices)
    }

    public func verify(_ saved: SavedDevice, identity: SessionIdentity) throws {
        guard identity.role == role, saved.owner == identity.fingerprint,
              try list().contains(saved) else { throw DeskError.identity }
    }
}

/// Security.framework generates and stores the signing key. Only its public
/// component is copied for pinning. The private key never leaves the Keychain.
private struct LocalVault {
    let role: SessionIdentity.Role
    var namespace: String { "local.neardesk." + (role == .mac ? "host" : "duo") + ".trust.v2" }

    private var records: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: namespace,
         kSecAttrAccount: "saved-devices", kSecAttrSynchronizable: false]
    }

    func load() throws -> Data? {
        var query = records
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw DeskError.storage }
        return data
    }

    func save(_ data: Data) throws {
        let changes: [CFString: Any] = [kSecValueData: data]
        let status = SecItemUpdate(records as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw DeskError.storage }
        var values = records
        #if os(iOS)
        values[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        values[kSecValueData] = data
        guard SecItemAdd(values as CFDictionary, nil) == errSecSuccess else { throw DeskError.storage }
    }

    func key() throws -> SecKey {
        let tag = Data((namespace + ".signing").utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey, kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecAttrApplicationTag: tag,
            kSecReturnRef: true
        ]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecSuccess, let value, CFGetTypeID(value) == SecKeyGetTypeID() {
            return value as! SecKey
        }
        guard status == errSecItemNotFound else { throw DeskError.storage }
        // The locally signed Mac build uses its login keychain. The phone
        // uses the device-only data-protection keychain.
        var priv: [CFString: Any] = [
            kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
            kSecAttrLabel: "NearDesk device signing key", kSecAttrIsExtractable: false
        ]
        #if os(iOS)
        priv[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: priv
        ]
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, nil) else { throw DeskError.storage }
        return key
    }
}
