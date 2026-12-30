import XCTest
import Foundation
import CoreVideo
import CoreGraphics
@testable import NearDeskKit

private func picture(_ tone: UInt8, size: VideoSize) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess,
        let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw DeskError.codec }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = CVPixelBufferGetBaseAddress(buffer)!
    for y in 0..<size.height {
        let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
        memset(row, Int32(tone), size.width * 4)
    }
    return buffer
}

private func level(_ buffer: CVPixelBuffer) -> Int {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    return Int(CVPixelBufferGetBaseAddress(buffer)!.load(as: UInt8.self))
}

final class StreamTests: XCTestCase {
    let format = VideoSize(width: 800, height: 500)
    let display = CGRect(x: -1440, y: -200, width: 1440, height: 900)

    func testDisplayMenuWireSizeBoundsAndTokenUniqueness() throws {
        let options = (0..<12).map { i in
            DisplayOption(width: 65535, height: 65535, builtIn: false, main: i == 0)
        }
        XCTAssertTrue(DisplayOption.valid(options))
        XCTAssertFalse(DisplayOption.valid([]))
        XCTAssertFalse(DisplayOption.valid(options + [options[0]]))
        XCTAssertFalse(DisplayOption.valid([options[1], options[1]]))
        XCTAssertFalse(DisplayOption.valid([DisplayOption(width: -1, height: 100, builtIn: true, main: false)]))
        XCTAssertFalse(DisplayOption.valid([options[0], DisplayOption(width: 1800, height: 1200, builtIn: true, main: true)]))
        for signal in [Signal.displayOptions(options), .selectDisplay(options[5].id)] {
            let wire = try Packet.signal(signal).encoded()
            XCTAssertLessThanOrEqual(wire.count, Packet.signalLimit + 5)
            guard case let .signal(result) = try Packet.decode(Data(wire.dropFirst(5)), kind: .signal) else {
                XCTFail("Expected a signal"); return
            }
            XCTAssertEqual(result, signal)
        }
    }

    func testVideoRateRoundTripAndLegacyFallback() throws {
        let old = try JSONDecoder().decode(VideoSize.self, from: Data(#"{"width":800,"height":500}"#.utf8))
        XCTAssertEqual(old.framesPerSecond, 30)
        XCTAssertEqual(old.maximumInFlight, 2)
        let smooth = try VideoSize(fitting: CGSize(width: 1920, height: 1080), framesPerSecond: 60)
        XCTAssertEqual(smooth.timescale, 60)
        XCTAssertEqual(smooth.maximumInFlight, 4)
        let wire = try Packet.signal(.viewing(smooth, demo: false)).encoded()
        guard case let .signal(.viewing(received, demo, legacyRightClick, legacyKeyboard, legacyVoice)) = try Packet.decode(Data(wire.dropFirst(5)), kind: .signal)
        else { return XCTFail("Missing negotiated format") }
        XCTAssertNil(legacyRightClick)
        XCTAssertNil(legacyKeyboard)
        XCTAssertNil(legacyVoice)
        XCTAssertEqual(received, smooth)
        XCTAssertFalse(demo)
        for bad in [0, -1, 120, Int.max] {
            let format = VideoSize(width: 1280, height: 800, framesPerSecond: bad)
            XCTAssertFalse(format.isValid)
            XCTAssertThrowsError(try ScreenDecoder(format))
            XCTAssertThrowsError(try FrameSender(format))
        }
    }

    func testRealSizeAndGlobalOrigin() throws {
        XCTAssertEqual(try VideoSize(fitting: CGSize(width: 2560, height: 1600)), VideoSize(width: 1920, height: 1200))
        XCTAssertEqual(try VideoSize(fitting: CGSize(width: 1440, height: 2560)), VideoSize(width: 1080, height: 1920))
        XCTAssertEqual(format.position(x: 0, y: 0, display: display), CGPoint(x: -1440, y: -200))
        XCTAssertEqual(format.position(x: 799, y: 499, display: display), CGPoint(x: -1, y: 699))
        XCTAssertNil(format.position(x: 800, y: 500, display: display))
        XCTAssertNil(format.position(x: -1, y: 32, display: display))
        XCTAssertThrowsError(try ScreenDecoder(VideoSize(width: 65536, height: 65536)))
    }

    func testKeyboardCommitsRespectUnicodeAndPacketLimit() throws {
        let message = String(repeating: "中文⌨️你好a👨‍👩‍👧‍👦e\u{301} ", count: 15)
        let chunks = try XCTUnwrap(KeyboardInput.committed(message))
        XCTAssertGreaterThan(chunks.count, 1)
        var actual = ""
        for chunk in chunks {
            guard case .text(let value) = chunk else { return XCTFail() }
            XCTAssertLessThanOrEqual(value.utf16.count, 20)
            XCTAssertTrue(chunk.isValid)
            let signal = Signal.keyboard(UUID(), chunk)
            let bytes = try Packet.signal(signal).encoded()
            guard case let .signal(copy) = try Packet.decode(Data(bytes.dropFirst(5)), kind: .signal) else { return XCTFail() }
            XCTAssertEqual(copy, signal)
            actual += value
        }
        XCTAssertEqual(Array(actual.utf16), Array(message.utf16))
        for bad in ["", "a\nb", "a\t", "a\u{1b}", "a\u{0}", "a\u{2028}b",
                    String(repeating: "A", count: 2049), "e" + String(repeating: "\u{301}", count: 30)] {
            XCTAssertNil(KeyboardInput.committed(bad))
        }
    }

    func testKeyboardPermissionDragAndStaleGrant() {
        var events: [LocalPointer] = []
        let gate = ControlGate(format: format, display: display) { events.append($0) }
        XCTAssertFalse(gate.type(.text("before"), grant: UUID()))
        let id = gate.enableLocally()
        XCTAssertFalse(gate.type(.text("a\n"), grant: id))
        XCTAssertFalse(gate.type(.text(String(repeating: "A",count: 21)), grant: id))
        XCTAssertTrue(gate.type(.text("键盘"), grant: id))
        XCTAssertTrue(gate.type(.backspace, grant: id))
        XCTAssertTrue(gate.type(.enter, grant: id))
        XCTAssertTrue(gate.apply(.down(0,0), grant: id))
        XCTAssertFalse(gate.type(.text("held"), grant: id))
        gate.revoke()
        XCTAssertFalse(gate.type(.enter, grant: id))
        _ = gate.enableLocally()
        XCTAssertFalse(gate.type(.backspace, grant: id))
        XCTAssertEqual(events, [.keyboard(.text("键盘")), .keyboard(.backspace), .keyboard(.enter), .down(display.origin), .up(display.origin)])
    }

    func testNewKeyboardOfferIsCompatibleWith092() throws {
        enum Previous: Codable, Equatable { case viewing(VideoSize, demo: Bool, rightClick: Bool?) }
        let old = Previous.viewing(format, demo: false, rightClick: true)
        let newer = Signal.viewing(format, demo: false, rightClick: true, keyboard: true)
        let encode = JSONEncoder(), decode = JSONDecoder()
        XCTAssertEqual(try decode.decode(Previous.self, from: encode.encode(newer)), old)
        XCTAssertEqual(try decode.decode(Signal.self, from: encode.encode(old)), .viewing(format, demo: false, rightClick: true))
    }

    func testRightClickRequiresGrantAndNoDrag() {
        var events: [LocalPointer] = []
        let gate = ControlGate(format: format, display: display) { events.append($0) }
        XCTAssertFalse(gate.apply(.rightClick, grant: UUID()))
        let id = gate.enableLocally()
        XCTAssertTrue(gate.apply(.hover(0, 0), grant: id))
        XCTAssertTrue(gate.apply(.rightClick, grant: id))
        XCTAssertFalse(gate.held)
        XCTAssertTrue(gate.apply(.down(0, 0), grant: id))
        XCTAssertFalse(gate.apply(.rightClick, grant: id))
        gate.revoke()
        XCTAssertFalse(gate.apply(.rightClick, grant: id))
        _ = gate.enableLocally()
        XCTAssertFalse(gate.apply(.rightClick, grant: id))
        XCTAssertEqual(events, [.hover(display.origin), .rightClick(display.origin), .down(display.origin), .up(display.origin)])
    }

    func testRightClickCapabilityIsOptionalOnTheWire() throws {
        enum OldSignal: Codable, Equatable { case viewing(VideoSize, demo: Bool) }
        let old = OldSignal.viewing(format, demo: true)
        let new = Signal.viewing(format, demo: true, rightClick: true)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(OldSignal.self, from: encoder.encode(new)), old)
        XCTAssertEqual(try decoder.decode(Signal.self, from: encoder.encode(old)), .viewing(format, demo: true))
        let command = Signal.pointer(UUID(), .rightClick)
        XCTAssertEqual(try decoder.decode(Signal.self, from: encoder.encode(command)), command)
    }

    func testMotionBurstKeepsLastDragBeforeSingleRelease() {
        var outbox = PointerOutbox()
        var writes = outbox.submit(.down(2, 2))
        for i in 0..<5000 { writes += outbox.submit(.drag(i % 512, i % 256)) }
        XCTAssertEqual(writes, [.down(2, 2), .drag(0, 0)])
        XCTAssertEqual(outbox.inFlight, 2)
        writes += outbox.submit(.up)
        XCTAssertEqual(writes, [.down(2, 2), .drag(0, 0), .drag(4999 % 512, 4999 % 256), .up])
        for _ in writes { XCTAssertNil(outbox.sent()) }
        XCTAssertEqual(outbox.inFlight, 0)
    }

    func testMotionPressureDrainsAndPreservesDiscreteActions() {
        var outbox = PointerOutbox()
        XCTAssertEqual(outbox.submit(.hover(1, 2)), [.hover(1, 2)])
        XCTAssertEqual(outbox.submit(.hover(3, 4)), [.hover(3, 4)])
        XCTAssertTrue(outbox.submit(.hover(5, 6)).isEmpty)
        XCTAssertTrue(outbox.submit(.hover(7, 8)).isEmpty)
        XCTAssertEqual(outbox.sent(), .hover(7, 8))
        XCTAssertTrue(outbox.submit(.hover(9, 9)).isEmpty)
        XCTAssertEqual(outbox.submit(.rightClick), [.hover(9, 9), .rightClick])
        XCTAssertEqual(outbox.submit(.wheel(-12)), [.wheel(-12)])
        XCTAssertTrue(outbox.submit(.hover(11, 11)).isEmpty)
        XCTAssertEqual(outbox.flush(), .hover(11, 11)) // before keyboard
        XCTAssertTrue(outbox.submit(.hover(12, 12)).isEmpty)
        outbox = PointerOutbox() // revoked
        XCTAssertNil(outbox.sent())
        XCTAssertNil(outbox.flush())
        XCTAssertEqual(outbox.submit(.hover(1, 1)), [.hover(1, 1)])
    }

    func testCleanupAndStaleGrant() {
        var events: [LocalPointer] = []
        let gate = ControlGate(format: format, display: display) { events.append($0) }
        XCTAssertFalse(gate.apply(.down(0,0), grant: UUID()))
        let old = gate.enableLocally()
        XCTAssertFalse(gate.apply(.drag(53, 50), grant: old))
        XCTAssertTrue(gate.apply(.down(0, 0), grant: old))
        XCTAssertFalse(gate.apply(.down(100, 100), grant: old))
        XCTAssertTrue(gate.apply(.drag(799, 499), grant: old))
        gate.revoke()
        gate.revoke()
        let new = gate.enableLocally()
        XCTAssertNotEqual(old, new)
        XCTAssertFalse(gate.apply(.down(200, 100), grant: old))
        XCTAssertFalse(gate.apply(.wheel(361), grant: new))
        XCTAssertEqual(events, [.down(display.origin), .drag(CGPoint(x: -1, y: 699)), .up(CGPoint(x: -1, y: 699))])
    }

    func testBoundedPacketsAndUnexpectedVideo() throws {
        for header in [[UInt8](arrayLiteral: 0,0,0,0,1), [1,0,0,0,0], [1,0,1,0,0], [2,255,255,255,255]] {
            XCTAssertThrowsError(try Packet.header(Data(header)))
        }
        XCTAssertThrowsError(try Packet.decode(Data([0,0,0,1,0,0,0,0,1]), kind: .video))
        let encoder = try ScreenEncoder(format)
        let got = expectation(description: "encoder returned")
        var encoded: VideoFrame?
        try encoder.submit(picture(102, size: format), sequence: 0) { image in
            encoded = image
            got.fulfill()
        }
        wait(for: [got], timeout: 5)
        let frame = try XCTUnwrap(encoded)
        let wrongSize = try ScreenDecoder(VideoSize(width: 640, height: 360))
        XCTAssertThrowsError(try wrongSize.decode(frame))
        let decoder = try ScreenDecoder(format)
        _ = try decoder.decode(frame)
        XCTAssertThrowsError(try decoder.decode(frame))
    }

    func testLatestUnderBackPressure() throws {
        let sender = try FrameSender(format)
        defer { sender.stop() }
        let decoder = try ScreenDecoder(format)
        let complete = expectation(description: "only newest unencoded picture survives")
        sender.onFailure = { XCTFail(); complete.fulfill() }
        var levels = [Int]()
        sender.onFrame = { [weak sender] frame in
            do {
                levels.append(level(try decoder.decode(frame)))
                if frame.sequence == 0 { sender?.offer(try picture(80, size: self.format)) }
                if frame.sequence == 1 {
                    for value: UInt8 in [110, 140, 170, 220] { sender?.offer(try picture(value, size: self.format)) }
                    XCTAssertThrowsError(try sender?.acknowledge(1))
                    try sender?.acknowledge(0)
                }
                if frame.sequence == 2 { complete.fulfill() }
            } catch { XCTFail(error.localizedDescription); complete.fulfill() }
        }
        sender.offer(try picture(40, size: format))
        wait(for: [complete], timeout: 6)
        XCTAssertEqual(levels.count, 3)
        for (a,b) in zip(levels, [40,80,220]) { XCTAssertLessThan(abs(a-b), 16) }
    }

    func testAuthenticatedStreamAndReleaseOnDisconnect() throws {
        let phone = try SessionIdentity(.phone)
        let mac = try SessionIdentity(.mac)
        let window = try PairingWindow(identity: mac, phone: phone.fingerprint, local: .loopback)
        var host: HostingSession?
        var client: ViewingSession?
        var channel: Peer?
        var frames = 0
        var events: [LocalPointer] = []
        let done = expectation(description: "input released on EOF")
        defer { window.cancel(); host?.stop(); client?.stop() }
        window.onInvite = { invitation in
            do {
                let peer = try Peer.dial(invitation, identity: phone, local: .loopback)
                channel = peer
                let view = ViewingSession(peer: peer)
                client = view
                view.onStart = { size, demo in
                    XCTAssertEqual(size, self.format)
                    XCTAssertTrue(demo)
                    XCTAssertTrue(view.supportsRightClick)
                    XCTAssertTrue(view.supportsKeyboard)
                    XCTAssertFalse(view.supportsVoice)
                    XCTAssertNil(view.keyboardSender())
                    peer.send(.keyboard(UUID(), .text("no grant")))
                    view.send(.rightClick)
                    view.send(.down(40, 40))
                    // Bypass the UI to verify the host also rejects input before consent.
                    peer.send(.pointer(UUID(), .down(20,20)))
                }
                view.onPicture = { image in
                    XCTAssertEqual(CVPixelBufferGetWidth(image), self.format.width)
                    XCTAssertEqual(CVPixelBufferGetHeight(image), self.format.height)
                    XCTAssertLessThan(abs(level(image) - (frames % 2 == 0 ? 42 : 205)), 16)
                    frames += 1
                    if frames < 36 {
                        do { host?.offer(try picture(frames % 2 == 0 ? 42 : 205, size: self.format)) }
                        catch { XCTFail(error.localizedDescription) }
                    } else { host?.setControl(true) }
                }
                view.onControl = { enabled in
                    XCTAssertTrue(enabled)
                    XCTAssertTrue(events.isEmpty)
                    let type = view.keyboardSender()
                    XCTAssertNotNil(type)
                    type?(.text("你好 Duo🙂"))
                    type?(.backspace)
                    type?(.enter)
                    view.send(.hover(0, 0))
                    view.send(.wheel(12))
                    view.send(.rightClick)
                    view.send(.down(0,0))
                    view.send(.drag(799,499))
                }
                view.start()
            } catch { XCTFail(error.localizedDescription) }
        }
        window.onAccept = { peer in
            let session = HostingSession(accepted: peer)
            host = session
            session.onRequest = { [weak session] in
                do {
                    try session?.approve(format: self.format, display: self.display, demo: true) { event in
                        events.append(event)
                        if case .drag = event { channel?.stop() }
                    }
                    session?.setControl(true)
                    XCTAssertEqual(session?.hasControl, false)
                    session?.offer(try picture(42, size: self.format))
                } catch { XCTFail(error.localizedDescription) }
            }
            session.onClose = { _ in done.fulfill() }
        }
        try window.start()
        wait(for: [done], timeout: 12)
        XCTAssertEqual(frames, 36)
        XCTAssertEqual(events, [.keyboard(.text("你好 Duo🙂")), .keyboard(.backspace), .keyboard(.enter),
                                .hover(display.origin), .wheel(12, display.origin), .rightClick(display.origin), .down(display.origin),
                                .drag(CGPoint(x: -1, y: 699)), .up(CGPoint(x: -1, y: 699))])
    }
}
