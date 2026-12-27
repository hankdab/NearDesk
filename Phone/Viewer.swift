#if targetEnvironment(simulator) && DEBUG
import SwiftUI
import CoreImage
import CryptoKit

final class ViewerState: ObservableObject {
    @Published var state = "等待配对"
    @Published var image: CGImage?
    @Published var controlling = false
    @Published var cursor = CGPoint(x: 320,y: 180)
    @Published var scroll = 0
    @Published var frames = 0
    @Published var active = false
    private var pressed = false
    private var link: Link?
    private let context = CIContext()

    func connect(_ port: UInt16) {
        guard !active else { return }
        do {
            let creds = try Credentials(Bundle.main.bundleURL.appendingPathComponent("LabPhone"))
            let c = Link(creds, port)
            let decoder = Decoder()
            link = c
            active = true
            frames = 0
            cursor = CGPoint(x: 320,y: 180)
            scroll = 0
            state = "等待 Mac 确认"
            c.closed = { [weak self] in
                guard let self else { return }
                if state != "已拒绝" { state = "已断开或认证失败" }
                active = false
                pressed = false
                controlling = false
                image = nil
                link = nil
            }
            c.received = { [weak self, weak c] msg in
                guard let self else { return }
                switch msg {
                case .view: state = "只读观看"
                case .control: state = "模拟控制"; controlling = true
                case .rejected: state = "已拒绝"; c?.stop()
                case .position(let x,let y,let offset):
                    cursor = CGPoint(x: x,y: y)
                    scroll = offset
                case .video(let i,let a,let b,let data):
                    do {
                        try decoder.decode(i,a,b,data) { [weak self, weak c] buffer, _ in
                            DispatchQueue.main.async {
                                guard let self, let c, self.link === c else { return }
                                let frame = CIImage(cvPixelBuffer: buffer)
                                self.image = self.context.createCGImage(frame, from: frame.extent)
                                self.frames += 1
                            }
                        }
                    } catch { c?.stop() }
                case .released: break
                default: c?.stop()
                }
            }
            c.start()
            c.send(.request)
        } catch { state = "缺少有效的模拟器测试身份" }
    }
    func stop() { link?.stop() }
    func begin(_ point: CGPoint, _ scroll: Bool) {
        end()
        guard controlling else { return }
        pressed = true
        link?.send(.down(Int(point.x),Int(point.y),scroll))
    }
    func move(_ point: CGPoint) {
        if pressed { link?.send(.move(Int(point.x),Int(point.y))) }
    }
    func end() {
        if pressed { link?.send(.up); pressed = false }
    }

    func handle(_ action: PointerAction) {
        guard controlling else { return }
        switch action {
        case .hover(let point): link?.send(.hover(Int(point.x), Int(point.y)))
        case .down(let point): begin(point, false)
        case .drag(let point): move(point)
        case .rightClick: link?.send(.rightClick)
        case .wheel(let amount): link?.send(.wheel(amount))
        case .up: end()
        }
    }
}

struct Viewer: View {
    let port: UInt16
    @StateObject private var model = ViewerState()
    @Environment(\.scenePhase) var phase
    var body: some View {
        let info = SessionInfo(title: model.state, detail: "回环 · H.264 · \(model.frames) 帧",
                               connected: model.active, action: {
            if model.active { model.stop() } else { model.connect(port) }
        })
        DeskConsole(session: info, cursor: model.cursor, scroll: model.scroll,
                    acceptsInput: model.controlling && model.image != nil, send: model.handle) {
            if let image = model.image {
                GeometryReader { geo in
                    Image(decorative: image, scale: 1).resizable()
                    if model.controlling {
                        Circle().fill(.blue).stroke(.white, lineWidth: 2)
                            .frame(width: 18, height: 18)
                            .position(x: model.cursor.x * geo.size.width / Viewport.size.width,
                                      y: model.cursor.y * geo.size.height / Viewport.size.height)
                    }
                }
            } else {
                Text("NearDesk   /   本机合成流").font(.title3)
            }
        }
        .onAppear { model.connect(port) }
        .onChange(of: phase) { _, value in if value == .background { model.stop() } }
    }
}
#endif
