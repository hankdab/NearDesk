import AppKit
import ScreenCaptureKit
import CoreGraphics
import CoreMedia
import NearDeskKit

/// Geometry only. No pixel buffers, window names or persistent display IDs
/// cross the network. Snapshot changes invalidate the local approval.
struct ChosenDisplay: Equatable {
    let bounds: CGRect
    let id: CGDirectDisplayID
    let builtIn: Bool
    let main: Bool

    init(bounds: CGRect, id: CGDirectDisplayID, builtIn: Bool = false, main: Bool = false) {
        self.bounds = bounds
        self.id = id
        self.builtIn = builtIn
        self.main = main
    }

    var option: DisplayOption {
        DisplayOption(width: Int(bounds.width), height: Int(bounds.height), builtIn: builtIn, main: main)
    }

    static func active() -> [ChosenDisplay] {
        NSScreen.screens.compactMap { screen -> ChosenDisplay? in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  CGDisplayIsActive(id) != 0, CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            let bounds = CGDisplayBounds(id)
            guard (128...65535).contains(bounds.width), (128...65535).contains(bounds.height) else { return nil }
            return ChosenDisplay(bounds: bounds, id: id, builtIn: CGDisplayIsBuiltin(id) != 0,
                                 main: id == CGMainDisplayID())
        }.sorted { a, b in
            if a.main != b.main { return a.main }
            if a.bounds.minX != b.bounds.minX { return a.bounds.minX < b.bounds.minX }
            if a.bounds.minY != b.bounds.minY { return a.bounds.minY < b.bounds.minY }
            return a.id < b.id
        }
    }
}

struct ScreenAccess {
    var allowed: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var request: () -> Void = { _ = CGRequestScreenCaptureAccess() }
    var displays: () -> [ChosenDisplay] = ChosenDisplay.active

    static func settings() {
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(page)
        }
    }
}

protocol DisplaySource: AnyObject {
    var choice: ChosenDisplay? { get }
    var validGeometry: Bool { get }
    var onSelection: () -> Void { get set }
    var onImage: (CVPixelBuffer) -> Void { get set }
    var onStop: (String) -> Void { get set }
    func select(_ display: ChosenDisplay)
    func start(_ format: VideoSize) throws
    func stop()
}

protocol DisplayPointer: AnyObject {
    var valid: Bool { get }
    func post(_ input: LocalPointer) -> Bool
    func resetClicks()
}
extension LocalMouse: DisplayPointer {}

/// Created only after a verified phone picks a member of an approved list.
/// This object never requests OS permissions or presents a Mac picker.
final class ScreenSource: NSObject, DisplaySource, SCStreamDelegate, SCStreamOutput {
    var onSelection: () -> Void = {}
    private var filter: SCContentFilter?
    private(set) var choice: ChosenDisplay?
    var onImage: (CVPixelBuffer) -> Void = { _ in }
    var onStop: (String) -> Void = { _ in }
    private var stream: SCStream?
    private var ended = false

    var validGeometry: Bool {
        guard let choice else { return false }
        return !ended && CGDisplayIsActive(choice.id) != 0 && CGDisplayBounds(choice.id) == choice.bounds
            && CGDisplayMirrorsDisplay(choice.id) == kCGNullDirectDisplay
    }

    func select(_ display: ChosenDisplay) {
        guard !ended, choice == nil, CGPreflightScreenCaptureAccess() else {
            onStop("请在 Mac 允许 NearDesk 录制屏幕。")
            return
        }
        choice = display
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, !ended, choice == display else { return }
                guard validGeometry, CGPreflightScreenCaptureAccess(),
                      let target = content?.displays.first(where: { $0.displayID == display.id }) else {
                    onStop("屏幕不可用，请检查屏幕录制权限并重新连接。")
                    return
                }
                let filter = SCContentFilter(display: target, excludingWindows: [])
                guard filter.style == .display, filter.includedDisplays.count == 1,
                      filter.includedDisplays.first?.displayID == display.id,
                      abs(filter.contentRect.width - display.bounds.width) <= 1,
                      abs(filter.contentRect.height - display.bounds.height) <= 1 else {
                    onStop("屏幕布局已变化，请在手机重新选择。")
                    return
                }
                self.filter = filter
                onSelection()
            }
        }
    }

    /// Invoked only after a validated peer requested this locally approved screen.
    func start(_ size: VideoSize) throws {
        guard !ended, validGeometry, choice != nil, let filter, stream == nil, size.isValid else {
            throw DeskError.closed
        }
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(size.framesPerSecond))
        config.queueDepth = 4
        config.showsCursor = true
        config.capturesAudio = false
        config.captureMicrophone = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.scalesToFit = true
        config.preservesAspectRatio = true
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        self.stream = capture
        capture.startCapture { [weak self, weak capture] error in
            DispatchQueue.main.async {
                guard let self, let capture, !self.ended, self.stream === capture else {
                    capture?.stopCapture { _ in }
                    return
                }
                if error != nil { self.onStop("选屏授权已失效或采集启动失败，请检查 Mac 屏幕录制权限。") }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ended, self.stream === stream, type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,
                  createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let value = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: value) else { return }
        switch status {
        case .started, .complete:
            guard validGeometry else { onStop("屏幕已变化。"); return }
            guard let image = sampleBuffer.imageBuffer else { return }
            onImage(image)
        case .blank, .suspended, .stopped:
            onStop("系统已暂停或结束屏幕共享。")
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self, weak stream] in
            guard let self, let stream, self.stream === stream else { return }
            onStop("系统已结束共享。")
        }
    }

    func stop() {
        guard !ended else { return }
        ended = true
        onSelection = {}
        onImage = { _ in }
        onStop = { _ in }
        if let stream {
            self.stream = nil
            try? stream.removeStreamOutput(self, type: .screen)
            stream.stopCapture { _ in }
        }
        filter = nil
        choice = nil
    }
}
