import SwiftUI
import NearDeskKit
import CoreImage
import AVFAudio

final class PhoneSession: ObservableObject {
    @Published var identity: SessionIdentity?
    @Published var text = ""
    @Published var message = ""
    @Published var status = ""
    @Published var image: CVPixelBuffer?
    @Published var controlling = false
    @Published private(set) var keyboardSender: ((KeyboardInput) -> Void)?
    @Published var cursor = CGPoint.zero
    @Published var scroll = 0
    @Published var busy = false
    @Published private(set) var displayOptions: [DisplayOption] = []
    @Published var automaticSingle = UserDefaults.standard.object(forKey: "NearDesk.automaticSingle") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticSingle, forKey: "NearDesk.automaticSingle") }
    }

    // The control grant is necessary, but never starts a microphone.
    @Published private(set) var voiceAvailable = false
    @Published private(set) var voiceState = PhoneVoiceState.off
    @Published var voiceNotice: String?
    private var voiceRequest: VoiceRequest?
    private var microphone: PhoneMicrophone?
    private var permissionCheck: UUID?

    var voiceAction: PhoneVoiceAction? {
        guard voiceAvailable, controlling, !demo, image != nil else { return nil }
        return PhoneVoiceAction(state: voiceState, choose: requestVoice, stop: stopVoice)
    }

    private func requestVoice(_ route: VoiceRoute) {
        guard voiceAvailable, controlling, !demo, image != nil, let view = session,
              voiceRequest == nil, permissionCheck == nil, UIApplication.shared.applicationState == .active,
              view.canAskForVoice(in: book) else { return }
        voiceNotice = nil
        // Consent to an OS permission alone never starts a recording. Even
        // a late callback can only show an explanation for the same session.
        guard !route.usesMicrophone || AVAudioApplication.shared.recordPermission == .granted else {
            let check = UUID()
            permissionCheck = check
            AVAudioApplication.requestRecordPermission { [weak self, weak view] granted in
                DispatchQueue.main.async {
                    guard let self, let view, self.session === view, self.permissionCheck == check else { return }
                    self.permissionCheck = nil
                    self.voiceNotice = granted ? "权限已就绪，尚未开麦。请再点麦克风，选择本次用途。"
                        : "没有麦克风权限，未采集声音。可在 iPhone 的隐私设置中允许 NearDesk 使用麦克风。"
                }
            }
            return
        }
        let request = VoiceRequest(route: route)
        voiceRequest = request
        voiceState = .waiting
        if !view.beginVoice(request, in: book), voiceRequest == request {
            voiceEnded(.declined)
        }
    }

    func stopVoice() {
        guard voiceRequest != nil else { return }
        session?.endVoice()
        resetVoice()
    }

    func pauseVoice() {
        guard voiceRequest != nil else { return }
        session?.endVoice(.interrupted)
        resetVoice()
    }

    private func resetVoice() {
        voiceRequest = nil
        let previous = microphone
        microphone = nil
        previous?.stop()
        voiceState = .off
    }

    private func voiceEnded(_ reason: VoiceEnd) {
        guard let request = voiceRequest else { return }
        resetVoice()
        if request.route == .probe {
            switch reason {
            case .stopped: break
            case .invalid: voiceNotice = "合成帧不匹配，自检未通过。"
            case .timeout: voiceNotice = "合成帧或回执超时，自检未完成。"
            case .declined: voiceNotice = "Mac 未允许本次自检。"
            default: voiceNotice = "自检中断，未采集声音。"
            }
            return
        }
        switch reason {
        case .declined: voiceNotice = "无法开启语音。请检查两端已保存配对并允许控制。"
        case .unavailable:
            voiceNotice = request.route == .blackHole2ch
                ? "Mac 无法安全使用 BlackHole 2ch，未改用扬声器。可另选「仅测电平」。"
                : "Mac 暂时无法接收，麦克风已关闭。"
        case .timeout: voiceNotice = "语音连接超时，麦克风已关闭。"
        case .invalid: voiceNotice = "语音数据异常，麦克风已关闭。"
        case .interrupted: voiceNotice = "手机不在前台、音频中断或内建麦克风不可用，语音已停止。"
        case .stopped: break
        }
    }

    private func connectVoice(to view: ViewingSession) {
        view.onVoiceEnd = { [weak self, weak view] reason in
            guard let self, let view, self.session === view else { return }
            self.voiceEnded(reason)
        }
        view.onVoiceAllowed = { [weak self, weak view] request in
            guard let self, let view, self.session === view, self.voiceRequest == request else { return }
            guard self.voiceState == .waiting, self.remember, self.controlling, !self.demo,
                  UIApplication.shared.applicationState == .active,
                  view.canAskForVoice(in: self.book) else { view.endVoice(.interrupted); return }
            guard request.route.usesMicrophone else {
                self.voiceState = .received(.probe)
                return
            }
            let mic = PhoneMicrophone()
            self.microphone = mic
            mic.onFrame = { [weak self, weak view] data in
                guard let self, let view, self.session === view, self.voiceRequest == request,
                      self.controlling, !self.demo else { return }
                guard UIApplication.shared.applicationState == .active else { self.pauseVoice(); return }
                view.sendVoice(data, for: request)
            }
            mic.onFailure = { [weak self, weak view] in
                guard let self, let view, self.session === view, self.voiceRequest == request else { return }
                view.endVoice(.interrupted)
            }
            do {
                self.voiceState = .sending
                try mic.start()
            } catch {
                if self.voiceRequest == request { view.endVoice(.interrupted) }
            }
        }
        view.onProbeComplete = { [weak self, weak view] in
            guard let self, let view, self.session === view, self.voiceRequest == nil else { return }
            self.voiceNotice = "传输自检通过，Mac 已逐帧核对并回执 150/150。未开麦，未验证音频设备或 Skydive。"
        }
        view.onVoiceConfirmed = { [weak self, weak view] request in
            guard let self, let view, self.session === view, self.voiceRequest == request,
                  self.voiceState == .sending else { return }
            self.voiceState = .received(request.route)
        }
    }

    func selectDisplay(_ option: DisplayOption) {
        guard busy, image == nil, displayOptions.contains(option), let session else { return }
        displayOptions = []
        status = "正在打开所选屏幕"
        if !session.selectDisplay(option.id) { disconnect() }
    }
    @Published private(set) var connectedAlias: String?
    @Published private(set) var decodedRate: Int?
    private(set) var targetRate = 30
    private var rateTimer: Timer?
    private var pictureCount = 0
    private var awaitedDevice: SavedDevice?

    var newMacs: [Nearby] {
        let known = Set(devices.map(\.peer))
        return nearby.filter { !known.contains($0.pin) }
    }

    func rename(_ device: SavedDevice, to name: String) {
        guard !busy, identity == nil, devices.contains(device) else { return }
        do {
            devices = try book.rename(device, to: name)
            message = ""
        } catch { message = "未能保存名称。请重新打开 NearDesk 并检查钥匙串。" }
    }

    private func trackRate() {
        rateTimer?.invalidate()
        pictureCount = 0
        decodedRate = nil
        var last = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now > last else { return }
            decodedRate = Int((Double(pictureCount) / (now - last)).rounded())
            pictureCount = 0
            last = now
        }
        rateTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private(set) var size = Viewport.size
    private(set) var demo = false
    private var session: ViewingSession?
    var supportsRightClick: Bool { session?.supportsRightClick == true }
    private let book = DeviceBook(.phone)
    @Published var devices: [SavedDevice] = []
    @Published var remember = true
    private var saveFailure = false
    private let discovery = NearbyService()
    private var visible = false
    private var scanning = false
    private var lookup: (offer: Nearby, request: Nearby)?
    private var requestTimeout: DispatchWorkItem?
    @Published private(set) var nearby: [Nearby] = []
    @Published private(set) var scanNotice = ""
    @Published private(set) var checking: [String] = []

    func browse(refresh: Bool = false) {
        visible = true
        guard !busy, identity == nil, refresh || !scanning else { return }
        stopDiscovery()
        scanNotice = ""
        #if targetEnvironment(simulator) && DEBUG
        // A simulator cannot exercise the two physical Wi-Fi interfaces.
        // UI and loopback suites must never advertise on the user's LAN.
        if !ProcessInfo.processInfo.arguments.contains("-bonjour-ui") { return }
        #endif
        scanning = true
        discovery.onProblem = { [weak self] in
            guard let self, visible else { return }
            let hint = "请在「设置 → NearDesk」允许本地网络，并确认两端连在同一 Wi-Fi。"
            if lookup != nil { fail(hint) } else { scanNotice = hint }
        }
        discovery.onBrowserReady = { [weak self] in self?.scanNotice = "" }
        discovery.onChange = { [weak self] items in self?.discovered(items) }
        discovery.browse(.mac)
    }

    private func stopDiscovery() {
        scanning = false
        requestTimeout?.cancel()
        requestTimeout = nil
        lookup = nil
        awaitedDevice = nil
        checking = []
        discovery.stop()
        nearby = []
    }

    func suspend() {
        visible = false
        stopDiscovery()
        disconnect()
    }

    private func discovered(_ items: [Nearby]) {
        guard visible, scanning else { return }
        if let (offer, request) = lookup, let identity {
            for item in items where item.kind == .ready && item.id == offer.id && item.ticket == request.ticket {
                guard let invite = try? offer.invitation(response: item, to: request, phone: identity) else { continue }
                do {
                    let peer = try Peer.connect(invite, identity: identity)
                    start(peer, confirmed: invite)
                } catch { fail(error.localizedDescription) }
                return
            }
            return
        }
        nearby = Nearby.availableMacs(items, saved: Set(devices.map(\.peer)))
        if !nearby.isEmpty { scanNotice = "" }
        if let target = awaitedDevice, let match = nearby.first(where: { $0.pin == target.peer }) {
            requestTimeout?.cancel()
            awaitedDevice = nil
            busy = false
            request(match)
        }
    }

    func request(_ offer: Nearby) {
        guard !busy, visible, scanning, nearby.contains(offer) else { return }
        guard let local = LocalAddress.route(to: offer.address) else {
            message = "Mac 的网络地址已变化，正在重新查找。"
            browse(refresh: true)
            return
        }
        do {
            let saved = devices.first { $0.peer == offer.pin }
            let phone = try (remember || saved != nil) ? book.identity() : SessionIdentity(.phone)
            if let saved { try book.verify(saved, identity: phone) }
            let request = try offer.request(from: phone, on: local)
            identity = phone
            lookup = (offer, request)
            busy = true
            message = ""
            status = saved == nil ? "在 Mac 核对以下两行，点「一致，配对」" : "正在连接 " + (saved?.displayName ?? "Mac")
            let labels = ["Mac     \(offer.pin.label)", "iPhone  \(phone.fingerprint.label)"]
            if saved == nil { checking = labels }
            else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, lookup?.request.ticket == request.ticket else { return }
                    status = "正在等待 Mac。若 Mac 请求配对，请核对两行。"
                    checking = labels
                }
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, lookup?.request.ticket == request.ticket else { return }
                fail("Mac 未响应或已忽略请求。请确认 Mac 已打开 NearDesk，重新点选。")
            }
            requestTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: timeout)
            try discovery.publish(request, on: local)
        } catch { fail(error.localizedDescription) }
    }

    private func fail(_ reason: String) {
        message = reason
        clear()
    }


    init() {
        do { devices = try book.list() } catch { message = error.localizedDescription }
    }

    func reconnect(_ device: SavedDevice) {
        guard !busy, devices.contains(device) else { return }
        if let match = nearby.first(where: { $0.pin == device.peer }) {
            request(match)
            return
        }
        if scanning {
            awaitedDevice = device
            busy = true
            message = ""
            status = "正在查找 " + device.displayName
            let fallback = DispatchWorkItem { [weak self] in
                guard let self, awaitedDevice == device else { return }
                awaitedDevice = nil
                busy = false
                connectAtLastAddress(device)
            }
            requestTimeout = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: fallback)
            return
        }
        connectAtLastAddress(device)
    }

    private func connectAtLastAddress(_ device: SavedDevice) {
        do {
            let local = try book.identity()
            try book.verify(device, identity: local)
            let destination = try device.destination(for: local)
            let peer = try Peer.connect(destination, identity: local)
            identity = local
            start(peer, confirmed: destination)
        } catch { message = error.localizedDescription }
    }

    func forget(_ device: SavedDevice) {
        guard !busy else { return }
        do {
            try book.forget(device)
            devices = try book.list()
            message = "已移除这台 Mac。"
        } catch { message = error.localizedDescription }
    }

    func cancelPairing() {
        guard !busy else { return }
        identity = nil
        text = ""
        message = ""
        if visible { browse() }
    }

    var invitation: Invitation? {
        guard let identity else { return nil }
        #if targetEnvironment(simulator) && DEBUG
        if ProcessInfo.processInfo.arguments.contains("-loopback-ui") {
            return try? Invitation.testInvitation(text, identity: identity)
        }
        #endif
        return try? Invitation(text: text, for: identity)
    }

    func prepare() {
        guard !busy else { return }
        do {
            identity = try remember ? book.identity() : SessionIdentity(.phone)
            stopDiscovery()
            message = ""
            text = ""
        } catch { message = error.localizedDescription }
    }

    func connect() {
        guard !busy, let identity, let invitation else { message = DeskError.invitation.localizedDescription; return }
        do {
            #if targetEnvironment(simulator) && DEBUG
            if ProcessInfo.processInfo.arguments.contains("-loopback-ui") {
                start(try Peer.testPhone(invitation, identity: identity))
                return
            }
            #endif
            start(try Peer.connect(invitation, identity: identity), confirmed: invitation)
        } catch { message = error.localizedDescription }
    }

    func start(_ peer: Peer, confirmed: Invitation? = nil) {
        stopDiscovery()
        saveFailure = false
        let view = ViewingSession(peer: peer)
        connectedAlias = nil
        session = view
        connectVoice(to: view)
        busy = true
        status = "正在验证 Mac 身份"
        message = ""
        view.onWaiting = { [weak self, weak view] in
            self?.status = "正在进入桌面"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak view] in
                guard let self, let view, session === view, image == nil, status == "正在进入桌面" else { return }
                status = "正在等待 Mac 允许访问。已开启直连时无需再次确认。"
            }
        }
        view.onDisplays = { [weak self, weak view] list in
            guard let self, let view, session === view else { return }
            status = "选择 Mac 屏幕"
            displayOptions = list
            if list.count == 1, automaticSingle, let only = list.first { selectDisplay(only) }
        }
        view.onDecline = { [weak self] in self?.message = "Mac 未同意本次观看。" }
        view.onStart = { [weak self] format, demo in
            guard let self else { return }
            self.demo = demo
            size = format.size
            targetRate = format.framesPerSecond
            cursor = CGPoint(x: format.width / 2, y: format.height / 2)
            status = "正在接收首帧"
        }
        view.onPicture = { [weak self] frame in
            guard let self else { return }
            let first = image == nil
            if first {
                trackRate()
                if let mac = confirmed?.mac { connectedAlias = devices.first { $0.peer == mac }?.alias }
            } else { pictureCount += 1 }
            image = frame
            if first, remember, let confirmed, let identity {
                do {
                    try book.remember(confirmed, as: identity)
                    devices = try book.list()
                } catch { saveFailure = true }
            }
        }
        view.onControl = { [weak self, weak view] allowed in
            guard let self, let view, session === view else { return }
            keyboardSender = allowed ? view.keyboardSender() : nil
            controlling = allowed
            voiceAvailable = allowed && remember && !demo && view.canAskForVoice(in: book)
            if !allowed {
                permissionCheck = nil
                resetVoice()
            }
        }
        view.onClose = { [weak self, weak view] reason in
            guard let self, let view, session === view else { return }
            if message.isEmpty {
                if image == nil && (reason == .transport || reason == .timeout) {
                    message = "连接未成功。确认两端在同一局域网，打开 Mac 端后重新点选。"
                } else { message = reason.localizedDescription }
            }
            if voiceAvailable { message += " 麦克风已关。" }
            if saveFailure { message += " 本次未能保存 Mac，请检查钥匙串。" }
            clear()
        }
        view.start()
    }

    private func clear() {
        permissionCheck = nil
        voiceNotice = nil
        voiceAvailable = false
        resetVoice()
        stopDiscovery()
        session?.onClose = { _ in }
        session = nil
        displayOptions = []
        rateTimer?.invalidate()
        rateTimer = nil
        decodedRate = nil
        connectedAlias = nil
        controlling = false
        keyboardSender = nil
        image = nil
        scroll = 0
        busy = false
        identity = nil
        text = ""
        if visible { browse() }
    }

    func disconnect() {
        guard busy else { return }
        message = voiceAvailable ? "已断开，麦克风已关。" : "已断开。"
        session?.onClose = { _ in }
        session?.stop()
        clear()
    }

    func handle(_ action: PointerAction) {
        guard controlling, let session, image != nil else { return }
        switch action {
        case .hover(let p):
            cursor = p
            session.send(.hover(Int(p.x), Int(p.y)))
        case .drag(let p):
            cursor = p
            session.send(.drag(Int(p.x), Int(p.y)))
        case .down(let p):
            cursor = p
            session.send(.down(Int(p.x), Int(p.y)))
        case .up:
            session.send(.up)
        case .rightClick:
            session.send(.rightClick)
        case .wheel(let delta):
            scroll += delta
            session.send(.wheel(delta))
        }
    }
}
