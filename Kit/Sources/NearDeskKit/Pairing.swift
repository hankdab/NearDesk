import Foundation
import Network
import Security
import CryptoKit
import X509

public enum DeskError: LocalizedError {
    case identity, storage, invitation, network, transport, timeout, protocolViolation, codec, closed
    public var errorDescription: String? {
        switch self {
        case .identity: return "设备身份已变化，请检查两端身份，再重新配对。"
        case .storage: return "无法访问这台设备的钥匙串。请解锁设备，或选择仅连接本次。"
        case .invitation: return "邀请无效、已过期，或不属于这台 iPhone，请重新配对。"
        case .network: return "请将两端连接至同一私有 IPv4 子网，并允许本地网络访问。"
        case .transport: return "无法建立安全连接。请检查网络、邀请和本地网络权限。"
        case .timeout: return "等待超时，连接已关闭。"
        case .protocolViolation: return "收到不符合当前会话规则的数据，已断开。"
        case .codec: return "无法处理视频帧，已停止共享。"
        case .closed: return "对方已断开。"
        }
    }
}

/// The complete SHA-256 fingerprint travels out of band. A short label is
/// only a visual aid and is never accepted for authentication.
public struct Fingerprint: Equatable, Hashable {
    public let value: String
    public var label: String { "\(value.prefix(6))…\(value.suffix(6))" }

    public init?(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count == 64, clean.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        value = clean.uppercased()
    }

    static func publicKey(of privateKey: SecKey) throws -> Fingerprint {
        guard let key = SecKeyCopyPublicKey(privateKey), let pin = Fingerprint(key) else { throw DeskError.identity }
        return pin
    }

    // Pin the P-256 public point. Certificates rotate on every new session.
    init?(_ key: SecKey) {
        guard let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              attributes[kSecAttrKeyClass] as? String == kSecAttrKeyClassPublic as String,
              attributes[kSecAttrKeyType] as? String == kSecAttrKeyTypeECSECPrimeRandom as String,
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              raw.count == 65, raw.first == 4 else { return nil }
        value = SHA256.hash(data: raw).map { String(format: "%02X", $0) }.joined()
    }
}

public final class SessionIdentity {
    public enum Role { case mac, phone }
    public let role: Role
    public let fingerprint: Fingerprint
    public let expires: Date
    let identity: sec_identity_t
    let certificate: SecCertificate
    private let signingKey: SecKey
    let boundAddress: String?
    var publicDER: Data { SecCertificateCopyData(certificate) as Data }

    /// Issue the usual short-lived Mac leaf with an additional IP SAN.
    /// Never rotate or export the long-term key, or change a saved grant.
    public func boundForTLS(to local: LocalAddress) throws -> SessionIdentity {
        guard role == .mac, expires > Date(), LocalAddress.isPrivate(local.ip) else { throw DeskError.identity }
        return try SessionIdentity(.mac, key: signingKey, local: local)
    }
    static let serverName = "mac.neardesk.invalid"

    public convenience init(_ role: Role) throws {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256, kSecAttrIsPermanent: false
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw DeskError.identity }
        try self.init(role, key: key)
    }

    init(_ role: Role, key: SecKey, local: LocalAddress? = nil) throws {
        self.signingKey = key
        self.boundAddress = local?.text
        let signer = try Certificate.PrivateKey(key)
        let alias = role == .mac ? Self.serverName : "phone.neardesk.invalid"
        var names: [GeneralName] = [.dnsName(alias)]
        if let local { names.append(.ipAddress(.init(contentBytes: ArraySlice(local.ip.rawValue)))) }
        let name = try DistinguishedName { CommonName(alias) }
        let now = Date()
        let expiry = now.addingTimeInterval(2 * 3600)
        let cert = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: signer.publicKey,
            notValidBefore: now.addingTimeInterval(-60), notValidAfter: expiry,
            issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([role == .mac ? .serverAuth : .clientAuth])
                SubjectAlternativeNames(names)
            }, issuerPrivateKey: signer
        )
        let leaf = try SecCertificate.makeWithCertificate(cert)
        guard let pair = SecIdentityCreate(nil, leaf, key),
              let wrapped = sec_identity_create(pair) else { throw DeskError.identity }
        identity = wrapped
        fingerprint = try Fingerprint.publicKey(of: key)
        certificate = leaf
        self.role = role
        expires = expiry
    }

    static func validate(_ trust: SecTrust, expected: Fingerprint, peer: Role, now: Date = Date()) -> Bool {
        let policy = SecPolicyCreateSSL(peer == .mac, peer == .mac ? serverName as CFString : nil)
        guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetPolicies(trust, policy) == errSecSuccess,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              let leafKey = SecCertificateCopyKey(leaf), Fingerprint(leafKey) == expected,
              let cert = try? Certificate(leaf),
              cert.notValidBefore <= now, now < cert.notValidAfter,
              cert.issuer == cert.subject,
              cert.publicKey.isValidSignature(cert.signature, for: cert),
              (try? cert.extensions.extendedKeyUsage) == (try? ExtendedKeyUsage([peer == .mac ? .serverAuth : .clientAuth])),
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetVerifyDate(trust, now as CFDate) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    func parameters(peer: Fingerprint, local: LocalAddress, port: NWEndpoint.Port = .any) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let server = role == .mac
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_local_identity(options, identity)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        if !server { sec_protocol_options_set_tls_server_name(options, Self.serverName) }
        sec_protocol_options_set_verify_block(options, { _, object, complete in
            let trust = sec_trust_copy_ref(object).takeRetainedValue()
            complete(SessionIdentity.validate(trust, expected: peer, peer: server ? .phone : .mac))
        }, .global(qos: .userInitiated))
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(local.ip), port: port)
        params.serviceClass = .interactiveVideo
        params.prohibitExpensivePaths = true
        params.prohibitedInterfaceTypes = [.cellular]
        params.includePeerToPeer = false
        if local.ip == .loopback { params.requiredInterfaceType = .loopback }
        return params
    }
}
