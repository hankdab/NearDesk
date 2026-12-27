#if os(macOS)
import CoreGraphics
import CoreText
import CoreVideo
import Foundation


/// No system capture or event APIs are used on this path.
public final class DemoSource {
    public let size: VideoSize
    public init(framesPerSecond: Int = 60) {
        size = VideoSize(width: 1280, height: 800, framesPerSecond: framesPerSecond == 60 ? 60 : 30)
    }
    public var onImage: (CVPixelBuffer) -> Void = { _ in }
    private var timer: Timer?
    private var point = CGPoint(x: 640, y: 400)
    private var card = CGRect(x: 295, y: 330, width: 400, height: 190)
    private var held: CGPoint?
    private var offset = 0
    private var rightClicks = 0
    private var demoText = ""
    private var counter = 0

    public func start() {
        draw()
        let next = Timer(timeInterval: 1.0 / Double(size.framesPerSecond), repeats: true) { [weak self] _ in self?.draw() }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    public func receive(_ event: LocalPointer) {
        switch event {
        case .hover(let p): point = p
        case .down(let p):
            point = p
            if card.contains(p) { held = CGPoint(x: p.x - card.minX, y: p.y - card.minY) }
        case .drag(let p):
            point = p
            if let held {
                card.origin = CGPoint(x: min(864, max(16, p.x - held.x)), y: min(510, max(110, p.y - held.y)))
            }
        case .up(let p): point = p; held = nil
        case .keyboard(let input):
            switch input {
            case .text(let part): demoText = String((demoText + part).suffix(26))
            case .backspace: if !demoText.isEmpty { demoText.removeLast() }
            case .enter: demoText = ""
            }
        case .rightClick(let p): point = p; rightClicks += 1
        case .wheel(let dy, _): offset = max(0, min(1200, offset + dy))
        }
    }

    private func draw() {
        var raw: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &raw) == kCVReturnSuccess,
            let raw, CVPixelBufferLockBaseAddress(raw, []) == kCVReturnSuccess else { return }
        let bitmap = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(raw), width: size.width, height: size.height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(raw), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmap) else { CVPixelBufferUnlockBaseAddress(raw, []); return }
        func rect(_ box: CGRect, _ color: CGColor, radius: CGFloat = 20) {
            let area = CGRect(x: box.minX, y: 800 - box.maxY, width: box.width, height: box.height)
            context.setFillColor(color)
            context.addPath(CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        let dark = CGColor(red: 0.04, green: 0.11, blue: 0.19, alpha: 1)
        let light = CGColor(gray: 1, alpha: 1)
        let accent = CGColor(red: 0.49, green: 0.95, blue: 0.79, alpha: 1)
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 28, ink: CGColor) {
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Semibold" as CFString, size, nil),
                .init(kCTForegroundColorAttributeName as String): ink
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            context.textPosition = CGPoint(x: x, y: 800 - y)
            CTLineDraw(line, context)
        }
        rect(CGRect(origin: .zero, size: size.size), dark, radius: 0)
        label("NearDesk    /    合成桌面", x: 48, y: 65, size: 36, ink: light)
        label("无真实画面和输入", x: 1000, y: 63, ink: accent)
        rect(CGRect(x: 40 + counter % 1160, y: 88, width: 40, height: 5), accent, radius: 2)
        counter = (counter + (size.framesPerSecond == 60 ? 2 : 4)) % 1160
        rect(CGRect(x: 780, y: 160, width: 430, height: 500), light)
        label("双指滚动", x: 812, y: 220, size: 32, ink: dark)
        for i in 0..<6 {
            let y = 291 + i * 64 - offset % 64
            if y > 248 { label("项目   \(i + 1 + offset / 64)", x: 815, y: CGFloat(y), ink: dark) }
        }
        label(demoText.isEmpty ? "点手机键盘试输入" : demoText, x: 50, y: 140, size: 24, ink: light)
        rect(card, accent)
        label("拖动这张便签", x: card.minX + 34, y: card.minY + 77, size: 38, ink: dark)
        label("折叠后试试触控板", x: card.minX + 34, y: card.minY + 135, ink: dark)
        label("X  \(Int(point.x))     Y  \(Int(point.y))     滚动  \(offset)     右键  \(rightClicks)", x: 48, y: 754, ink: light)
        rect(CGRect(x: point.x-13, y: point.y-13, width: 26, height: 26), dark, radius: 13)
        rect(CGRect(x: point.x-9, y: point.y-9, width: 18, height: 18), light, radius: 9)
        CVPixelBufferUnlockBaseAddress(raw, [])
        onImage(raw)
    }
    public func stop() { timer?.invalidate(); timer = nil; demoText = ""; onImage = { _ in } }
    deinit { timer?.invalidate() }
}
#endif
