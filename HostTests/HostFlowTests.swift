import AppKit
import SwiftUI
import XCTest
import Vision
import CoreVideo
import Security
@testable import NearDeskKit

final class VoiceRingTests: XCTestCase {
    func testJitterPrefillRearmsAfterUnderflowAndDiscardsOnStop() {
        let ring = VoiceRing(capacity: 10, prefill: 4)
        func push(_ values: [Float]) {
            values.withUnsafeBufferPointer { ring.push($0.baseAddress!, count: values.count) }
        }
        func read() -> [Float] {
            var left = Array(repeating: Float.nan, count: 2), right = left
            ring.render(left: &left, right: &right, frames: 2)
            XCTAssertEqual(left, right)
            return left
        }
        push([1, 2])
        XCTAssertEqual(read(), [0, 0])
        XCTAssertEqual(ring.counters.queued, 2)
        push([3, 4])
        XCTAssertEqual(read(), [1, 2])
        XCTAssertEqual(read(), [3, 4])
        XCTAssertEqual(read(), [0, 0])
        XCTAssertEqual(ring.underruns, 1)
        push([5, 6])
        XCTAssertEqual(read(), [0, 0])
        push([7, 8])
        XCTAssertEqual(read(), [5, 6])
        ring.close()
        XCTAssertEqual(read(), [0, 0])
        XCTAssertEqual(ring.counters.queued, 0)
    }

    func testNewestSamplesStereoSilenceAndShutdown() {
        let ring = VoiceRing(capacity: 4)
        func write(_ values: [Float]) {
            values.withUnsafeBufferPointer { ring.push($0.baseAddress!, count: values.count) }
        }
        func read(_ count: Int) -> [Float] {
            var left = Array(repeating: Float.nan, count: count), right = left
            ring.render(left: &left, right: &right, frames: count)
            XCTAssertEqual(left, right)
            return left
        }
        XCTAssertEqual(read(2), [0, 0])
        XCTAssertEqual(ring.drains, 0)
        write([1, 2, 3])
        XCTAssertEqual(read(1), [1])
        write([4, 5, 6])
        XCTAssertEqual(read(5), [3, 4, 5, 6, 0])
        XCTAssertEqual(ring.drains, 2)
        write([7, 8])
        ring.close()
        ring.close()
        write([9])
        XCTAssertEqual(read(3), [0, 0, 0])
        XCTAssertEqual(ring.drains, 2)
    }

    func testActualConverterWithOfflineMonoToneAtBothRates() throws {
        let silence = Data(repeating: 0, count: VoicePCM.bytes)
        XCTAssertThrowsError(try VoiceResampler(rate: 96_000))
        for rate in [44_100, 48_000] {
            let converter = try VoiceResampler(rate: Double(rate))
            defer { converter.clear() }
            XCTAssertFalse(converter.convert(Data(silence.dropFirst())) { _, _ in
                XCTFail("short input was consumed")
                return true
            })
            var tone = Data(capacity: VoicePCM.bytes)
            for i in 0..<VoicePCM.samples {
                // 20 cycles of 1 kHz, half scale at 16 kHz; repeats seamlessly.
                let sample = Int((16384 * sin(2 * Double.pi * Double(i) / 16)).rounded())
                tone.append(UInt8(truncatingIfNeeded: sample))
                tone.append(UInt8(truncatingIfNeeded: sample >> 8))
            }
            let ring = VoiceRing(capacity: rate / 10)
            var output = [Float]()
            for _ in 0..<50 {
                XCTAssertTrue(converter.convert(tone) { samples, count in
                    guard count <= rate / 10 else { return false }
                    ring.push(samples, count: count)
                    var left = Array(repeating: Float.zero, count: count)
                    var right = left
                    ring.render(left: &left, right: &right, frames: count)
                    XCTAssertEqual(left, right)
                    output += left
                    return true
                })
            }
            // Allow up to one block for the system resampler's startup latency.
            XCTAssertLessThanOrEqual(abs(rate - output.count), rate / 50)
            XCTAssertEqual(ring.counters.consumed, UInt64(output.count))
            XCTAssertEqual(ring.counters.dropped, 0)
            XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
            let stable = output.dropFirst(rate / 10)
            guard !stable.isEmpty else { XCTFail("no samples"); continue }
            let energy = stable.reduce(0.0) { $0 + Double($1 * $1) }
            XCTAssertEqual(sqrt(energy / Double(stable.count)), 0.354, accuracy: 0.03)
            let crossings = zip(stable, stable.dropFirst()).filter { $0.0 <= 0 && $0.1 > 0 }.count
            XCTAssertEqual(Double(crossings * rate) / Double(stable.count), 1000, accuracy: 4)
            ring.close()
            let next = try VoiceResampler(rate: Double(rate))
            XCTAssertTrue(next.convert(silence) { samples, count in
                UnsafeBufferPointer(start: samples, count: count).allSatisfy { $0 == 0 }
            })
            next.clear()
        }
    }

    func testRenderCountsExcludeInsertedZerosAndTrackOverflow() {
        let ring = VoiceRing(capacity: 4)
        var left = Array(repeating: Float.nan, count: 8)
        var right = left
        ring.render(left: &left, right: &right, frames: 8)
        XCTAssertEqual(ring.counters, .init(consumed: 0, dropped: 0, queued: 0))
        let data: [Float] = [0, 1, 0.5, -0.5]
        data.withUnsafeBufferPointer { ring.push($0.baseAddress!, count: 4) }
        ring.render(left: &left, right: &right, frames: 1)
        XCTAssertEqual(ring.counters, .init(consumed: 1, dropped: 0, queued: 3))
        data.withUnsafeBufferPointer { ring.push($0.baseAddress!, count: 4) }
        XCTAssertEqual(ring.counters, .init(consumed: 1, dropped: 3, queued: 4))
        ring.render(left: &left, right: &right, frames: 8)
        XCTAssertEqual(left, data + [0, 0, 0, 0])
        XCTAssertEqual(left, right)
        ring.close()
        ring.render(left: &left, right: &right, frames: 8)
        XCTAssertEqual(ring.counters, .init(consumed: 5, dropped: 3, queued: 0))
        XCTAssertEqual(left, Array(repeating: 0, count: 8))
    }

    func testDevicePreflightRejectsMissingAmbiguousOrSharedOutput() {
        func check(_ target: UInt32?, _ rate: Double?, _ output: UInt32?, _ effects: UInt32?) -> VoiceDevice.Readiness {
            VoiceDevice.check(target: target, rate: rate, output: output, effects: effects)
        }
        XCTAssertTrue(VoiceDevice.missingDeviceHint(driverFolderVisible: true).contains("勿重复安装"))
        XCTAssertTrue(VoiceDevice.missingDeviceHint(driverFolderVisible: false).contains("未见"))
        XCTAssertEqual(check(nil, 48000, 1, 1), .absent)
        XCTAssertEqual(check(0, 48000, 1, 1), .absent)
        XCTAssertEqual(check(7, nil, 1, 1), .unknown)
        XCTAssertEqual(check(7, 48000, nil, 1), .unknown)
        XCTAssertEqual(check(7, 48000, 1, 0), .unknown)
        XCTAssertEqual(check(7, 48000, 7, 1), .conflict)
        XCTAssertEqual(check(7, 48000, 1, 7), .conflict)
        XCTAssertEqual(check(7, 96000, 1, 2), .format)
        XCTAssertEqual(check(7, .nan, 1, 2), .format)
        XCTAssertEqual(check(7, 44100, 1, 2), .ready(44100))
        XCTAssertEqual(check(7, 48000, 1, 1), .ready(48000))
    }

    func testProcessEvidenceDoesNotAssumeCurrentDefaultOrHelperIsSkydive() {
        typealias Item = SkydiveRoute.Observation
        func verify(_ items: [Item], _ target: UInt32? = 7) -> SkydiveRoute.Result {
            SkydiveRoute.classify(items, target: target, system: 8)
        }
        let usb = Item(role: .main, activity: .active([8]))
        let main = Item(role: .main, activity: .active([7]))
        let helper = Item(role: .helper, activity: .active([7]))
        let idle = Item(role: .main, activity: .idle)
        let unknown = Item(role: .helper, activity: .unknown)
        XCTAssertEqual(verify([]), .absent)
        XCTAssertEqual(verify([idle]), .idle)
        XCTAssertEqual(verify([main, unknown]), .unknown)
        XCTAssertEqual(verify([main, main]), .ambiguous)
        XCTAssertEqual(SkydiveRoute.describe(.main, in: [main, unknown], target: 7, system: 8), "2ch")
        XCTAssertEqual(SkydiveRoute.describe(.helper, in: [main, unknown], target: 7, system: 8), "未知")
        XCTAssertEqual(SkydiveRoute.describe(.main, in: [main], target: 7, system: 7), "2ch（默认）")
        XCTAssertEqual(SkydiveRoute.describe(.helper, in: [main], target: 7, system: 7), "未发现")
        XCTAssertEqual(SkydiveRoute.describe(.main, in: [usb], target: nil, system: 8), "当前系统输入")
        XCTAssertEqual(verify([Item(role: .main, activity: .active([]))]), .unknown)
        XCTAssertEqual(verify([Item(role: .main, activity: .active([0]))]), .unknown)
        XCTAssertEqual(verify([helper]), .helper)
        XCTAssertEqual(verify([idle, helper]), .helper)
        XCTAssertEqual(verify([usb, helper]), .ambiguous)
        XCTAssertEqual(verify([Item(role: .main, activity: .active([7, 8]))]), .ambiguous)
        XCTAssertEqual(verify([main, helper]), .target)
        XCTAssertEqual(verify([main]), .target)
        XCTAssertEqual(verify([usb]), .other)
        XCTAssertEqual(verify([usb], nil), .systemInput)
        XCTAssertEqual(verify([main], nil), .unclassified)
        XCTAssertEqual(SkydiveRoute.defaultMatch([idle], system: 7), "")
        XCTAssertTrue(SkydiveRoute.defaultMatch([usb], system: 8).contains("一致"))
        XCTAssertTrue(SkydiveRoute.defaultMatch([main], system: 8).contains("不同"))
    }

    func testLocalDiagnosticsRejectMissingAndHostPostedEvents() {
        let marker = HostLocalAction.postedMarker
        XCTAssertFalse(HostLocalAction.permits(source: nil, userData: 0, host: 54))
        XCTAssertFalse(HostLocalAction.permits(source: 0, userData: nil, host: 54))
        XCTAssertFalse(HostLocalAction.permits(source: 54, userData: 0, host: 54))
        XCTAssertFalse(HostLocalAction.permits(source: 0, userData: marker, host: 54))
        XCTAssertFalse(HostLocalAction.permits(source: -1, userData: 0, host: 54))
        XCTAssertTrue(HostLocalAction.permits(source: 0, userData: 0, host: 54))
    }

    func testVoiceRequiresEveryLiveControlCondition() {
        for flags in 0..<32 {
            let result = HostModel.permitsVoice(watching: flags & 1 != 0, demo: flags & 2 != 0,
                controlling: flags & 4 != 0, liveGrant: flags & 8 != 0, rememberedPeer: flags & 16 != 0)
            XCTAssertEqual(result, flags == 29)
        }
    }

    func testIdleHostNeverApprovesAudio() {
        let model = HostModel()
        model.stopVoice()
        XCTAssertEqual(model.voicePhase, .off)
        XCTAssertNil(model.voiceRequest)
        XCTAssertEqual(model.voiceLevel, 0)
        XCTAssertFalse(model.hasActivity)
        XCTAssertFalse(model.controlling)
    }
}

final class HostFlowTests: XCTestCase {
    @MainActor func testAccessibilityToggleIsNotAControlGrant() {
        var permitted = false
        var general = false
        var prompts = 0
        let access = ControlAccess(canPost: { permitted }, accessibility: { general }, ask: { prompts += 1 })
        let model = HostModel(access: access,
            screenAccess: ScreenAccess(allowed: { false }, request: { XCTFail("unexpected request") }, displays: { [] }))
        model.checkPermission()
        XCTAssertEqual(model.permission, .needsPermission)
        XCTAssertEqual(prompts, 0)
        model.requestPermission()
        XCTAssertEqual(prompts, 1)
        general = true
        model.checkPermission()
        XCTAssertEqual(model.permission, .needsRestart)
        model.enableControl()
        XCTAssertFalse(model.controlling)
        permitted = true
        model.checkPermission()
        XCTAssertEqual(model.permission, .ready)
        XCTAssertFalse(model.permissionRequested)
        XCTAssertFalse(model.controlling)
        XCTAssertFalse(model.busy)
        model.requestPermission()
        XCTAssertEqual(prompts, 1)
        permitted = false
        model.checkPermission()
        XCTAssertEqual(model.permission, .needsRestart)
        XCTAssertFalse(model.controlling)
    }

    func testMenuBarLifetimeStopsOnLockSleepLogoutAndQuit() {
        var state = HostAvailability()
        XCTAssertFalse(state.available)
        XCTAssertEqual(state.accept(.launch), true)
        XCTAssertNil(state.accept(.launch))
        XCTAssertEqual(state.accept(.lock), false)
        XCTAssertNil(state.accept(.sleep))
        XCTAssertNil(state.accept(.wake))
        XCTAssertFalse(state.available)
        XCTAssertEqual(state.accept(.unlock), true)
        XCTAssertEqual(state.accept(.sleep), false)
        XCTAssertNil(state.accept(.resign))
        XCTAssertNil(state.accept(.wake))
        XCTAssertEqual(state.accept(.resume), true)
        XCTAssertEqual(state.accept(.quit), false)
        XCTAssertNil(state.accept(.wake))
        XCTAssertNil(state.accept(.unlock))
        XCTAssertFalse(state.available)
    }

    @MainActor func testLastWindowDoesNotQuitOrTriggerAConnection() {
        let delegate = HostDelegate()
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        XCTAssertFalse(delegate.model.hasActivity)
        XCTAssertFalse(delegate.model.controlling)
        XCTAssertNotNil(NSImage(systemSymbolName: delegate.model.menuIcon, accessibilityDescription: nil))
    }

    func testNativeKeyboardPairsWithoutPosting() throws {
        for input in [KeyboardInput.text("你好Duo🙂"), .text("👨‍👩‍👧‍👦"), .text(String(repeating: "中", count: 20)),
                      .backspace, .enter] {
            let pair = try XCTUnwrap(LocalKeyboard.events(for: input))
            XCTAssertEqual(pair.map(\.type), [.keyDown, .keyUp])
            for event in pair {
                XCTAssertEqual(event.flags.rawValue, 0)
                switch input {
                case .text(let value):
                    var actual = 0
                    var units = [UniChar](repeating: 0, count: 64)
                    event.keyboardGetUnicodeString(maxStringLength: 64, actualStringLength: &actual, unicodeString: &units)
                    XCTAssertEqual(Array(units.prefix(actual)), Array(value.utf16))
                case .backspace: XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), 0x33)
                case .enter: XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), 0x24)
                }
            }
        }
        XCTAssertNil(LocalKeyboard.events(for: .text("invalid\n")))
    }

    func testRightClickBuildsOneNativePairWithoutPosting() throws {
        let display = CGRect(x: -1000, y: 70, width: 1000, height: 600)
        let point = CGPoint(x: -88, y: 100)
        let events = try XCTUnwrap(LocalMouse.rightClickEvents(at: point, in: display))
        XCTAssertEqual(events.map(\.type), [.rightMouseDown, .rightMouseUp])
        for event in events {
            XCTAssertEqual(event.location, point)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventButtonNumber), 1)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 1)
            XCTAssertEqual(event.flags.rawValue, 0)
        }
        XCTAssertNil(LocalMouse.rightClickEvents(at: .zero, in: display))
        var clicks = ClickSequence()
        _ = clicks.update(.down(point), now: 0.01, interval: 0.5)
        _ = clicks.update(.up(point), now: 0.02, interval: 0.5)
        _ = clicks.update(.rightClick(point), now: 0.08, interval: 0.5)
        XCTAssertEqual(clicks.update(.down(point), now: 0.12, interval: 0.5), 1)
    }

    func testDoubleClickAndDragBoundary() {
        var clicks = ClickSequence()
        let a = CGPoint(x: 45, y: 66)
        let b = CGPoint(x: 46, y: 67)
        func apply(_ command: LocalPointer, _ time: Double) -> Int64 {
            clicks.update(command, now: time, interval: 0.4)
        }
        XCTAssertEqual(apply(.down(a), 0), 1)
        XCTAssertEqual(apply(.up(a), 0.03), 1)
        XCTAssertEqual(apply(.down(b), 0.18), 2)
        XCTAssertEqual(apply(.up(b), 0.21), 2)
        XCTAssertEqual(apply(.down(.zero), 0.29), 1)
        _ = apply(.drag(a), 0.34)
        _ = apply(.up(a), 0.42)
        XCTAssertEqual(apply(.down(a), 0.5), 1)
        _ = apply(.up(a), 0.7)
        XCTAssertEqual(apply(.down(a), 1.4), 1)
    }

    @MainActor func testGeneratedQRIsReadable() throws {
        let phone = try SessionIdentity(.phone)
        let mac = try SessionIdentity(.mac)
        let text = Invitation(address: "192.168.1.12", port: 59862, mac: mac.fingerprint, phone: phone.fingerprint,
                              deadline: Date().addingTimeInterval(90)).text
        let image = try XCTUnwrap(HostView.qr(text))
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let decoded = try XCTUnwrap(request.results?.first?.payloadStringValue)
        let parsed = try Invitation(text: decoded, for: phone)
        XCTAssertEqual(decoded, text)
        XCTAssertEqual(parsed.mac, mac.fingerprint)
        XCTAssertEqual(parsed.phone, phone.fingerprint)
    }

    @MainActor func testHostRefusal() throws { try runHost(refuse: true) }
    @MainActor func testHostDemoControlAndRevoke() throws { try runHost(refuse: false) }

    @MainActor private func runHost(refuse: Bool) throws {
        let model = HostModel(consoleReady: { true })
        model.frameRate = 60
        XCTAssertFalse(model.busy)
        XCTAssertFalse(model.canCreate)
        model.phoneKey = "incomplete"
        XCTAssertFalse(model.canCreate)
        model.create()
        XCTAssertFalse(model.busy)
        model.enableControl()
        XCTAssertFalse(model.controlling)
        let mac = try SessionIdentity(.mac)
        let phone = try SessionIdentity(.phone)
        let window = try PairingWindow(identity: mac, phone: phone.fingerprint, local: .loopback)
        var viewer: ViewingSession?
        let request = expectation(description: "Mac visibly awaits confirmation")
        let close = expectation(description: "viewer closed")
        let first = refuse ? nil : expectation(description: "decoded synthetic desktop")
        let allowed = refuse ? nil : expectation(description: "authorized")
        let revoked = refuse ? nil : expectation(description: "revoked")
        var rejected = false
        var count = 0
        var observedControl = false
        var observers: [Any] = []
        let observe = model.$stage.sink { stage in
            if stage == .pending { request.fulfill() }
            if stage == .watching { first?.fulfill() }
        }
        observers.append(observe)
        defer {
            window.cancel()
            model.stop()
            viewer?.stop()
            withExtendedLifetime(observers) {}
        }
        window.onInvite = { invitation in
            do {
                let peer = try Peer.dial(invitation, identity: phone, local: .loopback)
                let client = ViewingSession(peer: peer)
                viewer = client
                client.onDecline = { rejected = true }
                client.onStart = { size, demo in
                    XCTAssertTrue(demo)
                    XCTAssertEqual(size, VideoSize(width: 1280, height: 800, framesPerSecond: 60))
                }
                client.onPicture = { picture in
                    XCTAssertEqual(CVPixelBufferGetWidth(picture), 1280)
                    count += 1
                }
                client.onControl = { enabled in
                    if enabled {
                        observedControl = true
                        allowed?.fulfill()
                    } else { revoked?.fulfill() }
                }
                client.onClose = { _ in close.fulfill() }
                client.start()
            } catch { XCTFail(error.localizedDescription) }
        }
        window.onAccept = { peer in model.accepted(peer) }
        try window.start()
        wait(for: [request], timeout: 5)
        XCTAssertEqual(count, 0)
        model.enableControl()
        XCTAssertFalse(model.controlling)
        if refuse {
            model.reject()
        } else {
            model.approveDemo()
            wait(for: [first!], timeout: 7)
            XCTAssertEqual(model.stage, .watching)
            XCTAssertFalse(model.controlling)
            XCTAssertFalse(observedControl)
            XCTAssertGreaterThan(count, 0)
            model.enableControl()
            wait(for: [allowed!], timeout: 3)
            XCTAssertTrue(model.controlling)
            viewer?.send(.down(330, 360))
            viewer?.send(.drag(450, 420))
            model.disableControl()
            wait(for: [revoked!], timeout: 3)
            XCTAssertFalse(model.controlling)
            model.stop()
        }
        wait(for: [close], timeout: 5)
        XCTAssertEqual(rejected, refuse)
        XCTAssertFalse(model.busy)
        XCTAssertFalse(model.controlling)
        XCTAssertFalse(model.demo)
        XCTAssertNil(model.invite)
        XCTAssertEqual(model.phoneKey, "")
        if refuse { XCTAssertEqual(count, 0) }
    }
}


// This fixture injects only a synthetic renderer and pointer recorder. It
// cannot select a system display, prompt for consent, or post a CGEvent.
private final class FixtureScreen: DisplaySource {
    var onSelection: () -> Void = {}
    var onImage: (CVPixelBuffer) -> Void = { _ in }
    var onStop: (String) -> Void = { _ in }
    var choice: ChosenDisplay?
    var validGeometry = true
    var selections = 0, captures = 0, pauses = 0, stops = 0
    private var demo: DemoSource?

    func select(_ display: ChosenDisplay) {
        selections += 1
        choice = display
        onSelection()
    }

    func start(_ format: VideoSize) throws {
        XCTAssertNotNil(choice)
        XCTAssertNil(demo)
        let generator = DemoSource(framesPerSecond: format.framesPerSecond)
        XCTAssertEqual(generator.size, format)
        captures += 1
        demo = generator
        generator.onImage = { [weak self] frame in self?.onImage(frame) }
        generator.start()
    }

    #if NEARDESK_DURATION_TEST
    func holdStill() { demo?.stop() }
    #endif

    func pause() {
        demo?.stop()
        demo = nil
        onImage = { _ in }
        pauses += 1
    }

    func stop() {
        pause()
        stops += 1
        choice = nil
    }
}

private final class FixturePointer: DisplayPointer {
    var valid = true
    var events: [LocalPointer] = []
    var received: (LocalPointer) -> Void = { _ in }
    func post(_ input: LocalPointer) -> Bool {
        events.append(input)
        received(input)
        return true
    }
    func resetClicks() {}
}

final class DirectSessionTests: XCTestCase {
    private final class Fixture {
        private final class Storage { var value: Data? }
        final class Layout {
            var allowed = true
            var mouse = true
            var unlocked = true
            var prompts = 0
            var displays = [ChosenDisplay(bounds: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                          id: 101, builtIn: true, main: true)]
        }
        let layout = Layout()
        let screen = FixtureScreen()
        let pointer = FixturePointer()
        let mac: SessionIdentity
        let phone: SessionIdentity
        private(set) var host: HostModel!
        let saved: SavedDevice
        let book: DeviceBook

        init(permitted: Bool = true) throws {
            let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits: 256, kSecAttrIsPermanent: false]
            let key = try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, nil))
            let store = Storage()
            book = DeviceBook(role: .mac, read: { store.value }, write: { store.value = $0 }, key: { key })
            mac = try book.identity()
            phone = try SessionIdentity(.phone)
            let invitation = Invitation(address: "192.168.18.2", port: 59811, mac: mac.fingerprint,
                                        phone: phone.fingerprint, deadline: Date().addingTimeInterval(60))
            try book.remember(invitation, as: mac)
            saved = try XCTUnwrap(book.list().first)
            layout.mouse = permitted
            try relaunch()
        }

        func relaunch() throws {
            host?.stop()
            let screen = self.screen, pointer = self.pointer
            let layout = self.layout
            let access = ControlAccess(canPost: { layout.mouse }, accessibility: { true }, ask: { XCTFail("UI only") })
            let authorization = ScreenAccess(allowed: { layout.allowed }, request: { layout.prompts += 1 },
                                               displays: { layout.displays })
            host = HostModel(book: book, access: access, screenAccess: authorization,
                             consoleReady: { layout.unlocked }, screen: { screen }, pointer: { _ in pointer })
            host.devices = try book.list()
            host.checkPermission()
            host.selected = .loopback
            host.discoverable = true
            host.frameRate = 60
            // No visible window and no call to resumeDiscovery. No LAN I/O.
        }

        func arm() {
            host.setDirect(true, for: saved)
            XCTAssertTrue(host.hasSavedDirect)
            XCTAssertFalse(host.hasActivity)
            XCTAssertFalse(host.busy)
            XCTAssertEqual(screen.selections, 0)
            XCTAssertEqual(screen.captures, 0)
            XCTAssertFalse(host.controlling)
            XCTAssertNil(host.direct)
            XCTAssertTrue(host.devices.first?.permitsDirectControl == true)
        }
    }

    @MainActor private func connect(_ f: Fixture, phone: SessionIdentity,
                                    expectControl: Bool, rate: Int = 60,
                                    pick: @escaping ([DisplayOption]) -> Int = { _ in 0 }) throws -> ViewingSession {
        let window = try PairingWindow(identity: f.mac, phone: phone.fingerprint, local: .loopback)
        defer { window.cancel() }
        let done = expectation(description: expectControl ? "automatic control after decoded frame" : "denied")
        var viewer: ViewingSession?
        var receivedImage = false
        window.onInvite = { invite in
            do {
                let client = ViewingSession(peer: try Peer.dial(invite, identity: phone, local: .loopback))
                viewer = client
                client.onStart = { format, demo in
                    XCTAssertTrue(expectControl)
                    XCTAssertFalse(demo)
                    XCTAssertEqual(format.framesPerSecond, rate)
                }
                client.onDisplays = { [weak client] options in
                    XCTAssertTrue(expectControl)
                    XCTAssertFalse(f.host.controlling)
                    let index = pick(options)
                    guard options.indices.contains(index) else { XCTFail(); return }
                    XCTAssertEqual(client?.selectDisplay(options[index].id), true)
                }
                client.onPicture = { _ in receivedImage = true }
                client.onControl = { allowed in
                    if allowed {
                        XCTAssertTrue(expectControl)
                        XCTAssertTrue(receivedImage)
                        done.fulfill()
                    }
                }
                client.onClose = { _ in if !expectControl { done.fulfill() } }
                client.start()
            } catch { XCTFail(error.localizedDescription); done.fulfill() }
        }
        let expected = f.host.devices.first(where: { $0.peer == phone.fingerprint }) ?? f.host.devices.first
        window.onAccept = { peer in f.host.accepted(peer, recognized: expected) }
        try window.start()
        wait(for: [done], timeout: 7)
        XCTAssertEqual(receivedImage, expectControl)
        return try XCTUnwrap(viewer)
    }

    /// Render only a SwiftUI test fixture. The synthetic host window is
    /// never ordered onscreen. No screenshot or system capture API is used.
    @MainActor func testSavedDeviceAndDirectControlsInHostWindow() throws {
        let f = try Fixture()
        f.host.addresses = [.loopback]
        f.host.checkPermission()
        defer { f.host.stop() }
        func render(_ name: String) throws {
            let rect = NSRect(x: 0, y: 0, width: 608, height: 700)
            let root = HostView(model: f.host).environment(\.colorScheme, .light)
                .frame(width: rect.width, height: rect.height)
                .background(Color(nsColor: .white))
            let view = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: rect, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.contentView = nil }
            view.frame = rect
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(data.count, 5000)
            XCTAssertFalse(window.isVisible)
            let image = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        try render("MacSaved")
        f.arm()
        try render("MacDirect")
        XCTAssertEqual(f.screen.captures, 0)
        XCTAssertEqual(f.pointer.events, [])
    }

    @MainActor func testKeepApprovedPhoneAndStopOnLock() throws {
        let f = try Fixture()
        XCTAssertFalse(f.host.canKeepDirect)
        let observer = f.host.$stage.sink { stage in
            if stage == .pending {
                DispatchQueue.main.async { f.host.chooseScreen(withControl: true) }
            }
        }
        let first = try connect(f, phone: f.phone, expectControl: true)
        observer.cancel()
        XCTAssertNil(f.host.direct)
        XCTAssertTrue(f.host.canKeepDirect)
        f.host.keepDirect()
        XCTAssertEqual(f.host.direct?.phone, f.phone.fingerprint)
        XCTAssertEqual(f.screen.selections, 1)
        let paused = expectation(description: "idle after phone disconnect")
        let pauseObserver = f.host.$stage.sink { if $0 == .idle { paused.fulfill() } }
        first.stop()
        wait(for: [paused], timeout: 4)
        pauseObserver.cancel()
        XCTAssertEqual(f.screen.pauses, 1)
        let second = try connect(f, phone: f.phone, expectControl: true)
        XCTAssertEqual(f.screen.selections, 2)
        XCTAssertEqual(f.screen.captures, 2)
        let closed = expectation(description: "remote disconnected on lock")
        second.onClose = { _ in closed.fulfill() }
        f.host.suspendDiscovery()
        wait(for: [closed], timeout: 4)
        XCTAssertNil(f.host.direct)
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertFalse(f.host.controlling)
        XCTAssertEqual(f.screen.stops, 2)
        XCTAssertTrue(f.pointer.events.isEmpty)
    }

    @MainActor func testDeniedPermissionAndDisabledDiscoveryNeverPrepareScreen() throws {
        let denied = try Fixture(permitted: false)
        denied.host.setDirect(true, for: denied.saved)
        XCTAssertFalse(denied.host.hasSavedDirect)
        XCTAssertNil(denied.host.direct)
        XCTAssertFalse(denied.host.busy)
        XCTAssertEqual(denied.screen.selections, 0)
        let disabled = try Fixture()
        disabled.host.discoverable = false
        disabled.host.setDirect(true, for: disabled.saved)
        XCTAssertFalse(disabled.host.hasSavedDirect)
        XCTAssertNil(disabled.host.direct)
        disabled.host.discoverable = true
        disabled.host.remember = false
        disabled.host.setDirect(true, for: disabled.saved)
        XCTAssertFalse(disabled.host.hasSavedDirect)
        XCTAssertNil(disabled.host.direct)
        XCTAssertEqual(disabled.screen.selections, 0)
        XCTAssertTrue(disabled.pointer.events.isEmpty)
    }

    @MainActor func testClosedHostWindowAndStaleKeyboardCannotTypeOnRegrant() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        let viewer = try connect(f, phone: f.phone, expectControl: true)
        defer { viewer.stop() }
        let old = try XCTUnwrap(viewer.keyboardSender())
        let panel = NSWindow(contentViewController: NSHostingController(rootView: HostView(model: f.host)))
        panel.isReleasedWhenClosed = false
        panel.close()
        XCTAssertTrue(f.host.controlling)
        XCTAssertTrue(f.host.hasActivity)
        XCTAssertNotNil(NSImage(systemSymbolName: f.host.menuIcon, accessibilityDescription: nil))
        let revoked = expectation(description: "read only")
        let renewed = expectation(description: "renewed permission")
        viewer.onControl = { if $0 { renewed.fulfill() } else { revoked.fulfill() } }
        f.host.disableControl()
        wait(for: [revoked], timeout: 4)
        XCTAssertNil(viewer.keyboardSender())
        XCTAssertNotNil(NSImage(systemSymbolName: f.host.menuIcon, accessibilityDescription: nil))
        old(.text("revoked"))
        f.host.enableControl()
        wait(for: [renewed], timeout: 4)
        let new = try XCTUnwrap(viewer.keyboardSender())
        let typed = expectation(description: "committed keyboard event")
        f.pointer.received = { if case .keyboard(.text("新许可")) = $0 { typed.fulfill() } }
        old(.text("stale"))
        new(.text("新许可"))
        wait(for: [typed], timeout: 4)
        XCTAssertEqual(f.pointer.events, [.keyboard(.text("新许可"))])
        f.host.suspendDiscovery()
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertFalse(f.host.controlling)
    }

    @MainActor func testOneTapSameSavedPhoneThenRevokeAndRelease() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        let viewer = try connect(f, phone: f.phone, expectControl: true)
        XCTAssertEqual(f.screen.captures, 1)
        XCTAssertFalse(viewer.supportsVoice) // no production audio on test loopback
        XCTAssertEqual(f.host.voicePhase, .off)
        let drag = expectation(description: "drag recorded")
        let release = expectation(description: "release on disconnect")
        f.pointer.received = { event in
            if case .drag = event { drag.fulfill() }
            if case .up = event { release.fulfill() }
        }
        viewer.send(.down(400, 400))
        viewer.send(.drag(425, 443))
        wait(for: [drag], timeout: 4)
        viewer.stop()
        wait(for: [release], timeout: 4)
        XCTAssertFalse(f.host.controlling)
        XCTAssertFalse(f.host.busy)
        XCTAssertNil(f.host.direct)
        XCTAssertTrue(f.host.hasSavedDirect)
        XCTAssertEqual(f.screen.pauses, 1)
        XCTAssertEqual(f.pointer.events.count, 3)
        let second = try connect(f, phone: f.phone, expectControl: true)
        XCTAssertTrue(f.host.controlling)
        XCTAssertEqual(f.screen.selections, 2)
        XCTAssertEqual(f.screen.captures, 2)
        let revoked = expectation(description: "phone returns to watching")
        second.onControl = { if !$0 { revoked.fulfill() } }
        f.host.disableControl()
        wait(for: [revoked], timeout: 4)
        XCTAssertNil(f.host.direct)
        XCTAssertEqual(f.host.stage, .watching)
        XCTAssertFalse(try XCTUnwrap(f.book.list().first).permitsDirectControl)
        XCTAssertEqual(f.screen.stops, 1)
        XCTAssertFalse(f.host.controlling)
        f.host.stop()
        XCTAssertEqual(f.screen.stops, 2)
        XCTAssertFalse(f.host.hasActivity)
        second.stop()
    }

    @MainActor func testWrongAuthenticatedPhoneAndRemovedTrustNeverCapture() throws {
        for wrong in [true, false] {
            let f = try Fixture()
            f.arm()
            if !wrong { try f.book.forget(f.saved) }
            let caller = try wrong ? SessionIdentity(.phone) : f.phone
            let client = try connect(f, phone: caller, expectControl: false)
            XCTAssertEqual(f.screen.captures, 0)
            XCTAssertTrue(f.pointer.events.isEmpty)
            XCTAssertFalse(f.host.hasActivity)
            XCTAssertNil(f.host.direct)
            client.stop()
            f.host.stop()
        }
    }

    @MainActor func testLockLayoutAndEnergyMode() throws {
        for locked in [false, true] {
            let f = try Fixture()
            f.arm()
            if locked { f.host.suspendDiscovery() }
            else { f.layout.displays.removeAll(); f.host.displayChanged() }
            XCTAssertFalse(f.host.hasActivity)
            XCTAssertEqual(f.screen.stops, 0)
            XCTAssertNil(f.host.direct)
        }
        let f = try Fixture()
        f.host.frameRate = 30
        f.arm()
        let client = try connect(f, phone: f.phone, expectControl: true, rate: 30)
        f.host.stop()
        XCTAssertNil(f.host.direct)
        XCTAssertFalse(f.host.hasActivity)
        client.stop()
    }

    #if NEARDESK_DURATION_TEST
    /// A one-frame desktop then ordinary peer heartbeats. The clock is real,
    /// the keyboard/mouse and macOS display services are never touched.
    @MainActor func testAcrossOldThirtyMinuteBoundary() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        let first = try connect(f, phone: f.phone, expectControl: true)
        defer { first.stop() }
        f.screen.holdStill()
        let started = ProcessInfo.processInfo.systemUptime
        let held = expectation(description: "session passed the former 1,800-second deadline")
        let timer = DispatchWorkItem { held.fulfill() }
        let early = f.host.$stage.sink { stage in
            if stage != .watching {
                timer.cancel()
                XCTFail("Session left watching before the boundary")
                held.fulfill()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1810, execute: timer)
        wait(for: [held], timeout: 1920)
        timer.cancel()
        early.cancel()
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        XCTAssertGreaterThan(elapsed, 1800)
        XCTAssertEqual(f.host.direct?.phone, f.phone.fingerprint)
        XCTAssertEqual(f.host.stage, .watching)
        XCTAssertTrue(f.host.controlling)
        XCTAssertEqual(f.screen.captures, 1)
        let drag = expectation(description: "same control grant after 30 minutes")
        let release = expectation(description: "release after long session")
        f.pointer.received = { event in
            if case .drag = event { drag.fulfill() }
            if case .up = event { release.fulfill() }
        }
        first.send(.down(50, 50))
        first.send(.drag(110, 60))
        wait(for: [drag], timeout: 4)
        first.stop()
        wait(for: [release], timeout: 4)
        XCTAssertEqual(f.pointer.events.count, 3)
        XCTAssertEqual(f.host.stage, .idle)
        let second = try connect(f, phone: f.phone, expectControl: true)
        defer { second.stop() }
        XCTAssertEqual(f.screen.captures, 2)
        XCTAssertTrue(f.host.controlling)
        f.host.suspendDiscovery()
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertNil(f.host.direct)
        let report = String(format: "Elapsed %.3f s. Same synthetic TLS session, input after old deadline, one release, reconnect, simulated lock.", elapsed)
        let artifact = XCTAttachment(string: report)
        artifact.name = "Duration"
        artifact.lifetime = .keepAlways
        add(artifact)
    }
    #endif


    @MainActor func testSavedDuoRelaunchAndUnlockReacquireOnlyAfterNewTap() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        try f.relaunch()
        XCTAssertTrue(f.host.hasSavedDirect)
        XCTAssertNil(f.host.direct)
        XCTAssertEqual(f.screen.captures, 0)
        let first = try connect(f, phone: f.phone, expectControl: true)
        let drag = expectation(description: "drag")
        f.pointer.received = { if case .drag = $0 { drag.fulfill() } }
        first.send(.down(53, 37))
        first.send(.drag(159, 93))
        wait(for: [drag], timeout: 4)
        f.layout.unlocked = false
        f.host.suspendDiscovery()
        XCTAssertNil(f.host.direct)
        XCTAssertFalse(f.host.controlling)
        XCTAssertEqual(f.pointer.events.last, .up(CGPoint(x: 159, y: 93)))
        XCTAssertEqual(f.pointer.events.count, 3)
        first.stop()
        let locked = try connect(f, phone: f.phone, expectControl: false)
        locked.stop()
        XCTAssertEqual(f.screen.captures, 1)
        XCTAssertEqual(f.pointer.events.count, 3)
        f.layout.unlocked = true
        try f.relaunch()
        XCTAssertTrue(f.host.hasSavedDirect)
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertEqual(f.screen.captures, 1)
        let next = try connect(f, phone: f.phone, expectControl: true)
        XCTAssertEqual(f.screen.captures, 2)
        f.host.stop()
        next.stop()
        try f.relaunch()
        XCTAssertTrue(f.host.hasSavedDirect, "Ending just the session keeps the device preference")
        XCTAssertFalse(f.host.controlling)
    }

    @MainActor func testPersistentRevokeRequiresApprovalOnNextConnection() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        let first = try connect(f, phone: f.phone, expectControl: true)
        f.host.revokeDirectAndStop()
        first.stop()
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertFalse(try XCTUnwrap(f.book.list().first).permitsDirectControl)
        try f.relaunch()
        XCTAssertFalse(f.host.hasSavedDirect)
        let watcher = f.host.$stage.sink { state in
            if state == .pending { DispatchQueue.main.async { f.host.reject() } }
        }
        let denied = try connect(f, phone: f.phone, expectControl: false)
        watcher.cancel()
        denied.stop()
        XCTAssertEqual(f.screen.captures, 1)
        XCTAssertTrue(f.pointer.events.isEmpty)
    }

    @MainActor func testKnownPhoneCannotUseStalePreferenceOrUnavailablePermissions() throws {
        for scenario in 0...4 {
            let f = try Fixture()
            defer { f.host.stop() }
            f.arm()
            let before = try XCTUnwrap(f.host.devices.first)
            switch scenario {
            case 0: try f.book.setDirectControl(false, for: before)
            case 1: f.layout.allowed = false
            case 2: f.layout.mouse = false
            case 3: f.host.discoverable = false
            default: f.host.remember = false
            }
            let watcher = f.host.$stage.sink { state in
                if state == .pending { DispatchQueue.main.async { f.host.reject() } }
            }
            let denied = try connect(f, phone: f.phone, expectControl: false)
            watcher.cancel()
            denied.stop()
            XCTAssertNil(f.host.direct)
            XCTAssertEqual(f.screen.selections, 0)
            XCTAssertEqual(f.screen.captures, 0)
            XCTAssertEqual(f.layout.prompts, 0)
            XCTAssertTrue(f.pointer.events.isEmpty)
        }
    }

    @MainActor func testAnotherPairedPhoneStaysManualUntilLocallyApproved() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.arm()
        let other = try SessionIdentity(.phone)
        let invitation = Invitation(address: f.saved.address, port: f.saved.port, mac: f.mac.fingerprint,
                                    phone: other.fingerprint, deadline: Date().addingTimeInterval(90))
        try f.book.remember(invitation, as: f.mac)
        try f.relaunch()
        XCTAssertEqual(f.host.devices.count, 2)
        let watcher = f.host.$stage.sink { state in
            if state == .pending { DispatchQueue.main.async { f.host.reject() } }
        }
        let denied = try connect(f, phone: other, expectControl: false)
        denied.stop()
        watcher.cancel()
        XCTAssertEqual(f.screen.captures, 0)
        XCTAssertTrue(f.pointer.events.isEmpty)
        let original = try connect(f, phone: f.phone, expectControl: true)
        XCTAssertEqual(f.screen.captures, 1)
        f.host.stop()
        original.stop()
    }

    @MainActor func testMultiDisplayChoiceMapsToSelectedScreenOnlyAndRefreshesIDs() throws {
        let f = try Fixture()
        let left = ChosenDisplay(bounds: CGRect(x: -1280, y: 26, width: 1280, height: 800), id: 203)
        f.layout.displays.append(left)
        f.arm()
        defer { f.host.stop() }
        var firstIDs = Set<UUID>()
        let first = try connect(f, phone: f.phone, expectControl: true, pick: { options in
            XCTAssertEqual(options.count, 2)
            XCTAssertTrue(options[0].builtIn && options[0].main)
            XCTAssertFalse(options[1].main)
            XCTAssertTrue(f.pointer.events.isEmpty)
            XCTAssertEqual(f.screen.captures, 0)
            firstIDs = Set(options.map(\.id))
            return 1
        })
        XCTAssertEqual(f.screen.choice, left)
        let up = expectation(description: "tap in external coordinates")
        f.pointer.received = { if case .up = $0 { up.fulfill() } }
        first.send(.down(0, 0))
        first.send(.up)
        wait(for: [up], timeout: 3)
        XCTAssertEqual(f.pointer.events, [.down(left.bounds.origin), .up(left.bounds.origin)])
        let idle = expectation(description: "idle")
        let watch = f.host.$stage.sink { if $0 == .idle { idle.fulfill() } }
        first.stop()
        wait(for: [idle], timeout: 3)
        watch.cancel()
        let second = try connect(f, phone: f.phone, expectControl: true, pick: { options in
            XCTAssertTrue(firstIDs.isDisjoint(with: options.map(\.id)))
            return 0
        })
        XCTAssertEqual(f.screen.choice, f.layout.displays[0])
        XCTAssertEqual(f.screen.captures, 2)
        XCTAssertTrue(f.host.controlling)
        second.stop()
    }

    @MainActor func testCancelOrChangeDuringChoiceNeverStartsCapture() throws {
        for scenario in 0...4 {
            let f = try Fixture()
            f.arm()
            let window = try PairingWindow(identity: f.mac, phone: f.phone.fingerprint, local: .loopback)
            var viewer: ViewingSession?
            defer { viewer?.stop(); window.cancel(); f.host.stop() }
            let idle = expectation(description: "back to idle")
            var started = false
            let watch = f.host.$stage.sink {
                if $0 == .choosing { started = true }
                if started && $0 == .idle { idle.fulfill() }
            }
            window.onAccept = { f.host.accepted($0, recognized: f.host.devices.first) }
            window.onInvite = { invite in
                do {
                    let connection = try Peer.dial(invite, identity: f.phone, local: .loopback)
                    let client = ViewingSession(peer: connection)
                    viewer = client
                    client.onStart = { _,_ in XCTFail("No image allowed") }
                    client.onControl = { _ in XCTFail("No control allowed") }
                    client.onDisplays = { [weak client] options in
                        guard let client, let option = options.first else { XCTFail(); return }
                        XCTAssertFalse(client.selectDisplay(UUID()))
                        XCTAssertEqual(f.host.stage, .choosing)
                        XCTAssertEqual(f.screen.selections, 0)
                        switch scenario {
                        case 0: client.stop()
                        case 1:
                            f.layout.displays.removeAll()
                            XCTAssertTrue(client.selectDisplay(option.id))
                        case 2:
                            f.layout.allowed = false
                            XCTAssertTrue(client.selectDisplay(option.id))
                        case 3:
                            connection.send(.selectDisplay(UUID()))
                        default:
                            try? f.book.forget(f.saved)
                            XCTAssertTrue(client.selectDisplay(option.id))
                        }
                    }
                    client.start()
                } catch { XCTFail(error.localizedDescription) }
            }
            try window.start()
            wait(for: [idle], timeout: 5)
            watch.cancel()
            XCTAssertEqual(f.screen.captures, 0)
            XCTAssertEqual(f.screen.selections, 0)
            XCTAssertTrue(f.pointer.events.isEmpty)
            XCTAssertFalse(f.host.controlling)
            XCTAssertNil(f.host.direct)
            if scenario == 0 { XCTAssertTrue(f.host.hasSavedDirect) }
        }
    }

    @MainActor func testScreenPermissionIsExplicitAndDoesNotArm() throws {
        let f = try Fixture()
        defer { f.host.stop() }
        f.layout.allowed = false
        f.host.setDirect(true, for: f.saved)
        XCTAssertFalse(f.host.hasSavedDirect)
        XCTAssertNil(f.host.direct)
        XCTAssertEqual(f.layout.prompts, 0)
        f.host.requestScreenAccess()
        XCTAssertEqual(f.layout.prompts, 1)
        XCTAssertNil(f.host.direct)
        f.layout.allowed = true
        f.host.checkPermission()
        XCTAssertTrue(f.host.screenAllowed)
        XCTAssertNil(f.host.direct)
        f.arm()
        f.layout.allowed = false
        f.host.checkPermission()
        XCTAssertFalse(f.host.hasActivity)
        XCTAssertEqual(f.screen.captures, 0)
        XCTAssertTrue(f.pointer.events.isEmpty)
    }

    @MainActor func testPhoneSelectionDoesNotUpgradeReadOnlyGrant() throws {
        let f = try Fixture(permitted: false)
        let window = try PairingWindow(identity: f.mac, phone: f.phone.fingerprint, local: .loopback)
        var viewer: ViewingSession?
        defer { viewer?.stop(); window.cancel(); f.host.stop() }
        let ready = expectation(description: "readonly first picture")
        let watch = f.host.$stage.sink { stage in
            if stage == .pending { DispatchQueue.main.async { f.host.chooseScreen() } }
            if stage == .watching { ready.fulfill() }
        }
        window.onAccept = { f.host.accepted($0) }
        window.onInvite = { invite in
            do {
                let client = ViewingSession(peer: try Peer.dial(invite, identity: f.phone, local: .loopback))
                viewer = client
                client.onDisplays = { [weak client] options in
                    XCTAssertEqual(f.screen.captures, 0)
                    XCTAssertEqual(client?.selectDisplay(options[0].id), true)
                    XCTAssertEqual(client?.selectDisplay(options[0].id), false)
                }
                client.onControl = { _ in XCTFail("No control granted") }
                client.start()
            } catch { XCTFail(error.localizedDescription) }
        }
        try window.start()
        wait(for: [ready], timeout: 6)
        watch.cancel()
        XCTAssertFalse(f.host.controlling)
        XCTAssertNil(f.host.direct)
        XCTAssertEqual(f.screen.captures, 1)
        viewer?.send(.down(400, 100))
        XCTAssertTrue(f.pointer.events.isEmpty)
    }
}
