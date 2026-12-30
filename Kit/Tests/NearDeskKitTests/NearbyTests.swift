import Foundation
import Network
import XCTest
import dnssd
@testable import NearDeskKit

final class NearbyTests: XCTestCase {
    let macLAN = LocalAddress(ip: IPv4Address("192.168.52.10")!, mask: 0xffffff00)
    let phoneLAN = LocalAddress(ip: IPv4Address("192.168.52.20")!, mask: 0xffffff00)

    private func read(_ fields: [String:String], on lan: LocalAddress) throws -> Nearby {
        let data = NWTXTRecord(fields).data
        XCTAssertLessThan(data.count, 400)
        return try XCTUnwrap(Nearby.parse(NWTXTRecord(data).dictionary, on: [lan]))
    }

    func testOnlySustainedDiscoveryWaitReportsAProblem() {
        let reported = expectation(description: "Only the current sustained wait fires")
        reported.assertForOverFulfill = true
        let waiting = DiscoveryWait()
        waiting.schedule(after: 0) { XCTFail("cancelled browser callback") }
        waiting.cancel()
        waiting.schedule(after: 0.01) { reported.fulfill() }
        waiting.schedule(after: 0) { XCTFail("duplicate waiting notification") }
        wait(for: [reported], timeout: 1)
    }

    func testMacListPrioritizesSavedPinsBeforeLimitAndCollapsesDuplicates() throws {
        let identity = try SessionIdentity(.mac)
        let saved = try Nearby.mac(on: macLAN, identity: identity)
        let same = try Nearby.mac(on: macLAN, identity: identity)
        let request = try saved.request(from: SessionIdentity(.phone), on: phoneLAN)
        let others = try (0..<35).map { _ in try Nearby.mac(on: macLAN, identity: SessionIdentity(.mac)) }
        let records = others + [request, saved, same]
        let sorted = Nearby.availableMacs(records, saved: [saved.pin])
        XCTAssertEqual(sorted.first?.pin, saved.pin)
        XCTAssertEqual(sorted.count, 32)
        XCTAssertEqual(Set(sorted.map(\.pin)).count, 32)
        XCTAssertFalse(sorted.contains(request))
        XCTAssertEqual(sorted, Nearby.availableMacs(Array(records.reversed()), saved: [saved.pin]))
    }

    func testDiscoverTapAndMatchInvitationFromSystemTXTRecords() throws {
        let phone = try SessionIdentity(.phone), mac = try SessionIdentity(.mac)
        let advertisement = try Nearby.mac(on: macLAN, identity: mac)
        let offer = try read(advertisement.fields, on: phoneLAN)
        XCTAssertEqual(offer, advertisement)
        XCTAssertNil(offer.port)
        let tap = try offer.request(from: phone, on: phoneLAN)
        let request = try read(tap.fields, on: macLAN)
        XCTAssertTrue(advertisement.matches(request))
        XCTAssertNil(request.port)
        let info = Invitation(address: macLAN.text, port: 50551, mac: mac.fingerprint,
                              phone: phone.fingerprint, deadline: Date().addingTimeInterval(115))
        let ready = try advertisement.ready(for: request, invitation: info)
        let response = try read(ready.fields, on: phoneLAN)
        let invite = try offer.invitation(response: response, to: tap, phone: phone)
        XCTAssertEqual(invite.address, macLAN.text)
        XCTAssertEqual(invite.port, info.port)
        XCTAssertEqual(invite.mac, mac.fingerprint)
        XCTAssertEqual(invite.phone, phone.fingerprint)
        XCTAssertLessThanOrEqual(invite.deadline, try XCTUnwrap(tap.deadline))
        XCTAssertEqual(Set(offer.fields.keys), ["v", "id", "kind", "addr", "pk"])
        XCTAssertEqual(Set(request.fields.keys), ["v", "id", "kind", "addr", "pk", "ticket", "until"])
    }

    func testRejectMismatchedResponsesRolesAndStaleTaps() throws {
        let phone = try SessionIdentity(.phone), mac = try SessionIdentity(.mac)
        let offer = try Nearby.mac(on: macLAN, identity: mac)
        let tap = try offer.request(from: phone, on: phoneLAN)
        let nextTap = try offer.request(from: phone, on: phoneLAN)
        XCTAssertThrowsError(try offer.request(from: mac, on: phoneLAN))
        XCTAssertThrowsError(try Nearby.mac(on: phoneLAN, identity: phone))
        XCTAssertThrowsError(try offer.request(from: phone, on: macLAN))
        XCTAssertFalse(try Nearby.mac(on: macLAN, identity: mac).matches(tap))
        let info = Invitation(address: macLAN.text, port: 50552, mac: mac.fingerprint,
                              phone: phone.fingerprint, deadline: Date().addingTimeInterval(86))
        let ready = try offer.ready(for: tap, invitation: info)
        XCTAssertThrowsError(try offer.invitation(response: ready, to: nextTap, phone: phone))
        XCTAssertThrowsError(try offer.invitation(response: ready, to: tap, phone: SessionIdentity(.phone)))
        XCTAssertThrowsError(try offer.invitation(response: offer, to: tap, phone: phone))
        for (key, value) in ["id":UUID().uuidString, "ticket":UUID().uuidString,
                             "pk":try SessionIdentity(.mac).fingerprint.value, "addr":"192.168.52.15"] {
            var fields = ready.fields
            fields[key] = value
            let substituted = try read(fields, on: phoneLAN)
            XCTAssertThrowsError(try offer.invitation(response: substituted, to: tap, phone: phone))
        }
        let expired = Invitation(address: macLAN.text, port: 50552, mac: mac.fingerprint,
                                 phone: phone.fingerprint, deadline: Date().addingTimeInterval(-1))
        XCTAssertThrowsError(try offer.ready(for: tap, invitation: expired))
        XCTAssertNil(Nearby.parse(tap.fields, on: [macLAN], now: Date().addingTimeInterval(95)))
    }

    func testOptionalPublicLeafKeepsExistingIdentityAndLegacyRecords() throws {
        let mac = try SessionIdentity(.mac), phone = try SessionIdentity(.phone)
        let offer = try Nearby.mac(on: macLAN, identity: mac)
        let legacy = try offer.request(from: phone, on: phoneLAN)
        XCTAssertFalse(legacy.requestsLeaf)
        XCTAssertEqual(legacy.fields.count, 7)
        var fields = legacy.fields
        fields["x"] = "leaf1"
        let request = try read(fields, on: macLAN)
        XCTAssertTrue(request.requestsLeaf)
        XCTAssertEqual(request.fields, fields)
        fields["x"] = "other"
        XCTAssertNil(Nearby.parse(fields, on: [macLAN]))
        let leaf = try mac.boundForTLS(to: macLAN)
        XCTAssertEqual(leaf.fingerprint, mac.fingerprint)
        XCTAssertThrowsError(try phone.boundForTLS(to: phoneLAN))
        let invitation = Invitation(address: macLAN.text, port: 52001, mac: mac.fingerprint,
                                    phone: phone.fingerprint, deadline: Date().addingTimeInterval(90))
        let reply = try offer.ready(for: request, invitation: invitation)
        XCTAssertEqual(try reply.announcement(leaf: nil).count < 400, true)
        XCTAssertEqual(reply.fields.count, 8)
        XCTAssertThrowsError(try reply.announcement(leaf: mac))
        XCTAssertThrowsError(try reply.announcement(leaf: mac.boundForTLS(to: phoneLAN)))
        XCTAssertThrowsError(try reply.announcement(leaf: SessionIdentity(.mac).boundForTLS(to: macLAN)))
        let extended = try reply.announcement(leaf: leaf)
        XCTAssertLessThanOrEqual(extended.count, 1100)
        let txt = NWTXTRecord(extended).dictionary
        XCTAssertEqual(txt["x"], "leaf1")
        XCTAssertEqual(txt["ticket"], legacy.ticket?.uuidString)
        XCTAssertEqual(Data(base64Encoded: (0..<4).compactMap { txt["c\($0)"] }.joined()), leaf.publicDER)
        XCTAssertNil(Nearby.parse(txt, on: [phoneLAN])) // Unrelated iOS requests ignore it.
    }

    func testRejectOutOfSubnetAndMalformedDiscovery() throws {
        let offer = try Nearby.mac(on: macLAN, identity: SessionIdentity(.mac))
        let tap = try offer.request(from: SessionIdentity(.phone), on: phoneLAN)
        for address in ["127.0.0.1", "::1", "8.8.8.8", "192.168.52.0", "192.168.52.255",
                        "192.168.52.20", "192.168.1.1", "192.168.052.010", "any.local"] {
            var fields = offer.fields
            fields["addr"] = address
            XCTAssertNil(Nearby.parse(fields, on: [phoneLAN]))
        }
        for (key, value) in ["id":"1", "kind":"r", "pk":"ABCD", "v":"2", "ticket":"",
                             "until":"4102444800", "port":"443", "extra":"field"] {
            var fields = tap.fields
            fields[key] = value
            XCTAssertNil(Nearby.parse(fields, on: [macLAN]))
        }
        XCTAssertNil(Nearby.parse(offer.fields, on: []))
    }

    #if os(macOS)
    // Production offer and reply code, with DNS-SD constrained to this Mac.
    // A unique name plus the local-only index isolates this from real devices.
    final class Probe {
        var onRecord: ([String:String]) -> Void = { _ in }
    }
    @MainActor func testLocalOnlyBonjourPublishAndReply() throws {
        let server = NearbyService()
        let phone = try SessionIdentity(.phone), mac = try SessionIdentity(.mac)
        let offer = try Nearby.mac(on: macLAN, identity: mac)
        let tap = try offer.request(from: phone, on: phoneLAN)
        let info = Invitation(address: macLAN.text, port: 50553, mac: mac.fingerprint,
                              phone: phone.fingerprint, deadline: Date().addingTimeInterval(80))
        let ready = try offer.ready(for: tap, invitation: info)
        let probe = Probe()
        let local = UInt32.max // kDNSServiceInterfaceIndexLocalOnly
        var ref: DNSServiceRef?
        defer {
            if let ref { DNSServiceRefDeallocate(ref) }
            server.stop()
            withExtendedLifetime(probe) {}
        }
        let published = expectation(description: "OS registered local-only Mac")
        server.onPublished = { published.fulfill() }
        server.onProblem = { XCTFail("Local-only Bonjour registration failed") }
        try server.register(offer, index: local)
        wait(for: [published], timeout: 4)
        let seen = expectation(description: "Initial offer via OS TXT query")
        let updated = expectation(description: "Pinned response via OS TXT query")
        var initial = false, received = false
        probe.onRecord = { fields in
            if !initial && fields == offer.fields { initial = true; seen.fulfill() }
            if !received && fields == ready.fields { received = true; updated.fulfill() }
        }
        func query(_ id: UUID) throws {
        let name = "NearDesk-\(id.uuidString)._neardesk._udp.local."
        let result = DNSServiceQueryRecord(&ref, 0, local, name, 16, 1,
            { _, flags, _, code, _, _, _, length, bytes, _, context in
                guard code == 0, flags & 2 != 0, let bytes, let context else { return }
                let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
                probe.onRecord(NWTXTRecord(Data(bytes: bytes, count: Int(length))).dictionary)
            }, Unmanaged.passUnretained(probe).toOpaque())
        XCTAssertEqual(result, 0)
        let active = try XCTUnwrap(ref)
        XCTAssertEqual(DNSServiceSetDispatchQueue(active, .main), 0)
        }
        try query(offer.id)
        wait(for: [seen], timeout: 4)
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
        let replied = expectation(description: "OS registered distinct local-only reply")
        server.onPublished = { replied.fulfill() }
        try server.respond(ready)
        wait(for: [replied], timeout: 4)
        try query(XCTUnwrap(tap.ticket))
        wait(for: [updated], timeout: 5)
        XCTAssertThrowsError(try server.respond(ready))
    }
    #endif
}
