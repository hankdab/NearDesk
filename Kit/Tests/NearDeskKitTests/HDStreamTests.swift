#if os(macOS)
import XCTest
import CoreVideo
import CoreGraphics
@testable import NearDeskKit

/// Exercise the production, pinned TLS path at the desktop's 1920 x 1080
/// dimensions without opening a real display, input or network interface.
final class HDStreamTests: XCTestCase {
    private let format = VideoSize(width: 1920, height: 1080, framesPerSecond: 60)

    private func movingDesktop(_ pool: CVPixelBufferPool, tick: Int) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess,
              let buffer = result, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw DeskError.codec
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
            width: format.width, height: format.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { throw DeskError.codec }
        func box(_ rect: CGRect, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
            context.setFillColor(red: r, green: g, blue: b, alpha: 1)
            context.fill(rect)
        }
        box(CGRect(origin: .zero, size: format.size), 0.02, 0.08, 0.14)
        // Scrolling rows plus a moving window. Generate each source frame
        // from scratch so no recycled pixel contents enter the stream.
        for row in -1..<20 {
            let y = row * 62 + (tick * 9) % 62
            box(CGRect(x: 392, y: y, width: 1440, height: 54), 0.08, 0.19, 0.24)
            box(CGRect(x: 424, y: y+16, width: 330 + (row+3)*34, height: 19), 0.54, 0.86, 0.82)
        }
        let x = 620 + Int(448 * sin(Double(tick) / 30))
        box(CGRect(x: x, y: 240, width: 728, height: 500), 0.97, 0.96, 0.90)
        box(CGRect(x: x, y: 708, width: 728, height: 32), 0.06, 0.48, 0.50)
        return buffer
    }

    @MainActor func testFullHDWithMotionThroughAuthenticatedLoopback() throws {
        let attrs: [CFString:Any] = [kCVPixelBufferWidthKey: format.width,
                                     kCVPixelBufferHeightKey: format.height,
                                     kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                     kCVPixelBufferIOSurfacePropertiesKey: [:]]
        var rawPool: CVPixelBufferPool?
        XCTAssertEqual(CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &rawPool), kCVReturnSuccess)
        let pool = try XCTUnwrap(rawPool)
        let mac = try SessionIdentity(.mac), phone = try SessionIdentity(.phone)
        let window = try PairingWindow(identity: mac, phone: phone.fingerprint, local: .loopback)
        let done = expectation(description: "four seconds of full-HD frames")
        var host: HostingSession?
        var viewer: ViewingSession?
        var timer: DispatchSourceTimer?
        var sent = 0, received = 0
        var begin: TimeInterval?
        var elapsed: TimeInterval = 0
        defer { timer?.cancel(); timer = nil; host?.stop(); viewer?.stop(); window.cancel() }
        window.onInvite = { invitation in
            do {
                let session = ViewingSession(peer: try Peer.dial(invitation, identity: phone, local: .loopback))
                viewer = session
                session.onStart = { size, demo in
                    XCTAssertEqual(size, self.format)
                    XCTAssertTrue(demo)
                }
                session.onPicture = { image in
                    if received == 0 {
                        XCTAssertEqual(CVPixelBufferGetWidth(image), self.format.width)
                        XCTAssertEqual(CVPixelBufferGetHeight(image), self.format.height)
                    }
                    received += 1
                }
                session.onControl = { _ in XCTFail("Read-only benchmark") }
                session.start()
            } catch { XCTFail(error.localizedDescription); done.fulfill() }
        }
        window.onAccept = { peer in
            XCTAssertEqual(peer.authenticatedPhone, phone.fingerprint)
            let session = HostingSession(accepted: peer)
            host = session
            session.onFirstPicture = { [weak session] in
                // Send the warm-up picture alone so no pre-existing outbound
                // queue inflates the measured acknowledgement rate.
                begin = ProcessInfo.processInfo.systemUptime
                let pulse = DispatchSource.makeTimerSource(queue: .main)
                let interval = DispatchTimeInterval.nanoseconds(1_000_000_000 / self.format.framesPerSecond)
                pulse.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(300))
                pulse.setEventHandler { [weak session] in
                    if let begin, ProcessInfo.processInfo.systemUptime - begin >= 4 {
                        elapsed = ProcessInfo.processInfo.systemUptime - begin
                        timer?.cancel()
                        done.fulfill()
                        return
                    }
                    do {
                        session?.offer(try self.movingDesktop(pool, tick: sent))
                        sent += 1
                    } catch { timer?.cancel(); XCTFail(error.localizedDescription); done.fulfill() }
                }
                timer = pulse
                pulse.resume()
            }
            session.onRequest = { [weak session] in
                do {
                    try session?.approve(format: self.format, display: CGRect(origin: .zero, size: self.format.size),
                                         demo: true) { _ in XCTFail("No input is allowed") }
                    session?.offer(try self.movingDesktop(pool, tick: 0))
                    sent += 1
                } catch { XCTFail(error.localizedDescription); done.fulfill() }
            }
        }
        try window.start()
        wait(for: [done], timeout: 12)
        let ack = Int(try XCTUnwrap(host).decodedFrames)
        XCTAssertGreaterThanOrEqual(elapsed, 4)
        XCTAssertGreaterThan(ack, 30)
        XCTAssertLessThanOrEqual(ack, received)
        XCTAssertLessThanOrEqual(received, sent)
        XCTAssertLessThanOrEqual(received - ack, format.maximumInFlight)
        let rate = Double(ack-1) / max(0.01, elapsed)
        print(String(format: "Full HD 1920x1080 @60, Mac TLS loopback, synthetic motion, submitted=%d decoded=%d ack=%d, elapsed=%.3fs, mean=%.2f fps",
                     sent, received, ack, elapsed, rate))
    }
}
#endif
