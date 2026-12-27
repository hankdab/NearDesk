import Foundation
import CoreGraphics

/// Keep only the threshold decision, not a continuous sensor stream.
/// An inactive division can still locate the crease before iOS activates it.
struct DuoHinge: Equatable {
    let laptopAngle: Bool

    init(degrees: Double? = nil) {
        laptopAngle = degrees.map { $0.isFinite && $0 > 90 && $0 < 180 } ?? false
    }

    func division(_ frame: CGRect, active: Bool) -> CGRect? {
        active || (laptopAngle && frame.width > frame.height) ? frame : nil
    }
}

/// All frames are local to the safe content area of one scene.
struct DeskLayout: Equatable {
    enum Mode { case direct, padBelow, padBeside, book, tabletop, laptop }
    let source: CGSize
    let mode: Mode
    let edgeVideo: Bool
    private(set) var display: CGRect
    private(set) var controls: CGRect
    var divided: Bool { mode == .book || mode == .tabletop || mode == .laptop }
    var hasPad: Bool { mode != .direct }
    // External keyboards leave the lower pane usable. A docked software
    // keyboard can leave too little space for multi-finger gestures.
    var showsTrackpad: Bool { hasPad && (mode != .laptop || controls.height >= 144) }
    var image: CGRect {
        Viewport(display.size, source: source).rect.offsetBy(dx: display.minX, dy: display.minY)
    }

    init(size: CGSize, division: CGRect? = nil, occlusions: [CGRect] = [], hinge: DuoHinge = .init(),
         preferPad: Bool? = nil, swapped: Bool = false, source: CGSize = Viewport.size, edgeVideo: Bool = false) {
        self.edgeVideo = edgeVideo
        self.source = source
        let bounds = CGRect(origin: .zero, size: size)
        if let cut = division?.intersection(bounds), !cut.isEmpty {
            let vertical = cut.height > cut.width
            let first: CGRect
            let second: CGRect
            if vertical {
                first = CGRect(x: 0, y: 0, width: cut.minX, height: size.height)
                second = CGRect(x: cut.maxX, y: 0, width: size.width-cut.maxX, height: size.height)
            } else {
                first = CGRect(x: 0, y: 0, width: size.width, height: cut.minY)
                second = CGRect(x: 0, y: cut.maxY, width: size.width, height: size.height-cut.maxY)
            }
            // A division can intersect just one edge while the window is resizing.
            if min(first.width, second.width) >= 200 && min(first.height, second.height) >= 144 {
                let laptop = !vertical && hinge.laptopAngle
                mode = vertical ? .book : (laptop ? .laptop : .tabletop)
                // The lower half is on the desk. Never inherit a book-page swap.
                let reverse = swapped && !laptop
                display = Self.clear(reverse ? second : first, of: occlusions)
                controls = Self.clear(reverse ? first : second, of: occlusions)
                return
            }
        }
        let exclusions = occlusions + [division].compactMap { $0 }
        // Flat-screen video may extend under the camera; control buttons do not.
        let safe = Self.clear(bounds, of: exclusions)
        let usable = edgeVideo && division == nil ? bounds : safe
        let extra = usable.height - usable.width * source.height / source.width
        let wantPad = preferPad ?? (extra >= 205)
        if wantPad && usable.width > usable.height && usable.width >= 540 && usable.height >= 170 {
            mode = .padBeside
            let width = max(232, min(368, usable.width * 0.34))
            let pair = usable.divided(atDistance: width, from: .maxXEdge)
            controls = Self.clear(pair.slice, of: exclusions)
            display = pair.remainder
        } else if wantPad && usable.height >= 310 {
            mode = .padBelow
            let height = min(usable.height * 0.59, max(usable.height * 0.4, 126,
                                                     usable.width * source.height / source.width + 12))
            let pair = usable.divided(atDistance: height, from: .minYEdge)
            display = pair.slice
            controls = Self.clear(pair.remainder, of: exclusions)
        } else {
            mode = .direct
            let pair = usable.divided(atDistance: min(60, usable.height), from: .maxYEdge)
            if edgeVideo && extra < 60 {
                let w = min(max(0, safe.width - 28), 436)
                controls = CGRect(x: safe.midX - w/2, y: max(safe.minY, safe.maxY - 62), width: w, height: min(56,safe.height))
                display = usable
            } else {
                controls = Self.clear(pair.slice, of: exclusions)
                display = pair.remainder
            }
        }
    }

    /// Measure the fold in the full window even while a software keyboard is
    /// animating. Reserve room for the editor without splitting it at the hinge.
    func avoidingKeyboard(visibleHeight: CGFloat) -> DeskLayout {
        guard mode == .laptop else { return self }
        var result = self
        let bar: CGFloat = 56
        let bottom = min(controls.maxY, visibleHeight)
        if bottom - controls.minY >= bar {
            result.controls.size.height = bottom - controls.minY
        } else {
            // A very tall keyboard can cover the entire lower pane. Keep the
            // dismiss button reachable and fit the picture above the toolbar.
            let edge = min(display.maxY, visibleHeight)
            let top = max(display.minY, edge - bar)
            result.controls = CGRect(x: display.minX, y: top, width: display.width, height: bar)
            result.display.size.height = top - display.minY
        }
        return result
    }

    // Read-only video may span both pages, but the controls stay on one
    // side of the fold. Enabling input always restores separate surfaces.
    func forViewing(size: CGSize, input: Bool) -> DeskLayout {
        guard edgeVideo, mode == .book, !input else { return self }
        return DeskLayout(widePreview: self, size: size)
    }

    private init(widePreview folded: DeskLayout, size: CGSize) {
        mode = .direct
        edgeVideo = true
        source = folded.source
        let side = folded.controls
        let w = min(422, max(0, side.width - 20))
        controls = CGRect(x: side.midX - w/2, y: side.maxY - 62, width: w, height: 56)
        let hasRoom = size.height - size.width * source.height / source.width >= 64
        display = CGRect(x: 0, y: 0, width: size.width, height: size.height - (hasRoom ? 64 : 0))
    }

    private static func clear(_ rect: CGRect, of exclusions: [CGRect]) -> CGRect {
        exclusions.reduce(rect) { area, region in
            let cut = area.intersection(region)
            guard !cut.isEmpty else { return area }
            let options = [
                area.divided(atDistance: cut.minX - area.minX, from: .minXEdge).slice,
                area.divided(atDistance: area.maxX - cut.maxX, from: .maxXEdge).slice,
                area.divided(atDistance: cut.minY - area.minY, from: .minYEdge).slice,
                area.divided(atDistance: area.maxY - cut.maxY, from: .maxYEdge).slice
            ]
            return options.max { $0.width * $0.height < $1.width * $1.height } ?? area
        }
    }
}

enum PointerAction: Equatable {
    case hover(CGPoint), down(CGPoint), drag(CGPoint), up, wheel(Int), rightClick
}

extension Desktop {
    mutating func apply(_ action: PointerAction) {
        switch action {
        case .hover(let p): cursor = p; status = "移动"
        case .down(let p): begin(p, scrolling: false)
        case .drag(let p): move(p)
        case .up: end()
        case .rightClick: status = "右键"
        case .wheel(let delta):
            offset = min(360, max(0, offset + CGFloat(delta)))
            status = "滚动"
        }
    }
}

/// Converts both physical surfaces to the same desktop pixel space. A layout
/// transition cancels the gesture and never synthesizes a tap on the new panel.
struct PointerGesture {
    enum Surface { case direct, trackpad }
    private enum Phase { case idle, pending, dragPending, scrollPending, moving, dragging, scrolling, cancelled }
    private var phase = Phase.idle
    private var surface = Surface.direct
    private var viewport = Viewport(.zero)
    private var start = CGPoint.zero
    private var previous = CGPoint.zero
    private var pointer = CGPoint.zero
    private var precision: CGFloat = 1
    private var fraction: CGFloat = 0

    mutating func begin(_ location: CGPoint, fingers: Int, in size: CGSize, surface: Surface,
                        cursor: CGPoint, time: TimeInterval, source: CGSize = Viewport.size,
                        fillWidth: Bool = false, zoom: DesktopZoom = .init()) -> [PointerAction] {
        guard phase != .cancelled else { return [] }
        let actions = phase == .dragging ? [PointerAction.up] : []
        viewport = Viewport(size, source: source, fillWidth: fillWidth && surface == .direct,
                            zoom: surface == .direct ? zoom : .init())
        precision = zoom.factor
        guard (1...3).contains(fingers), size.width > 0, size.height > 0,
              surface == .trackpad || viewport.point(location) != nil else {
            phase = .cancelled
            return actions
        }
        self.surface = surface
        switch (surface, fingers) {
        case (_, 1): phase = .pending
        case (.trackpad, 2): phase = .scrollPending
        case (.trackpad, 3): phase = .dragPending
        default: phase = .scrolling
        }
        start = location
        previous = location
        pointer = surface == .direct ? viewport.point(location)! : cursor
        fraction = 0
        return actions
    }

    mutating func move(_ location: CGPoint, time: TimeInterval) -> [PointerAction] {
        guard phase != .idle && phase != .cancelled else { return [] }
        if phase == .scrollPending {
            // Let a third contact settle without leaking small wheel events.
            // Retain the full first delta once an actual scroll starts.
            guard abs(location.y - start.y) >= 4 else { return [] }
            phase = .scrolling
        }
        if phase == .scrolling {
            fraction += (previous.y - location.y) / (surface == .direct ? viewport.scale : 1)
            previous = location
            let delta = min(360, max(-360, Int(fraction)))
            fraction -= CGFloat(Int(fraction))
            return delta == 0 ? [] : [.wheel(delta)]
        }
        var actions: [PointerAction] = []
        if phase == .pending || phase == .dragPending {
            guard hypot(location.x-start.x, location.y-start.y) >= 3 else { return [] }
            if surface == .direct || phase == .dragPending {
                phase = .dragging
                actions.append(.down(pointer))
            } else {
                phase = .moving
            }
        }
        if surface == .direct {
            guard let point = viewport.point(location, clamp: true) else { return cancel() }
            pointer = point
        } else {
            // Relative movement is independent of the screen's aspect ratio.
            let gain = max(1.55, max(viewport.source.width, viewport.source.height) / 440) / precision
            pointer.x = min(viewport.source.width - 1, max(0, pointer.x + (location.x - previous.x) * gain))
            pointer.y = min(viewport.source.height - 1, max(0, pointer.y + (location.y - previous.y) * gain))
        }
        previous = location
        let pixel = CGPoint(x: pointer.x.rounded(), y: pointer.y.rounded())
        actions.append(phase == .dragging ? .drag(pixel) : .hover(pixel))
        return actions
    }

    mutating func cancel() -> [PointerAction] {
        let actions = phase == .dragging ? [PointerAction.up] : []
        phase = .cancelled
        return actions
    }

    mutating func end(secondaryTap: Bool = false) -> [PointerAction] {
        defer { phase = .idle }
        switch phase {
        case .pending: return [.down(pointer), .up]
        case .dragging: return [.up]
        case .scrollPending where secondaryTap: return [.rightClick]
        default: return []
        }
    }
}

/// The book pose leaves a tall area around a wide desktop. Keep the full
/// desktop as the only direct target and use spare height for a passive lens.
struct DeskPresentation: Equatable {
    let source: CGSize
    let desktop: CGRect
    let lens: CGRect?
    let canMagnify: Bool
    let fillWidth: Bool
    var picture: CGRect {
        Viewport(desktop.size, source: source, fillWidth: fillWidth).rect.offsetBy(dx: desktop.minX, dy: desktop.minY)
    }
    static let labelHeight: CGFloat = 36

    init(layout: DeskLayout, magnify: Bool) {
        source = layout.source
        fillWidth = layout.edgeVideo && layout.mode != .book && layout.mode != .laptop
        let panel = layout.display
        let imageHeight = layout.image.height
        let spare = panel.height - imageHeight - Self.labelHeight
        canMagnify = layout.mode == .book && spare > 136 && imageHeight > 128
        guard canMagnify && magnify else { desktop = panel; lens = nil; return }
        let lensHeight = min(spare - 16, imageHeight)
        let groupHeight = imageHeight + Self.labelHeight + lensHeight
        desktop = CGRect(x: panel.minX, y: panel.midY - groupHeight / 2,
                         width: panel.width, height: imageHeight)
        lens = CGRect(x: panel.minX, y: desktop.maxY + Self.labelHeight,
                      width: panel.width, height: lensHeight)
    }

    /// Position the 2x scaled picture within the local clipping rectangle.
    func zoomFrame(following cursor: CGPoint) -> CGRect? {
        guard let lens else { return nil }
        let factor = 2 * picture.width / source.width
        let width = picture.width * 2
        let height = picture.height * 2
        let x = min(0, max(lens.width - width, lens.width / 2 - cursor.x * factor))
        let y = min(0, max(lens.height - height, lens.height / 2 - cursor.y * factor))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// The shape, origin and permission are part of the coordinate space. Cursor
/// updates and fresh video frames must not invalidate a held gesture.
struct InputViewport: Equatable {
    let source: CGSize
    let panel: CGRect
    let controls: CGRect
    let mode: DeskLayout.Mode
    let enabled: Bool
    let allowsZoom: Bool
    let fillWidth: Bool

    init(_ layout: DeskLayout, magnify: Bool, enabled: Bool, allowsZoom: Bool = true) {
        source = layout.source
        let plan = DeskPresentation(layout: layout, magnify: magnify && enabled)
        panel = plan.desktop
        fillWidth = plan.fillWidth
        controls = layout.controls
        mode = layout.mode
        self.enabled = enabled
        self.allowsZoom = allowsZoom
    }
}

/// A tap must stay still for both individual contacts. A pinch can leave
/// the midpoint unchanged, so checking just the midpoint is insufficient.
private struct SecondaryTap {
    let start: TimeInterval
    var origins: [ObjectIdentifier: CGPoint]
    var lifting = false

    mutating func observe(_ contacts: [ObjectIdentifier: CGPoint], time: TimeInterval) -> Bool {
        guard time >= start, time - start <= 0.32, (1...2).contains(contacts.count) else { return false }
        for (key, point) in contacts {
            if let origin = origins[key] {
                guard hypot(point.x - origin.x, point.y - origin.y) < 4 else { return false }
            } else {
                guard !lifting, origins.count < 2, time - start <= 0.16 else { return false }
                origins[key] = point
            }
        }
        return true
    }
}

/// One instance per viewing session. Tokens identify finger sequences so even
/// an old UIKit end event arriving after a new touch cannot end the new drag.
final class GestureRouter {
    private var viewport: InputViewport?
    var source: CGSize { viewport?.source ?? Viewport.size }
    var fillWidth: Bool { viewport?.fillWidth ?? false }
    private var active: UUID?
    private var gesture = PointerGesture()
    private var sizeAtStart = CGSize.zero
    private(set) var zoom = DesktopZoom()
    private var pair: FingerPair?
    private var secondary: SecondaryTap?

    private struct FingerPair {
        enum Intent { case undecided, scroll, transform }
        let start: CGPoint
        let span: CGFloat
        let initial: DesktopZoom
        var intent = Intent.undecided

        mutating func classify(_ center: CGPoint, _ distance: CGFloat) -> Intent {
            // Lock the decision until all fingers lift. A pinch must never
            // leak a wheel event while the fingers are still settling.
            guard intent == .undecided else { return intent }
            let spread = abs(distance - span)
            let travel = hypot(center.x - start.x, center.y - start.y)
            if spread >= 6 && (initial.factor > 1 || spread > travel * 0.55) {
                intent = .transform
            } else if travel >= 9 && spread < travel * 0.55 {
                intent = initial.factor > 1 ? .transform : .scroll
            }
            return intent
        }
    }

    func resetZoom() -> [PointerAction] {
        zoom = DesktopZoom()
        return cancel()
    }

    func update(_ next: InputViewport) -> [PointerAction] {
        guard next != viewport else { return [] }
        viewport = next
        return resetZoom()
    }

    func begin(_ token: UUID, first: Bool, point: CGPoint, count: Int, size: CGSize,
               surface: PointerGesture.Surface, cursor: CGPoint, time: TimeInterval,
               span: CGFloat? = nil, contacts: [ObjectIdentifier: CGPoint] = [:]) -> [PointerAction] {
        guard let viewport, viewport.enabled || (surface == .direct && viewport.allowsZoom) else { return [] }
        if first {
            guard active == nil else { return [] }
            active = token
            sizeAtStart = size
            gesture = PointerGesture()
            secondary = surface == .trackpad && viewport.enabled && !contacts.isEmpty
                ? SecondaryTap(start: time, origins: [:]) : nil
        }
        guard active == token else { return [] }
        guard sizeAtStart == size, secondary?.lifting != true else { return cancel() }
        if contacts.count != count || secondary?.observe(contacts, time: time) != true { secondary = nil }
        pair = nil
        if surface == .direct, count == 2, let span {
            guard span.isFinite, span > 1 else { return cancel() }
            pair = FingerPair(start: point, span: span, initial: zoom)
        }
        guard viewport.enabled else { return [] }
        return gesture.begin(point, fingers: count, in: size, surface: surface, cursor: cursor,
                             time: time, source: viewport.source, fillWidth: viewport.fillWidth, zoom: zoom)
    }

    func move(_ token: UUID, point: CGPoint, size: CGSize, time: TimeInterval,
              span: CGFloat? = nil, contacts: [ObjectIdentifier: CGPoint] = [:]) -> [PointerAction] {
        guard active == token, let viewport else { return [] }
        guard sizeAtStart == size else { return cancel() }
        if secondary?.lifting == true {
            guard secondary?.observe(contacts, time: time) == true else { return cancel() }
            return []
        }
        if secondary?.observe(contacts, time: time) != true { secondary = nil }
        if var fingers = pair {
            guard let span, span.isFinite, span > 0 else { return cancel() }
            let intent = fingers.classify(point, span)
            pair = fingers
            switch intent {
            case .undecided: return []
            case .scroll: break
            case .transform:
                guard viewport.allowsZoom else { return [] }
                let picture = Viewport(size, source: viewport.source, fillWidth: viewport.fillWidth).rect.size
                let ratio = abs(span - fingers.span) < 5 ? 1 : span / fingers.span
                zoom = fingers.initial.changing(from: fingers.start, to: point, ratio: ratio,
                                                in: size, picture: picture)
                return []
            }
        }
        guard viewport.enabled else { return [] }
        let result = gesture.move(point, time: time)
        if !result.isEmpty { secondary = nil }
        return result
    }

    func end(_ token: UUID, size: CGSize, time: TimeInterval = 0,
             contacts: [ObjectIdentifier: CGPoint] = [:], remaining: Int = 0) -> [PointerAction] {
        guard active == token else { return [] }
        guard sizeAtStart == size else { return cancel() }
        let tap = secondary?.observe(contacts, time: time) == true && secondary?.origins.count == 2
        if tap && remaining == 1 {
            secondary?.lifting = true
            return []
        }
        active = nil
        pair = nil
        secondary = nil
        return gesture.end(secondaryTap: tap && remaining == 0)
    }

    func cancel(_ token: UUID? = nil) -> [PointerAction] {
        guard let owner = active, token == nil || token == owner else { return [] }
        active = nil
        pair = nil
        secondary = nil
        return gesture.cancel()
    }
}
