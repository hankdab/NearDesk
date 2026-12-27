import Foundation
import CoreGraphics

/// A local view transform. The Mac always receives original desktop pixels.
struct DesktopZoom: Equatable {
    private(set) var factor: CGFloat = 1
    private(set) var offset = CGPoint.zero

    /// Anchor the same source point under the moving midpoint. An axis
    /// smaller than the clipping window stays centered (no invented bars).
    func changing(from anchor: CGPoint, to center: CGPoint, ratio: CGFloat,
                  in size: CGSize, picture: CGSize) -> Self {
        guard ratio.isFinite, ratio > 0, size.width > 0, size.height > 0,
              anchor.x.isFinite, anchor.y.isFinite, center.x.isFinite, center.y.isFinite else { return self }
        let next = max(1, min(4, factor * ratio))
        if next <= 1.005 { return Self() }
        let multiplier = next / factor
        func shift(_ start: CGFloat, _ end: CGFloat, _ old: CGFloat, _ extent: CGFloat, _ base: CGFloat) -> CGFloat {
            let limit = max(0, (base * next - extent) / 2)
            let value = end - extent / 2 - (start - extent / 2 - old) * multiplier
            return max(-limit, min(limit, value))
        }
        return Self(factor: next, offset: CGPoint(
            x: shift(anchor.x, center.x, offset.x, size.width, picture.width),
            y: shift(anchor.y, center.y, offset.y, size.height, picture.height)))
    }
}

struct Viewport {
    static let size = CGSize(width: 640, height: 360)
    let source: CGSize
    let rect: CGRect
    let scale: CGFloat
    let visible: CGRect
    init(_ available: CGSize, source: CGSize = Self.size, fillWidth: Bool = false, zoom: DesktopZoom = .init()) {
        self.source = source
        let size = source
        let widthScale = available.width / size.width
        scale = max(0, fillWidth ? widthScale : min(widthScale, available.height / size.height)) * zoom.factor
        let w = size.width * scale, h = size.height * scale
        rect = CGRect(x: (available.width-w)/2 + zoom.offset.x, y: (available.height-h)/2 + zoom.offset.y, width: w, height: h)
        visible = rect.intersection(CGRect(origin: .zero, size: available))
    }
    func point(_ p: CGPoint, clamp: Bool = false) -> CGPoint? {
        guard scale > 0, !visible.isEmpty, clamp || visible.contains(p) else { return nil }
        // A held drag cannot reach a clipped, invisible menu or Dock.
        let p = CGPoint(x: min(visible.maxX.nextDown, max(visible.minX, p.x)),
                        y: min(visible.maxY.nextDown, max(visible.minY, p.y)))
        // Avoid dropping a boundary pixel on fractional scales after a resize.
        func pixel(_ value: CGFloat, extent: CGFloat) -> CGFloat {
            let nearest = value.rounded()
            let stable = abs(value - nearest) < 1e-9 ? nearest : value.rounded(.down)
            return min(extent - 1, max(0, stable))
        }
        return CGPoint(x: pixel((p.x - rect.minX) / scale, extent: source.width),
                       y: pixel((p.y - rect.minY) / scale, extent: source.height))
    }
}

struct Desktop {
    var cursor = CGPoint(x: 320, y: 180)
    var note = CGPoint(x: 185, y: 160)
    var offset: CGFloat = 0
    var status = "等待触控"
    private var start: CGPoint?
    private var origin: CGPoint?
    private var lastY: CGFloat?

    mutating func begin(_ p: CGPoint?, scrolling: Bool) {
        end()
        guard let p else { status = "黑边已忽略"; return }
        if scrolling {
            lastY = p.y
            status = "滚动"
        } else {
            start = p
            cursor = p
            status = "点按"
            if abs(p.x-note.x) <= 99 && abs(p.y-note.y) <= 58 { origin = note }
        }
    }
    mutating func move(_ p: CGPoint) {
        if let lastY {
            offset = min(360, max(0, offset + lastY - p.y))
            self.lastY = p.y
        } else if let start {
            cursor = p
            if p != start { status = "拖动" }
            if let origin {
                note = CGPoint(x: min(541, max(99, origin.x+p.x-start.x)),
                               y: min(270, max(88, origin.y+p.y-start.y)))
            }
        }
    }
    mutating func end() { start = nil; origin = nil; lastY = nil }
}
