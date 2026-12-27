import SwiftUI
import NearDeskKit

extension GeometryProxy {
    func panels(preferPad: Bool?, swapped: Bool, source: CGSize, edgeVideo: Bool = false) -> DeskLayout {
        if #available(iOS 27.1, *) {
            func excluded(_ region: ReservedRegion) -> CGRect {
                let margin = region.margins
                let box = region.frame
                return CGRect(x: box.minX - margin.leading, y: box.minY - margin.top,
                              width: box.width + margin.leading + margin.trailing,
                              height: box.height + margin.top + margin.bottom)
            }
            let hinge = reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).first.map(excluded)
            let cameras = reservedRegions(kind: .occlusion, layoutDirectionBehavior: .fixed).map(excluded)
            return DeskLayout(size: size, division: hinge, occlusions: cameras,
                              preferPad: preferPad, swapped: swapped, source: source, edgeVideo: edgeVideo)
        }
        return DeskLayout(size: size, preferPad: preferPad, source: source, edgeVideo: edgeVideo)
    }
}

struct SessionInfo {
    var title: String
    var detail: String
    var connected: Bool
    var action: (() -> Void)?
    var offline = false
    var supportsRightClick = false
    var keyboard: ((KeyboardInput) -> Void)? = nil
}

/// Keeps the stream owner outside all layout branches. Only the drawing and
/// input rectangles change as the device moves between its two displays.
struct DeskConsole<Picture: View>: View {
    let session: SessionInfo
    var source: CGSize = Viewport.size
    let cursor: CGPoint
    let scroll: Int
    let acceptsInput: Bool
    let send: (PointerAction) -> Void
    @ViewBuilder let picture: () -> Picture
    @State private var preferPad: Bool?
    @State private var swapped = false
    @State private var magnify = true
    @State private var typing = false
    @AppStorage("NearDesk.edgeVideo") private var edgeVideo = true
    @State private var router = GestureRouter()
    @State private var zoom = DesktopZoom()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geometry in
            let layout = geometry.panels(preferPad: acceptsInput ? preferPad : false, swapped: swapped, source: source, edgeVideo: edgeVideo)
                .forViewing(size: geometry.size, input: acceptsInput)
            let plan = DeskPresentation(layout: layout, magnify: acceptsInput && magnify)
            let image = plan.picture
            let viewport = InputViewport(layout, magnify: magnify, enabled: acceptsInput && phase == .active,
                                         allowsZoom: phase == .active)
            ZStack(alignment: .topLeading) {
                Color.clear
                picture()
                    .frame(width: image.width, height: image.height)
                    .scaleEffect(zoom.factor)
                    .offset(x: zoom.offset.x, y: zoom.offset.y)
                    .frame(width: plan.desktop.width, height: plan.desktop.height)
                    .clipped()
                    .allowsHitTesting(false)
                    .position(x: plan.desktop.midX, y: plan.desktop.midY)
                if acceptsInput {
                    if let lens = plan.lens, let zoom = plan.zoomFrame(following: cursor) {
                        Label("光标放大   2×", systemImage: "scope")
                            .font(.caption.weight(.medium)).foregroundStyle(.mint)
                            .position(x: lens.midX, y: lens.minY - DeskPresentation.labelHeight / 2)
                        picture()
                            .frame(width: zoom.width, height: zoom.height)
                            .offset(x: zoom.minX, y: zoom.minY)
                            .frame(width: lens.width, height: lens.height, alignment: .topLeading)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .allowsHitTesting(false).accessibilityHidden(true)
                            .position(x: lens.midX, y: lens.midY)
                    }
                }
                surface(.direct)
                    .frame(width: plan.desktop.width, height: plan.desktop.height)
                    .position(x: plan.desktop.midX, y: plan.desktop.midY)
                panel(layout, plan: plan)
                    .frame(width: layout.controls.width, height: layout.controls.height)
                    .background {
                        if layout.controls.intersects(layout.display) {
                            Capsule().fill(.black.opacity(0.68))
                        }
                    }
                    .clipped()
                    .position(x: layout.controls.midX, y: layout.controls.midY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onChange(of: viewport, initial: true) { _, value in
                router.update(value).forEach(send)
                if !value.enabled { typing = false }
                zoom = router.zoom
            }
            .onDisappear { typing = false; router.cancel().forEach(send) }
        }
        .ignoresSafeArea(.container, edges: edgeVideo ? .horizontal : [])
        .statusBarHidden(edgeVideo)
        .background(Color(red: 0.035, green: 0.046, blue: 0.069), ignoresSafeAreaEdges: .all)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private func surface(_ mode: PointerGesture.Surface) -> some View {
        TouchSurface(surface: mode, cursor: cursor, router: router, acceptsInput: acceptsInput,
                     supportsRightClick: session.offline || session.supportsRightClick, send: send) {
            if zoom != $0 { zoom = $0 }
        }
    }

    @ViewBuilder private var sessionIndicator: some View {
        if zoom.factor > 1 {
            let value = String(format: "%.1f×", Double(zoom.factor))
            Button {
                router.resetZoom().forEach(send)
                zoom = router.zoom
            } label: {
                Text(value)
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 5)
                    .foregroundStyle(Color.mint)
                    .background(Color.mint.opacity(0.14), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("还原桌面到原始大小")
            .accessibilityValue("\(Int((zoom.factor * 100).rounded()))%")
            .accessibilityIdentifier("resetZoom")
        } else {
            Image(systemName: session.action == nil || session.offline ? "display" : "lock.shield.fill")
                .font(.title3).foregroundStyle(.mint).accessibilityHidden(true)
        }
    }

    private func panel(_ layout: DeskLayout, plan: DeskPresentation) -> some View {
        VStack(spacing: 0) {
            if layout.hasPad && !acceptsInput { Spacer() }
            HStack(spacing: layout.controls.width < 300 ? 1 : 6) {
                if typing, acceptsInput, phase == .active, let type = session.keyboard {
                    RemoteEditor(send: type) { typing = false }
                        .frame(minWidth: 72, maxWidth: .infinity).frame(height: 38)
                        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                    Button { typing = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.title3).foregroundStyle(.mint).frame(width: 44, height: 44)
                    }.accessibilityLabel("收起键盘").accessibilityIdentifier("hideKeyboard")
                } else {
                    if layout.controls.width >= 296 || zoom.factor > 1 { sessionIndicator }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title).font(.subheadline.bold())
                        Text(session.detail).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.76))
                    }.lineLimit(1).minimumScaleFactor(0.76)
                    Spacer(minLength: 0)
                    if layout.controls.width > 610 && acceptsInput {
                        readout
                    }
                    if acceptsInput && session.keyboard != nil {
                        Button {
                            router.cancel().forEach(send)
                            typing = true
                        } label: {
                            Image(systemName: "keyboard").font(.title3).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("用手机键盘输入")
                        .accessibilityHint("先在 Mac 点选输入位置")
                        .accessibilityIdentifier("showKeyboard")
                    }
                    if acceptsInput && plan.canMagnify {
                        Button {
                            router.cancel().forEach(send)
                            magnify.toggle()
                        } label: {
                            Image(systemName: magnify ? "minus.magnifyingglass" : "plus.magnifyingglass")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(magnify ? "关闭光标放大" : "打开放大预览")
                        .accessibilityIdentifier("lens")
                    }
                    if !layout.divided || layout.mode == .tabletop || !acceptsInput {
                        Button {
                            router.cancel().forEach(send)
                            edgeVideo.toggle()
                        } label: {
                            Image(systemName: edgeVideo ? "arrow.down.right.and.arrow.up.left" : "arrow.left.and.right")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(edgeVideo ? "看全桌面" : "铺满屏幕宽度")
                        .accessibilityIdentifier("edgeVideo")
                    }
                    if layout.divided {
                        Button {
                            router.cancel().forEach(send)
                            swapped.toggle()
                        } label: {
                            Image(systemName: layout.mode == .book ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("交换画面和操作区").accessibilityIdentifier("swap")
                    } else if acceptsInput {
                        Button {
                            router.cancel().forEach(send)
                            preferPad = !layout.hasPad
                        } label: {
                            Image(systemName: layout.hasPad ? "arrow.up.left.and.arrow.down.right" : "hand.draw")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(layout.hasPad ? "收起触控板" : "展开触控板")
                        .accessibilityIdentifier("togglePad")
                    }
                }
                if let action = session.action {
                    Button {
                        router.cancel().forEach(send)
                        action()
                    } label: {
                        Image(systemName: session.offline ? "xmark.circle.fill" : session.connected ? "stop.circle.fill" : "arrow.clockwise.circle.fill")
                            .font(.title2).foregroundStyle(session.connected ? .orange : .mint)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel(session.offline ? "返回配对" : session.connected ? "断开" : "重新连接")
                    .accessibilityIdentifier("sessionAction")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, layout.controls.width > 295 ? 14 : 5)
            .frame(height: 56)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            if layout.hasPad {
                if acceptsInput {
                    pad(layout)
                        .padding(.horizontal, 12).padding(.bottom, 10)
                } else {
                    Text("输入已关闭").font(.callout).foregroundStyle(.white.opacity(0.76))
                    Spacer()
                }
            }
        }
        .background(Color.white.opacity(0.035))
    }

    private var readout: some View {
        Text("X \(Int(cursor.x))   Y \(Int(cursor.y))   滚动 \(scroll)")
            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.76))
            .accessibilityIdentifier("coordinates")
    }

    private func pad(_ layout: DeskLayout) -> some View {
        let spacious = layout.controls.height > 244
        return ZStack {
            RoundedRectangle(cornerRadius: 23).fill(Color(red: 0.11, green: 0.145, blue: 0.19))
            Canvas { context, size in
                for x in stride(from: 12.0, to: size.width, by: 18) {
                    for y in stride(from: 12.0, to: size.height, by: 18) {
                        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)),
                                     with: .color(.white.opacity(0.15)))
                    }
                }
            }
            VStack(spacing: 7) {
                if spacious {
                    Image(systemName: "hand.draw").font(.title).foregroundStyle(.mint)
                    Text("触控板").font(.headline)
                }
                Text("单指移动   ·   双指滚动   ·   三指拖动")
                    .font(.footnote).foregroundStyle(.white.opacity(0.76)).minimumScaleFactor(0.7).lineLimit(1)
                if (session.offline || session.supportsRightClick) && layout.controls.height >= 162 {
                    Text("单指轻点左键   ·   双指轻点右键")
                        .font(.footnote).foregroundStyle(.white.opacity(0.76))
                        .minimumScaleFactor(0.7).lineLimit(1).accessibilityIdentifier("clickHints")
                }
                if layout.controls.width <= 490 { readout }
            }.padding(.horizontal, 8).dynamicTypeSize(...DynamicTypeSize.xLarge)
            surface(.trackpad)
        }
        .clipShape(RoundedRectangle(cornerRadius: 23))
        .overlay { RoundedRectangle(cornerRadius: 23).stroke(.white.opacity(0.14)).allowsHitTesting(false) }
    }
}

private struct TouchSurface: UIViewRepresentable {
    let surface: PointerGesture.Surface
    let cursor: CGPoint
    let router: GestureRouter
    let acceptsInput: Bool
    let supportsRightClick: Bool
    let send: (PointerAction) -> Void
    let zoomChanged: (DesktopZoom) -> Void

    func makeUIView(context: Context) -> Pad {
        let pad = Pad()
        pad.isMultipleTouchEnabled = true
        pad.router = router
        pad.surface = surface
        pad.isAccessibilityElement = true
        pad.accessibilityTraits = .allowsDirectInteraction
        return pad
    }
    func updateUIView(_ view: Pad, context: Context) {
        view.cursor = cursor
        view.send = send
        view.zoomChanged = zoomChanged
        if surface == .direct {
            view.accessibilityIdentifier = acceptsInput ? "desktop" : "desktopZoom"
            view.accessibilityLabel = acceptsInput ? "桌面" : "只读桌面"
            view.accessibilityHint = "双指捏合缩放，放大后双指平移。点倍率还原。"
        } else {
            view.accessibilityIdentifier = "trackpad"
            view.accessibilityLabel = "触控板"
            view.accessibilityHint = supportsRightClick ? "单指轻点左键，双指轻点右键。单指移动，双指滚动，三指拖动。" : "轻点点击，单指移动，双指滚动，三指拖动。"
        }
    }
}

private final class Pad: UIView {
    weak var router: GestureRouter?
    var send: (PointerAction) -> Void = { _ in }
    var zoomChanged: (DesktopZoom) -> Void = { _ in }
    var cursor = CGPoint.zero
    var surface = PointerGesture.Surface.direct
    private var fingers = Set<UITouch>()
    private var token = UUID()

    private var contacts: [ObjectIdentifier: CGPoint] {
        guard surface == .trackpad else { return [:] }
        return Dictionary(uniqueKeysWithValues: fingers.map { (ObjectIdentifier($0), $0.location(in: self)) })
    }

    private var span: CGFloat? {
        guard fingers.count == 2 else { return nil }
        let points = fingers.map { $0.location(in: self) }
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    private func center() -> CGPoint {
        let points = fingers.map { $0.location(in: self) }
        return CGPoint(x: points.map(\.x).reduce(0,+) / CGFloat(points.count),
                       y: points.map(\.y).reduce(0,+) / CGFloat(points.count))
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let first = fingers.isEmpty
        if first { token = UUID() }
        fingers.formUnion(touches)
        guard let router, !fingers.isEmpty else { return }
        if fingers.count > 3 ||
            (surface == .direct && fingers.contains { Viewport(bounds.size, source: router.source, fillWidth: router.fillWidth, zoom: router.zoom).point($0.location(in: self)) == nil }) {
            router.cancel(token).forEach(send)
            return
        }
        router.begin(token, first: first, point: center(), count: fingers.count, size: bounds.size,
                     surface: surface, cursor: cursor, time: event?.timestamp ?? 0, span: span, contacts: contacts).forEach(send)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let router, !fingers.isEmpty else { return }
        router.move(token, point: center(), size: bounds.size, time: event?.timestamp ?? 0, span: span, contacts: contacts).forEach(send)
        if surface == .direct, fingers.count == 2 { zoomChanged(router.zoom) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let lastPositions = contacts
        fingers.subtract(touches)
        router?.end(token, size: bounds.size, time: event?.timestamp ?? 0,
                    contacts: lastPositions, remaining: fingers.count).forEach(send)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.subtract(touches)
        router?.cancel(token).forEach(send)
    }
}
