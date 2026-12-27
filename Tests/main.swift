import Foundation
import CoreGraphics
let wide = Viewport(CGSize(width: 900, height: 360))
precondition(wide.point(CGPoint(x: 129, y: 50)) == nil)
precondition(wide.point(CGPoint(x: 770, y: 50)) == nil)
precondition(wide.point(CGPoint(x: 130, y: 0)) == .zero)
precondition(wide.point(CGPoint(x: 450, y: 180)) == CGPoint(x: 320, y: 180))
precondition(wide.point(CGPoint(x: 769.9, y: 359.9)) == CGPoint(x: 639, y: 359))
let tall = Viewport(CGSize(width: 320, height: 400))
precondition(tall.point(CGPoint(x: 160, y: 109)) == nil)
precondition(tall.point(CGPoint(x: 160, y: 290)) == nil)
precondition(tall.point(CGPoint(x: 160, y: 200)) == CGPoint(x: 320, y: 180))
precondition(Viewport(.zero).point(.zero, clamp: true) == nil)
var d = Desktop()
d.begin(nil, scrolling: false)
d.move(.zero)
precondition(d.cursor == CGPoint(x: 320, y: 180))
d.begin(.zero, scrolling: false)
precondition(d.cursor == .zero)
d.begin(CGPoint(x: 190, y: 150), scrolling: false)
d.move(CGPoint(x: 210, y: 180))
precondition(d.note == CGPoint(x: 205, y: 190))
d.move(wide.point(CGPoint(x: 950, y: 500), clamp: true)!)
precondition(d.cursor == CGPoint(x: 639, y: 359) && d.note == CGPoint(x: 541, y: 270))
d.end()
d.move(.zero)
precondition(d.cursor == CGPoint(x: 639, y: 359))
d.begin(CGPoint(x: 90, y: 150), scrolling: true)
d.move(CGPoint(x: 90, y: 75))
precondition(d.offset == 75)
d.move(CGPoint(x: 90, y: 250))
precondition(d.offset == 0)
print("PASS viewport, bars, tap, drag, release and scroll")

// Deliberately asymmetric and off-center folds. All coordinates are view-local.
let outer = CGSize(width: 402, height: 622)
let inner = CGSize(width: 925, height: 641)
let upright = CGSize(width: 641, height: 925)
let spine = CGRect(x: 410, y: -30, width: 28, height: 720)
let crease = CGRect(x: -20, y: 458, width: 695, height: 35)
let lens = CGRect(x: 891, y: -8, width: 38, height: 62)
let book = DeskLayout(size: inner, division: spine, occlusions: [lens])
let left = DeskLayout(size: inner, division: spine, occlusions: [lens], swapped: true)
let table = DeskLayout(size: upright, division: crease)
let tent = DeskLayout(size: upright, division: crease, swapped: true)
precondition(book.mode == .book && book.controls.minX >= spine.maxX)
precondition(book.display == left.controls && book.controls == left.display)
precondition(!book.controls.intersects(lens) && !left.display.intersects(lens))
precondition(table.mode == .tabletop && table.controls.minY >= crease.maxY)
precondition(tent.display == table.controls && tent.controls == table.display)
precondition(DeskLayout(size: outer).mode == .padBelow)
precondition(DeskLayout(size: inner).mode == .direct)
precondition(DeskLayout(size: inner, preferPad: true).mode == .padBeside)
precondition(DeskLayout(size: outer, preferPad: false).mode == .direct)
precondition(!DeskLayout(size: inner, division: CGRect(x: 1000, y: 0, width: 20, height: 641)).divided)
precondition(!DeskLayout(size: inner, division: CGRect(x: 0, y: 0, width: 30, height: 700)).divided)
precondition(DeskLayout(size: .zero).image.isEmpty)

func verify(_ frame: DeskLayout, avoiding fold: CGRect? = nil) {
    let actual = frame.image
    precondition(!actual.isEmpty && abs(actual.width / actual.height - 16.0/9) < 0.0001)
    precondition(frame.display.insetBy(dx: -0.001, dy: -0.001).contains(actual))
    precondition(frame.controls.intersection(frame.display).isEmpty)
    if let fold {
        precondition(frame.display.intersection(fold).isEmpty && frame.controls.intersection(fold).isEmpty)
    }
    let v = Viewport(frame.display.size)
    let center = CGPoint(x: frame.display.width / 2, y: frame.display.height / 2)
    let mapped = v.point(center)!
    precondition(mapped.x == 320 && mapped.y == 180, "center \(mapped) for \(frame)")
}

verify(book, avoiding: spine)
verify(left, avoiding: spine)
verify(table, avoiding: crease)
verify(tent, avoiding: crease)

let laptopHinge = DuoHinge(degrees: 120)
let laptop = DeskLayout(size: upright, division: crease, hinge: laptopHinge,
                        preferPad: false, swapped: true, edgeVideo: true)
do {
    for angle: Double? in [nil, .nan, .infinity, -.infinity, -1, 0, 75, 89.99, 90, 180, 181] {
        let pose = DuoHinge(degrees: angle)
        precondition(!pose.laptopAngle)
        precondition(pose.division(crease, active: false) == nil)
        precondition(pose.division(crease, active: true) == crease)
        precondition(DeskLayout(size: upright, division: crease, hinge: pose).mode == .tabletop)
    }
    for angle in [90.001, 95, 120, 150, 179.999] {
        let pose = DuoHinge(degrees: angle)
        precondition(pose == laptopHinge)
        precondition(pose.division(crease, active: false) == crease)
        precondition(pose.division(spine, active: false) == nil)
        precondition(DeskLayout(size: inner, division: spine, hinge: pose).mode == .book)
        precondition(DeskLayout(size: outer, hinge: pose).mode == .padBelow)
        precondition(DeskLayout(size: upright, division: CGRect(x: 0, y: 36, width: 640, height: 28),
                                hinge: pose).mode != .laptop)
        let frame = DeskLayout(size: upright, division: crease, hinge: pose, edgeVideo: true)
        precondition(frame == laptop && frame.mode == .laptop && frame.hasPad && frame.divided)
        precondition(frame.display.maxY <= crease.minY && frame.controls.minY >= crease.maxY)
        precondition(frame.forViewing(size: upright, input: false) == frame)
        verify(frame, avoiding: crease)
    }
    let notch = CGRect(x: 0, y: 32, width: 16, height: 32)
    let obstructed = DeskLayout(size: upright, division: crease, occlusions: [notch],
                                hinge: laptopHinge, edgeVideo: true)
    precondition(!obstructed.display.intersects(notch))
    let tallSource = DeskLayout(size: upright, division: crease, hinge: laptopHinge,
                                source: CGSize(width: 800, height: 1000), edgeVideo: true)
    let plan = DeskPresentation(layout: tallSource, magnify: true)
    precondition(!plan.fillWidth && plan.lens == nil && tallSource.display.contains(plan.picture))
    for h in 260...925 {
        let typing = laptop.avoidingKeyboard(visibleHeight: CGFloat(h))
        precondition(typing.mode == .laptop && typing.controls.height >= 56)
        precondition(typing.showsTrackpad == (h >= Int(crease.maxY) + 144))
        precondition(typing.controls.maxY <= CGFloat(h) && typing.display.maxY <= typing.controls.minY)
        precondition(typing.controls.minY >= crease.maxY || typing.controls.maxY <= crease.minY)
        if h >= Int(crease.maxY) + 56 { precondition(typing.display == laptop.display) }
        verify(typing, avoiding: crease)
    }
    precondition(laptop.avoidingKeyboard(visibleHeight: upright.height) == laptop)
    precondition(book.avoidingKeyboard(visibleHeight: 480) == book)
    print("PASS laptop open interval (90°,180°), horizontal folds, inactive crease, upper picture, 666 keyboard heights")
}
var checks = 0
for w in stride(from: 310, through: 1010, by: 17) {
    for h in stride(from: 315, through: 1015, by: 19) {
        let size = CGSize(width: w, height: h)
        for preference: Bool? in [nil, false, true] {
            verify(DeskLayout(size: size, preferPad: preference))
            checks += 1
        }
    }
}
print("PASS Duo book, tabletop, panel swap, camera, flat and \(checks) sizes/preferences")

var gesture = PointerGesture()
let start = CGPoint(x: 100, y: 100)
let cursor = CGPoint(x: 185, y: 160)
let moved = CGPoint(x: 120, y: 120)
func beginPad(_ fingers: Int = 1) -> [PointerAction] {
    gesture.begin(start, fingers: fingers, in: outer, surface: .trackpad, cursor: cursor, time: 0)
}
precondition(beginPad().isEmpty)
precondition(gesture.end() == [.down(cursor), .up])
precondition(beginPad().isEmpty)
precondition(gesture.move(moved, time: 0.08) == [.hover(CGPoint(x: 216, y: 191))])
precondition(gesture.end().isEmpty)
precondition(beginPad().isEmpty)
precondition(gesture.move(moved, time: 5.0) == [.hover(CGPoint(x: 216, y: 191))])
precondition(gesture.end().isEmpty)
precondition(beginPad(2).isEmpty)
precondition(gesture.end().isEmpty)
precondition(beginPad(3).isEmpty)
precondition(gesture.end().isEmpty)
precondition(beginPad(3).isEmpty)
let drag = gesture.move(moved, time: 0.04)
precondition(drag == [.down(cursor), .drag(CGPoint(x: 216, y: 191))])
var local = Desktop()
drag.forEach { local.apply($0) }
precondition(local.note == CGPoint(x: 216, y: 191))
let release = gesture.cancel()
precondition(release == [.up])
release.forEach { local.apply($0) }
precondition(gesture.move(.zero, time: 1).isEmpty && gesture.end().isEmpty)
local.apply(.drag(.zero))
precondition(local.note == CGPoint(x: 216, y: 191))
precondition(beginPad().isEmpty)
precondition(beginPad(2).isEmpty)
precondition(gesture.move(CGPoint(x: 50, y: 70), time: 0.1) == [.wheel(30)])
precondition(gesture.end().isEmpty)
precondition(beginPad().isEmpty)
precondition(gesture.cancel().isEmpty && gesture.end().isEmpty)
precondition(gesture.begin(.zero, fingers: 1, in: inner, surface: .direct, cursor: cursor, time: 0).isEmpty)
precondition(gesture.move(start, time: 0.5).isEmpty && gesture.end().isEmpty)
let point = CGPoint(x: 450, y: 180)
let wideSize = CGSize(width: 900, height: 360)
precondition(gesture.begin(point, fingers: 1, in: wideSize, surface: .direct, cursor: cursor, time: 0).isEmpty)
precondition(gesture.move(.zero, time: 0.1) == [.down(CGPoint(x: 320, y: 180)), .drag(.zero)])
precondition(gesture.begin(point, fingers: 2, in: wideSize, surface: .direct, cursor: cursor, time: 0.2) == [.up])
precondition(gesture.cancel().isEmpty && gesture.end().isEmpty)
print("PASS trackpad tap, long hold moves only, two-finger scroll, three-finger drag, bars and fold cleanup")

for layout in [book, left] {
    let plan = DeskPresentation(layout: layout, magnify: true)
    let lens = plan.lens!
    precondition(!plan.desktop.intersects(lens) && layout.display.contains(lens))
    precondition(!lens.intersects(spine))
    precondition(!plan.picture.intersects(spine) && plan.picture.width == layout.image.width)
    for location in [CGPoint.zero, CGPoint(x: 320,y: 180), CGPoint(x: 639, y: 359)] {
        let zoom = plan.zoomFrame(following: location)!
        precondition(zoom.contains(CGRect(origin: .zero, size: lens.size)))
        let point = CGPoint(x: zoom.minX + location.x * zoom.width/640,
                            y: zoom.minY + location.y * zoom.height/360)
        precondition(CGRect(origin: .zero, size: lens.size).contains(point))
    }
    precondition(DeskPresentation(layout: layout, magnify: false).lens == nil)
}
precondition(DeskPresentation(layout: table, magnify: true).lens == nil)
print("PASS 2x cursor lens, edge clamping and original screen mapping")

// Offline acceptance: route synthetic frames through the same viewport and
// finger sequence owner used by DeskConsole. There is one router and one
// desktop throughout each test. The recorder is never cleared on resize.
private final class RecordingSession {
    let router = GestureRouter()
    var desktop = Desktop()
    var events: [PointerAction] = []
    var viewport: InputViewport
    init(_ layout: DeskLayout) {
        viewport = InputViewport(layout, magnify: true, enabled: true)
        record(router.update(viewport))
    }
    func record(_ actions: [PointerAction]) {
        events.append(contentsOf: actions)
        for action in actions { desktop.apply(action) }
    }
    func show(_ layout: DeskLayout, enabled: Bool = true) {
        viewport = InputViewport(layout, magnify: true, enabled: enabled)
        record(router.update(viewport))
    }
    var size: CGSize { viewport.panel.size }
    func touch(_ id: UUID, at p: CGPoint, t: TimeInterval) {
        record(router.begin(id, first: true, point: p, count: 1, size: size,
                            surface: .direct, cursor: desktop.cursor, time: t))
    }
    func locate(_ pixel: CGPoint) -> CGPoint {
        let v = Viewport(size)
        return CGPoint(x: v.rect.minX + pixel.x * v.scale, y: v.rect.minY + pixel.y * v.scale)
    }
}

func recordFold(_ label: String, from original: DeskLayout, to next: DeskLayout, boundsFirst: Bool = false) {
    let session = RecordingSession(original)
    let old = UUID()
    let firstPixel = session.desktop.note
    let oldPanel = session.viewport.panel
    let oldSize = session.size
    let lastPixel = CGPoint(x: 215,y: 180)
    let oldLocation = session.locate(lastPixel)
    session.touch(old, at: session.locate(firstPixel), t: 0)
    session.record(session.router.move(old, point: oldLocation, size: oldSize, time: 0.08))
    session.show(original) // next video frame, no geometry change
    let drag: [PointerAction] = [.down(firstPixel), .drag(lastPixel)]
    precondition(session.events == drag && session.desktop.note == lastPixel)
    if boundsFirst {
        let newSize = DeskPresentation(layout: next, magnify: true).desktop.size
        session.record(session.router.move(old, point: oldLocation, size: newSize, time: 0.09))
    }
    session.show(next)
    session.show(next)
    session.record(session.router.move(old, point: .zero, size: oldSize, time: 0.10))
    session.record(session.router.begin(old, first: false, point: .zero, count: 2, size: session.size,
                                        surface: .direct, cursor: session.desktop.cursor, time: 0.12))
    session.record(session.router.cancel(old))
    session.record(session.router.end(old, size: oldSize))
    let released = drag + [.up]
    precondition(session.events == released && session.desktop.cursor == lastPixel)
    precondition(session.desktop.note == lastPixel && session.desktop.offset == 0)

    let fresh = UUID()
    let target = CGPoint(x: 480, y: 90)
    let newPoint = session.locate(target)
    let windowPoint = CGPoint(x: newPoint.x + session.viewport.panel.minX,
                              y: newPoint.y + session.viewport.panel.minY)
    let inOldPanel = CGPoint(x: windowPoint.x - oldPanel.minX, y: windowPoint.y - oldPanel.minY)
    precondition(Viewport(oldSize).point(inOldPanel) != target)
    session.touch(fresh, at: newPoint, t: 1)
    session.record(session.router.end(old, size: oldSize))
    precondition(session.events == released)
    session.record(session.router.end(fresh, size: session.size))
    let expected = released + [.down(target), .up]
    precondition(session.events == expected && session.desktop.cursor == target)
    session.show(DeskLayout(size: outer))
    session.show(DeskLayout(size: inner))
    precondition(session.events == expected && session.desktop.note == lastPixel)
    print("PASS \(label) down(185,160) drag(215,180) | resize: up x1 | stale: 0 | fresh: down(480,90) up | idle outer-inner: 0")
}

let flat = DeskLayout(size: inner)
recordFold("flat-to-book", from: flat, to: book)
recordFold("flat-to-tabletop", from: flat, to: table)
recordFold("book-swap-to-laptop", from: left, to: laptop)
recordFold("laptop-to-flat", from: laptop, to: flat)
do {
    let session = RecordingSession(laptop)
    let drag = UUID()
    let pad = laptop.controls.size
    session.record(session.router.begin(drag, first: true, point: start, count: 3, size: pad,
                                        surface: .trackpad, cursor: cursor, time: 0))
    session.record(session.router.move(drag, point: moved, size: pad, time: 0.1))
    session.show(DeskLayout(size: upright, division: crease, hinge: DuoHinge(degrees: 150), edgeVideo: true))
    precondition(session.events == [.down(cursor), .drag(CGPoint(x: 216, y: 191))])
    session.record(session.router.cancel()) // keyboard button
    session.show(laptop.avoidingKeyboard(visibleHeight: 624))
    session.show(laptop.avoidingKeyboard(visibleHeight: 530))
    session.record(session.router.move(drag, point: .zero, size: pad, time: 0.2))
    session.record(session.router.end(drag, size: pad))
    session.show(laptop)
    session.show(laptop, enabled: false)
    session.record(session.router.begin(UUID(), first: true, point: start, count: 1, size: pad,
                                        surface: .trackpad, cursor: cursor, time: 1))
    precondition(session.events == [.down(cursor), .drag(CGPoint(x: 216, y: 191)), .up])
    print("PASS stable laptop drag within range, keyboard releases once, stale and read-only touches silent")
}
recordFold("bounds-before-layout", from: flat, to: DeskLayout(size: outer), boundsFirst: true)
recordFold("book-swap", from: book, to: left)
let evenSpine = CGRect(x: 450, y: 0, width: 25, height: inner.height)
let evenBook = DeskLayout(size: inner, division: evenSpine)
let mirrored = DeskLayout(size: inner, division: evenSpine, swapped: true)
precondition(evenBook.display.size == mirrored.display.size && evenBook.display.origin != mirrored.display.origin)
recordFold("origin-only-swap", from: evenBook, to: mirrored)
do {
    let s = RecordingSession(flat)
    let pending = UUID()
    s.touch(pending, at: s.locate(cursor), t: 0)
    s.show(book)
    s.record(s.router.end(pending, size: s.size))
    s.show(table, enabled: false)
    let readOnly = UUID()
    s.touch(readOnly, at: s.locate(cursor), t: 0.2)
    s.record(s.router.end(readOnly, size: s.size))
    precondition(s.events.isEmpty)
    s.show(table)
    let pad = UUID()
    s.record(s.router.begin(pad, first: true, point: start, count: 3, size: outer,
                            surface: .trackpad, cursor: cursor, time: 1))
    s.record(s.router.move(pad, point: moved, size: outer, time: 1.4))
    s.show(flat)
    s.record(s.router.cancel(pad))
    s.record(s.router.end(pad, size: outer))
    precondition(s.events == [.down(cursor), .drag(CGPoint(x: 216, y: 191)), .up])
    print("PASS pending tap cancelled, read-only silent, trackpad release once")
}

// Live display sizes include 16:10, the MacBook Pro's taller aspect,
// portrait displays, and ultrawide desktops. Reuse the actual gesture router.
do {
    let sources = [CGSize(width: 1280, height: 800), CGSize(width: 1512, height: 982),
                   CGSize(width: 1920, height: 1200), CGSize(width: 1080, height: 1920),
                   CGSize(width: 1920, height: 804)]
    for source in sources {
        let one = DeskLayout(size: inner, source: source)
        let two = DeskLayout(size: inner, division: spine, source: source)
        let router = GestureRouter()
        let first = InputViewport(one, magnify: true, enabled: true)
        let second = InputViewport(two, magnify: true, enabled: true)
        precondition(router.update(first).isEmpty)
        let old = UUID()
        let center = CGPoint(x: first.panel.width/2, y: first.panel.height/2)
        let pixel = CGPoint(x: source.width/2, y: source.height/2)
        let edge = CGPoint(x: source.width-1, y: source.height-1)
        precondition(router.begin(old, first: true, point: center, count: 1, size: first.panel.size,
                                  surface: .direct, cursor: .zero, time: 0).isEmpty)
        precondition(router.move(old, point: CGPoint(x: 9999, y: 9999), size: first.panel.size,
                                 time: 0.3) == [.down(pixel), .drag(edge)])
        precondition(router.update(second) == [.up])
        precondition(router.update(second).isEmpty)
        precondition(router.move(old, point: center, size: first.panel.size, time: 0.7).isEmpty)
        precondition(router.end(old, size: first.panel.size).isEmpty)
        let next = UUID()
        let view = Viewport(second.panel.size, source: source)
        let newCenter = CGPoint(x: view.rect.midX, y: view.rect.midY)
        precondition(router.begin(next, first: true, point: newCenter, count: 1, size: second.panel.size,
                                  surface: .direct, cursor: edge, time: 1).isEmpty)
        precondition(router.end(next, size: second.panel.size) == [.down(pixel), .up])
        let pad = UUID()
        precondition(router.begin(pad, first: true, point: .zero, count: 1, size: two.controls.size,
                                  surface: .trackpad, cursor: pixel, time: 2).isEmpty)
        precondition(router.move(pad, point: CGPoint(x: 10000, y: 10000), size: two.controls.size,
                                 time: 2.1) == [.hover(edge)])
        precondition(router.end(pad, size: two.controls.size).isEmpty)
        let bars = Viewport(CGSize(width: 1000, height: 1000), source: source)
        precondition(bars.point(.zero) == nil)
        if let zoom = DeskPresentation(layout: two, magnify: true).zoomFrame(following: edge) {
            precondition(zoom.minX <= 0 && zoom.minY <= 0)
        }
        let newSizeOnly = DeskLayout(size: inner, division: spine, source: CGSize(width: source.width+2, height: source.height))
        precondition(router.update(InputViewport(newSizeOnly, magnify: true, enabled: true)).isEmpty)
        precondition(router.source == newSizeOnly.source)
    }
    print("PASS 5 streamed aspect ratios: fold release, stale input rejected, remapped center, edges and black bars")
}

do {
    let source = CGSize(width: 1920, height: 1080)
    let flat = DeskLayout(size: inner, occlusions: [lens], source: source, edgeVideo: true)
    let plan = DeskPresentation(layout: flat, magnify: false)
    precondition(plan.picture.minX == 0 && abs(plan.picture.maxX-inner.width) < 0.001)
    precondition(!flat.controls.intersects(lens))
    let app = DeskLayout(size: CGSize(width: 900, height: 360), source: Viewport.size, edgeVideo: true)
    let full = DeskPresentation(layout: app, magnify: false)
    precondition(full.desktop.width == 900 && full.picture.minX == 0 && full.picture.maxX == 900)
    precondition(full.picture.height > full.desktop.height)
    let map = Viewport(full.desktop.size, fillWidth: true)
    precondition(map.point(CGPoint(x: 450, y: 180)) == CGPoint(x: 320, y: 180))
    precondition(map.point(CGPoint(x: 899.9, y: 180)) == CGPoint(x: 639, y: 180))
    precondition(map.point(CGPoint(x: 0, y: 0)) == CGPoint(x: 0, y: 52))
    precondition(map.point(CGPoint(x: 902, y: -10), clamp: true) == CGPoint(x: 639, y: 52))
    precondition(map.point(CGPoint(x: 0, y: -1)) == nil)
    let touch = GestureRouter()
    let token = UUID()
    let active = InputViewport(app, magnify: false, enabled: true)
    precondition(touch.update(active).isEmpty)
    precondition(touch.begin(token, first: true, point: CGPoint(x: 450, y: 180), count: 1,
                             size: app.display.size, surface: .direct, cursor: .zero, time: 0).isEmpty)
    precondition(touch.move(token, point: CGPoint(x: 899.9,y: 180), size: app.display.size, time: 1) ==
                 [.down(CGPoint(x: 320,y: 180)),.drag(CGPoint(x: 639,y: 180))])
    let fit = InputViewport(DeskLayout(size: app.display.size), magnify: false, enabled: true)
    precondition(touch.update(fit) == [.up])
    precondition(touch.end(token,size: app.display.size).isEmpty)
    print("PASS Duo edge-to-edge width, camera-safe toolbar, cropped mapping and single drag cleanup")
}

do {
    let input = DeskLayout(size: inner, division: spine, occlusions: [lens], edgeVideo: true)
    let preview = input.forViewing(size: inner, input: false)
    precondition(preview.display.minX == 0 && preview.display.maxX == inner.width)
    precondition(!preview.controls.intersects(spine))
    precondition(!preview.controls.intersects(lens))
    precondition(input.forViewing(size: inner, input: true) == input)
    precondition(!input.display.intersects(spine))
    print("PASS Duo read-only edge video, fold-safe toolbar and restored input surfaces")
}

do {
    // Model UIKit's staggered arrivals and the stale lift that follows a fold.
    let router = GestureRouter()
    let active = InputViewport(flat, magnify: false, enabled: true)
    let disabled = InputViewport(flat, magnify: false, enabled: false)
    let size = Viewport.size
    let token = UUID()
    func begin(_ point: CGPoint, _ count: Int, _ span: CGFloat? = nil, first: Bool = true,
               pad: Bool = false) -> [PointerAction] {
        router.begin(token, first: first, point: point, count: count, size: size,
                     surface: pad ? .trackpad : .direct, cursor: cursor, time: 0, span: span)
    }
    func move(_ point: CGPoint, _ span: CGFloat? = nil) -> [PointerAction] {
        router.move(token, point: point, size: size, time: 0.02, span: span)
    }
    func end() -> [PointerAction] { router.end(token, size: size) }
    let focus = CGPoint(x: 240, y: 150)
    let shifted = CGPoint(x: 300, y: 175)
    let newCenter = CGPoint(x: 320, y: 180)
    precondition(router.update(active).isEmpty)
    precondition(begin(focus, 1).isEmpty && begin(focus, 2, 80, first: false).isEmpty)
    precondition(move(CGPoint(x: 243,y: 146), 84).isEmpty)
    precondition(move(focus, 160).isEmpty && end().isEmpty && router.zoom.factor == 2)
    precondition(begin(focus, 1).isEmpty && end() == [.down(focus), .up])
    precondition(begin(focus, 2, 100).isEmpty && move(shifted, 100).isEmpty && end().isEmpty)
    precondition(router.zoom.factor == 2 && begin(shifted, 1).isEmpty)
    precondition(move(CGPoint(x: 360, y: 215)) == [.down(focus), .drag(CGPoint(x: 270, y: 170))])
    precondition(begin(shifted, 2, 60, first: false) == [.up])
    precondition(move(shifted, 280).isEmpty && router.zoom.factor == 4)
    precondition(router.update(disabled).isEmpty && router.zoom == DesktopZoom())
    precondition(move(focus, 90).isEmpty && end().isEmpty)
    precondition(begin(focus, 2, 80).isEmpty && move(focus, 240).isEmpty && end().isEmpty)
    precondition(router.zoom.factor == 3 && begin(focus, 1).isEmpty && move(shifted).isEmpty && end().isEmpty)
    precondition(begin(focus, 2, 90).isEmpty && move(focus, 24).isEmpty && end().isEmpty)
    precondition(router.zoom == DesktopZoom())
    precondition(router.update(active).isEmpty && begin(newCenter, 2, 100).isEmpty)
    precondition(move(CGPoint(x: 320,y: 160), 102) == [.wheel(20)] && end().isEmpty)
    precondition(begin(start, 1, pad: true).isEmpty && begin(start, 2, 60, first: false, pad: true).isEmpty)
    precondition(move(CGPoint(x: 104,y: 102), 61).isEmpty)
    precondition(begin(start, 3, first: false, pad: true).isEmpty)
    precondition(move(moved) == [.down(cursor), .drag(CGPoint(x: 216,y: 191))])
    precondition(end() == [.up] && end().isEmpty && move(moved).isEmpty)
    precondition(begin(start, 2, 60, pad: true).isEmpty && move(moved, 60) == [.wheel(-20)])
    precondition(move(start) == [.wheel(20)] && end().isEmpty)
    precondition(begin(start, 2, 60, pad: true).isEmpty && move(moved, 60) == [.wheel(-20)])
    precondition(begin(moved, 3, first: false, pad: true).isEmpty)
    precondition(move(start) == [.down(cursor), .drag(CGPoint(x: 154,y: 129))])
    precondition(end() == [.up] && end().isEmpty)
    precondition(begin(start, 3, pad: true).isEmpty && move(moved).count == 2)
    precondition(router.cancel(token) == [.up] && router.cancel(token).isEmpty && end().isEmpty)
    precondition(begin(start, 3, pad: true).isEmpty && move(moved).count == 2)
    precondition(router.update(InputViewport(table, magnify: true, enabled: true)) == [.up])
    precondition(router.cancel(token).isEmpty && move(moved).isEmpty && end().isEmpty)
    print("PASS local pinch anchor, pan, scaled tap/drag, read-only, scroll lock, lift and fold release once")
    print("PASS trackpad 2 fingers = wheel only, 1 to 2 to 3 fingers = drag without stray wheel, one up on lift/cancel/fold")
}
do {
    var cases = 0
    for size in [outer, inner, CGSize(width: 850, height: 333), CGSize(width: 290, height: 685)] {
        for source in [Viewport.size, CGSize(width: 1920, height: 1200), CGSize(width: 900, height: 1600)] {
            for fill in [false,true] {
                let base = Viewport(size, source: source, fillWidth: fill)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for ratio: CGFloat in [1.1, 2, 3.4, 4, 12] {
                    let zoomed = DesktopZoom().changing(from: center, to: center, ratio: ratio,
                                                        in: size, picture: base.rect.size)
                    for dx: CGFloat in [-4000, 0, 4000] {
                        for dy: CGFloat in [-4000, 0, 4000] {
                            let panned = zoomed.changing(from: center, to: CGPoint(x: center.x + dx, y: center.y + dy),
                                                         ratio: 1, in: size, picture: base.rect.size)
                            let view = Viewport(size, source: source, fillWidth: fill, zoom: panned)
                            precondition(view.visible.width + 0.0001 >= base.visible.width)
                            precondition(view.visible.height + 0.0001 >= base.visible.height)
                            let p = view.point(center)!
                            precondition((0..<source.width).contains(p.x) && (0..<source.height).contains(p.y))
                            if dx == 0 && dy == 0 { precondition(p == base.point(center)) }
                            if view.rect.minY > 1 { precondition(view.point(CGPoint(x: center.x, y: 0)) == nil) }
                            cases += 1
                        }
                    }
                }
            }
        }
    }
    print("PASS \(cases) zoomed Duo viewports, extreme pan clamps, bars and centered mapping")
}

do {
    // Exercise the same contact identities, per-finger movement and UIKit
    // partial lifts used by Pad. The sink is the offline Desktop recorder.
    let a = NSObject(), b = NSObject(), c = NSObject()
    let i = ObjectIdentifier(a), j = ObjectIdentifier(b), k = ObjectIdentifier(c)
    typealias Contacts = [ObjectIdentifier: CGPoint]
    let one: Contacts = [i: CGPoint(x: 70, y: 100)]
    let two: Contacts = [i: CGPoint(x: 70, y: 100), j: CGPoint(x: 130, y: 100)]
    let three: Contacts = [i: two[i]!, j: two[j]!, k: CGPoint(x: 100, y: 120)]
    let router = GestureRouter(), size = Viewport.size
    let active = InputViewport(flat, magnify: false, enabled: true)
    let token = UUID()
    let pos = CGPoint(x: 100, y: 100)
    _ = router.update(active)
    func begin(_ contacts: Contacts, _ time: Double = 0, first: Bool = true,
               surface: PointerGesture.Surface = .trackpad) -> [PointerAction] {
        router.begin(token, first: first, point: pos, count: contacts.count, size: size,
                     surface: surface, cursor: cursor, time: time, contacts: contacts)
    }
    func lift(_ contacts: Contacts, _ time: Double = 0.13, remaining: Int = 0) -> [PointerAction] {
        router.end(token, size: size, time: time, contacts: contacts, remaining: remaining)
    }
    func move(_ contacts: Contacts, _ point: CGPoint = CGPoint(x: 100, y: 100)) -> [PointerAction] {
        router.move(token, point: point, size: size, time: 0.09, contacts: contacts)
    }
    precondition(begin(two).isEmpty && lift(two) == [.rightClick] && lift(two).isEmpty)
    precondition(begin(one).isEmpty && begin(two, 0.05, first: false).isEmpty)
    precondition(lift(two, 0.10, remaining: 1).isEmpty && move(one).isEmpty)
    let click = lift(one, 0.16)
    precondition(click == [.rightClick] && lift(one).isEmpty)
    var target = Desktop()
    let original = target.cursor
    click.forEach { target.apply($0) }
    precondition(target.cursor == original && target.status == "右键")
    precondition(begin(one).isEmpty && lift(one) == [.down(cursor), .up])
    precondition(begin(two).isEmpty && lift(two, 0.65).isEmpty)
    precondition(begin(one).isEmpty && begin(two, 0.21, first: false).isEmpty && lift(two, 0.26).isEmpty)
    precondition(begin(two).isEmpty && lift(two, 0.08, remaining: 1).isEmpty && lift(one, 0.50).isEmpty)
    let spread: Contacts = [i: CGPoint(x: 60,y: 100), j: CGPoint(x: 140,y: 100)]
    precondition(begin(two).isEmpty && move(spread).isEmpty && lift(two).isEmpty)
    let shift: Contacts = [i: CGPoint(x: 86,y: 100), j: CGPoint(x: 146,y: 100)]
    precondition(begin(two).isEmpty && move(shift, CGPoint(x: 116, y: 100)).isEmpty && lift(shift).isEmpty)
    precondition(begin(two).isEmpty && lift(shift).isEmpty)
    let wheel: Contacts = [i: CGPoint(x: 70,y: 96), j: CGPoint(x: 130,y: 96)]
    precondition(begin(two).isEmpty && move(wheel, CGPoint(x: 100, y: 96)) == [.wheel(4)] && lift(two).isEmpty)
    precondition(begin(two).isEmpty && begin(three, 0.06, first: false).isEmpty && lift(three).isEmpty)
    precondition(begin(two).isEmpty && lift(two, 0.08, remaining: 1).isEmpty)
    precondition(begin(two, 0.10, first: false).isEmpty && lift(two).isEmpty)
    precondition(begin(two).isEmpty && router.cancel(token).isEmpty && lift(two).isEmpty)
    precondition(begin(two).isEmpty && lift(two, 0.08, remaining: 1).isEmpty)
    precondition(router.update(InputViewport(book, magnify: false, enabled: true)).isEmpty && lift(one).isEmpty)
    precondition(router.update(InputViewport(flat, magnify: false, enabled: false)).isEmpty)
    precondition(begin(two).isEmpty && lift(two).isEmpty)
    precondition(router.update(active).isEmpty && begin(two, surface: .direct).isEmpty && lift(two).isEmpty)
    withExtendedLifetime((a,b,c)) {}
    print("PASS right-click once after both pad contacts lift, no click on scroll/pinch/hold/third finger/fold/cancel/read-only")
}
