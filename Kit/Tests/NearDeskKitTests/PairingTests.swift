import XCTest
import Foundation
import Network
import Security
@testable import NearDeskKit

final class PairingTests: XCTestCase {
    func testPeerPinAndRoleAndExpiry() throws {
        let mac = try SessionIdentity(.mac)
        let phone = try SessionIdentity(.phone)
        XCTAssertNotEqual(mac.fingerprint, phone.fingerprint)
        XCTAssertNil(Fingerprint(mac.fingerprint.label))
        XCTAssertNil(Fingerprint(String(repeating: "T", count: 64)))
        func accepted(_ id: SessionIdentity, _ expected: Fingerprint, _ role: SessionIdentity.Role,
                      at time: Date = Date()) -> Bool {
            var trust: SecTrust?
            guard SecTrustCreateWithCertificates(id.certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
                  let trust else { return false }
            return SessionIdentity.validate(trust, expected: expected, peer: role, now: time)
        }
        XCTAssertTrue(accepted(mac, mac.fingerprint, .mac))
        XCTAssertTrue(accepted(phone, phone.fingerprint, .phone))
        XCTAssertFalse(accepted(phone, mac.fingerprint, .phone))
        XCTAssertFalse(accepted(mac, mac.fingerprint, .phone))
        XCTAssertFalse(accepted(phone, phone.fingerprint, .phone, at: phone.expires.addingTimeInterval(10)))
    }

    func testInviteValidationAndSubnet() throws {
        let phone = try SessionIdentity(.phone)
        let mac = try SessionIdentity(.mac)
        let text = Invitation(address: "192.168.4.32", port: 52345, mac: mac.fingerprint,
                              phone: phone.fingerprint, deadline: Date().addingTimeInterval(100)).text
        XCTAssertEqual(try Invitation(text: text, for: phone).mac, mac.fingerprint)
        XCTAssertThrowsError(try Invitation(text: text, for: SessionIdentity(.phone)))
        XCTAssertThrowsError(try Invitation(text: text, for: phone, now: Date().addingTimeInterval(180), testLoopback: false))
        for bad in ["127.0.0.1", "1.1.1.1", "example.net", "192.168.4.032", "224.0.0.1", "::1"] {
            XCTAssertThrowsError(try Invitation(text: text.replacingOccurrences(of: "192.168.4.32", with: bad), for: phone))
        }
        let local = LocalAddress(ip: IPv4Address("192.168.4.20")!, mask: 0xffffff00)
        XCTAssertTrue(local.permits(IPv4Address("192.168.4.32")!))
        for bad in ["192.168.4.0", "192.168.4.20", "192.168.4.255", "192.168.5.31", "10.0.0.1"] {
            XCTAssertFalse(local.permits(IPv4Address(bad)!))
        }
    }

    func testRoundTrip() throws { try exercise(.valid) }
    func testWrongHostPin() throws { try exercise(.wrongHost) }
    func testUnpairedPhone() throws { try exercise(.wrongPhone) }

    enum Scenario { case valid, wrongHost, wrongPhone }
    private func exercise(_ scenario: Scenario) throws {
        let mac = try SessionIdentity(.mac)
        let phone = try SessionIdentity(.phone)
        let other = try SessionIdentity(.phone)
        let confirmed = expectation(description: "TLS decision")
        var host: Peer?
        var client: Peer?
        var accepted = false
        let window = try PairingWindow(identity: mac, phone: phone.fingerprint, local: .loopback)
        defer { window.cancel(); host?.stop(); client?.stop() }
        window.onInvite = { invite in
            XCTAssertEqual(invite.address, "127.0.0.1")
            let test = Invitation(address: invite.address, port: invite.port,
                mac: scenario == .wrongHost ? other.fingerprint : invite.mac,
                phone: scenario == .wrongPhone ? other.fingerprint : invite.phone, deadline: invite.deadline)
            do {
                let id = scenario == .wrongPhone ? other : phone
                let parsed = try Invitation(text: test.text, for: id, now: Date(), testLoopback: true)
                let peer = try Peer.dial(parsed, identity: id, local: .loopback)
                client = peer
                peer.onReady = { [weak peer] in peer?.send(.request) }
                peer.onPacket = { packet in
                    guard case .signal(.declined) = packet, scenario == .valid else { XCTFail(); return }
                    confirmed.fulfill()
                }
                peer.onClose = { _ in
                    if scenario != .valid { confirmed.fulfill() }
                }
                peer.start()
            } catch { XCTFail(error.localizedDescription); confirmed.fulfill() }
        }
        window.onError = { error in XCTFail(error.localizedDescription); confirmed.fulfill() }
        window.onAccept = { peer in
            accepted = true
            host = peer
            XCTAssertEqual(scenario, .valid)
            peer.onPacket = { [weak peer] packet in
                guard case .signal(.request) = packet else { XCTFail(); return }
                peer?.send(.declined)
            }
        }
        try window.start()
        wait(for: [confirmed], timeout: 6)
        XCTAssertEqual(accepted, scenario == .valid)
    }
}
