import XCTest
import Security
import Network
@testable import NearDeskKit

final class DeviceBookTests: XCTestCase {
    // Use in-memory keys and storage only. No developer or user's records are touched.
    final class Vault {
        var data: Data?
        let key: SecKey
        init() throws {
            let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits: 256, kSecAttrIsPermanent: false]
            key = try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, nil))
        }
        func book(_ role: SessionIdentity.Role) -> DeviceBook {
            DeviceBook(role: role, read: { self.data }, write: { self.data = $0 }, key: { self.key })
        }
    }

    func testRotatingCertificatesPinOnlyPublicKeyAndRejectReplacement() throws {
        let store = try Vault()
        let first = try store.book(.mac).identity()
        let next = try store.book(.mac).identity()
        XCTAssertEqual(first.fingerprint, next.fingerprint)
        XCTAssertNotEqual(SecCertificateCopyData(first.certificate) as Data,
                          SecCertificateCopyData(next.certificate) as Data)
        XCTAssertNotEqual(first.fingerprint, try Vault().book(.mac).identity().fingerprint)
        XCTAssertNil(Fingerprint(store.key))
    }

    func testSavedDevicesUpdateAndForgetWithoutRetainingInvites() throws {
        let store = try Vault()
        let phone = try store.book(.phone).identity()
        let mac = try SessionIdentity(.mac)
        let other = try SessionIdentity(.mac)
        func invite(_ id: SessionIdentity, _ port: UInt16) -> Invitation {
            Invitation(address: "192.168.2.12", port: port, mac: id.fingerprint, phone: phone.fingerprint,
                       deadline: Date().addingTimeInterval(-600))
        }
        let book = store.book(.phone)
        XCTAssertEqual(try book.list().count, 0)
        try book.remember(invite(mac, 51515), as: phone)
        try book.remember(invite(other, 51516), as: phone)
        try book.remember(invite(mac, 51517), as: phone)
        let relaunched = store.book(.phone)
        let current = try relaunched.identity()
        let devices = try relaunched.list()
        XCTAssertEqual(devices.count, 2)
        let latest = try XCTUnwrap(devices.first)
        XCTAssertEqual(latest.port, 51517)
        try relaunched.verify(latest, identity: current)
        let target = try latest.destination(for: current)
        XCTAssertGreaterThan(target.deadline, Date())
        XCTAssertEqual(target.mac, mac.fingerprint)
        XCTAssertThrowsError(try latest.destination(for: SessionIdentity(.phone)))
        XCTAssertThrowsError(try book.remember(invite(mac, 12), as: phone))
        XCTAssertThrowsError(try book.remember(invite(mac, 51515), as: SessionIdentity(.phone)))
        XCTAssertFalse(String(decoding: store.data!, as: UTF8.self).contains("deadline"))
        try relaunched.forget(latest)
        XCTAssertThrowsError(try book.verify(latest, identity: current))
        XCTAssertEqual(try book.list().first?.peer, other.fingerprint)
        store.data = Data("malformed".utf8)
        XCTAssertThrowsError(try relaunched.list())
    }

    func testTwoLocalMacNamesSurviveAddressChangeAndIndependentRemoval() throws {
        let store = try Vault()
        let book = store.book(.phone)
        let phone = try book.identity()
        let pro = try SessionIdentity(.mac), mini = try SessionIdentity(.mac)
        func save(_ host: SessionIdentity, _ ip: String) throws {
            try book.remember(Invitation(address: ip, port: 51234, mac: host.fingerprint,
                phone: phone.fingerprint, deadline: Date().addingTimeInterval(10)), as: phone)
        }
        try save(pro, "192.168.8.12")
        let old = try XCTUnwrap(book.list().first)
        XCTAssertNil(old.alias) // v2 entries from before aliases had no such field.
        XCTAssertFalse(String(decoding: try XCTUnwrap(store.data), as: UTF8.self).contains("alias"))
        try book.rename(old, to: "  MacBook Pro  ")
        XCTAssertThrowsError(try book.rename(old, to: "stale"))
        XCTAssertThrowsError(try book.forget(old))
        try save(mini, "192.168.8.12") // address reuse does not identify a Mac
        let second = try XCTUnwrap(book.list().first)
        XCTAssertNil(second.alias)
        try book.rename(second, to: "Mac mini")
        try save(pro, "192.168.8.15")
        let restored = try store.book(.phone).list()
        XCTAssertEqual(restored.map(\.displayName), ["MacBook Pro", "Mac mini"])
        XCTAssertEqual(restored.map(\.peer), [pro.fingerprint, mini.fingerprint])
        XCTAssertFalse(restored.contains(where: \.permitsDirectControl))
        XCTAssertEqual(try restored[0].destination(for: phone).address, "192.168.8.15")
        XCTAssertEqual(try restored[1].destination(for: phone).mac, mini.fingerprint)
        try book.rename(restored[0], to: "Mac mini")
        XCTAssertEqual(try book.list().map(\.id), restored.map(\.id))
        try book.forget(restored[1])
        let one = try XCTUnwrap(book.list().first)
        XCTAssertEqual(one.peer, pro.fingerprint)
        XCTAssertEqual(try book.list().count, 1)
        try book.rename(one, to: "  ")
        XCTAssertNil(try book.list().first?.alias)
    }

    func testNamesRejectControlCharactersWrongOwnersAndWrongRole() throws {
        let vault = try Vault(), other = try Vault()
        let book = vault.book(.phone), phone = try book.identity(), mac = try SessionIdentity(.mac)
        try book.remember(Invitation(address: "10.0.0.5", port: 53111, mac: mac.fingerprint,
            phone: phone.fingerprint, deadline: Date().addingTimeInterval(60)), as: phone)
        let saved = try XCTUnwrap(book.list().first)
        let old = vault.data
        for name in ["A\nB", "x\u{202e}y", "a\u{0000}b", String(repeating: "a", count: 29),
                     "a" + String(repeating: "\u{0301}", count: 90)] {
            XCTAssertThrowsError(try book.rename(saved, to: name))
        }
        other.data = old
        XCTAssertThrowsError(try other.book(.phone).rename(saved, to: "Foreign"))
        XCTAssertThrowsError(try vault.book(.mac).rename(saved, to: "Wrong role"))
        XCTAssertEqual(vault.data, old)
        XCTAssertEqual(other.data, old)
    }

    func testTwoFreshHandshakesWithSavedPinsAndSamePort() throws {
        let phone = try Vault(), mac = try Vault()
        var port: UInt16?
        for pass in 0...1 {
            let clientBook = phone.book(.phone), hostBook = mac.book(.mac)
            let clientID = try clientBook.identity(), hostID = try hostBook.identity()
            let expectedPhone = try hostBook.list().first?.peer ?? clientID.fingerprint
            let window = try PairingWindow(identity: hostID, phone: expectedPhone, local: .loopback, reuse: port)
            var host: Peer?, client: Peer?
            let completed = expectation(description: "TLS connection \(pass)")
            defer { window.cancel(); client?.stop(); host?.stop() }
            window.onInvite = { info in
                do {
                    if let port { XCTAssertEqual(info.port, port) }
                    port = info.port
                    let saved = try clientBook.list().first
                    XCTAssertEqual(saved != nil, pass == 1)
                    if let saved { try clientBook.verify(saved, identity: clientID) }
                    let target = Invitation(address: "127.0.0.1", port: saved?.port ?? info.port,
                                            mac: saved?.peer ?? info.mac, phone: clientID.fingerprint,
                                            deadline: Date().addingTimeInterval(60))
                    let peer = try Peer.dial(target, identity: clientID, local: .loopback)
                    client = peer
                    peer.onReady = { [weak peer] in peer?.send(.request) }
                    peer.onPacket = { packet in
                        guard case .signal(.declined) = packet else { return XCTFail() }
                        completed.fulfill()
                    }
                    peer.start()
                } catch { XCTFail(error.localizedDescription); completed.fulfill() }
            }
            window.onAccept = { peer in
                host = peer
                peer.onPacket = { [weak peer] packet in
                    guard case .signal(.request) = packet else { return XCTFail() }
                    peer?.send(.declined)
                }
            }
            window.onError = { reason in XCTFail(reason.localizedDescription); completed.fulfill() }
            try window.start()
            wait(for: [completed], timeout: 5)
            if pass == 0 {
                // A fixture with a private address, never dialed. The transport
                // above stays bound to loopback even when reusing a saved port.
                let record = Invitation(address: "192.168.2.12", port: try XCTUnwrap(port),
                                        mac: hostID.fingerprint, phone: clientID.fingerprint,
                                        deadline: Date().addingTimeInterval(30))
                try clientBook.remember(record, as: clientID)
                try hostBook.remember(record, as: hostID)
            }
        }
    }

    private func enroll(_ phone: SessionIdentity, in book: DeviceBook, port: UInt16 = 51516) throws -> SavedDevice {
        let identity = try book.identity()
        let invite = Invitation(address: "192.168.2.12", port: port, mac: identity.fingerprint,
                                phone: phone.fingerprint, deadline: Date().addingTimeInterval(60))
        try book.remember(invite, as: identity)
        return try XCTUnwrap(book.list().first(where: { $0.peer == phone.fingerprint }))
    }

    private func legacy(_ store: Vault) throws {
        var rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(store.data)) as? [[String: Any]])
        for index in rows.indices { rows[index].removeValue(forKey: "permitsDirectControl") }
        store.data = try JSONSerialization.data(withJSONObject: rows)
    }

    func testDirectPreferenceFollowsOnlyBothKeysThroughRefreshAndForget() throws {
        let store = try Vault()
        let phone = try SessionIdentity(.phone)
        let book = store.book(.mac)
        let new = try enroll(phone, in: book)
        XCTAssertFalse(new.permitsDirectControl)
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        try book.setDirectControl(true, for: new)
        let next = store.book(.mac)
        let approved = try XCTUnwrap(next.list().first)
        XCTAssertTrue(approved.permitsDirectControl)
        let updated = try enroll(phone, in: next, port: 53331)
        XCTAssertTrue(updated.permitsDirectControl)
        XCTAssertThrowsError(try next.setDirectControl(true, for: approved))
        let other = try enroll(SessionIdentity(.phone), in: next)
        XCTAssertFalse(other.permitsDirectControl)
        XCTAssertThrowsError(try store.book(.phone).setDirectControl(true, for: other))
        let changed = try Vault()
        changed.data = store.data
        XCTAssertThrowsError(try changed.book(.mac).setDirectControl(true, for: other))
        XCTAssertFalse(try enroll(phone, in: changed.book(.mac)).permitsDirectControl)
        try next.forget(updated)
        XCTAssertFalse(try enroll(phone, in: next).permitsDirectControl)
    }

    func testOnlyOneLegacyPhoneAndNeverAfterOptOut() throws {
        let store = try Vault()
        let phone = try SessionIdentity(.phone)
        let book = store.book(.mac)
        _ = try enroll(phone, in: book)
        try legacy(store)
        XCTAssertFalse(try XCTUnwrap(book.list().first).permitsDirectControl)
        let replaced = try Vault()
        replaced.data = store.data
        XCTAssertThrowsError(try replaced.book(.mac).adoptSoleLegacyPhone())
        XCTAssertTrue(try book.adoptSoleLegacyPhone())
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        let approved = try XCTUnwrap(book.list().first)
        XCTAssertTrue(approved.permitsDirectControl)
        try book.setDirectControl(false, for: approved)
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        let updated = try enroll(phone, in: store.book(.mac), port: 54321)
        XCTAssertFalse(updated.permitsDirectControl)
    }

    func testAmbiguousLegacyListDoesNotPromoteAfterDeletion() throws {
        let store = try Vault()
        let book = store.book(.mac)
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        let first = try enroll(SessionIdentity(.phone), in: book)
        _ = try enroll(SessionIdentity(.phone), in: book)
        try legacy(store)
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        XCTAssertTrue(try book.list().allSatisfy { !$0.permitsDirectControl })
        try book.forget(first)
        XCTAssertFalse(try book.adoptSoleLegacyPhone())
        XCTAssertFalse(try XCTUnwrap(book.list().first).permitsDirectControl)
    }
}
