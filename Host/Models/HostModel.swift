import SwiftUI
import NearDeskKit
import CoreGraphics
import OSLog

final class HostModel: ObservableObject {
    /// Valid only for this unlocked Mac session and this exact screen layout.
    /// A stored preference never carries a live session across connections.
    struct DirectAccess {
        let phone: Fingerprint
        let mac: Fingerprint
        let local: LocalAddress
        let displays: [ChosenDisplay]
    }

    @Published private(set) var direct: DirectAccess?
    @Published private(set) var decodedRate: Int?
    @Published private(set) var screenAllowed = false
    @Published private(set) var screenRequested = false
    @Published private(set) var displaySummary = ""
    @Published var frameRate = UserDefaults.standard.integer(forKey: "NearDesk.frameRate") == 30 ? 30 : 60
    private let newScreen: () -> DisplaySource
    private let newPointer: (ChosenDisplay) -> DisplayPointer
    private let screenAccess: ScreenAccess
    private let consoleReady: () -> Bool
    private var offeredLayout: [ChosenDisplay]?
    private var watchdog: Timer?
    private var stats: Timer?
    private var authenticatedPhone: Fingerprint?
    var hasActivity: Bool { busy }
    var availableForDirect: Bool {
        screenAllowed && permission == .ready && remember && discoverable && selected != nil
    }
    var hasSavedDirect: Bool {
        availableForDirect && devices.contains { $0.permitsDirectControl }
    }
    var canKeepDirect: Bool {
        stage == .watching && !demo && controlling && direct == nil && remember && discoverable
            && devices.contains { $0.peer == authenticatedPhone && !$0.permitsDirectControl }
    }

    enum VoicePhase { case off, pending, waiting, receiving }
    @Published private(set) var voicePhase = VoicePhase.off
    @Published private(set) var voiceRequest: VoiceRequest?
    @Published private(set) var voiceLevel: Float = 0
    @Published private(set) var voiceMessage = ""
    @Published private(set) var voiceMetrics = ""
    private var voiceOutput: VoiceOutput?
    private var receivedBlocks: UInt32 = 0
    private var hasRendered = false
    var voiceDestination: UInt32? { voiceOutput?.destination }
    var voiceStopTitle: String {
        if voicePhase == .pending { return "拒绝" }
        return voiceRequest?.route == .probe ? "停止自检" : "停止语音"
    }
    private var lastMeter: TimeInterval = 0
    private var peak: Float = 0

    var voiceStatus: String {
        if voiceRequest?.route == .probe {
            switch voicePhase {
            case .off: return "传输自检已关"
            case .pending: return "手机请求自检 · 不开麦"
            case .waiting: return "等待合成帧 · 不开麦"
            case .receiving: return "核对合成帧 · 不开麦"
            }
        }
        switch voicePhase {
        case .off: return "手机语音已关"
        case .pending: return "手机请求语音 · 尚未收音"
        case .waiting: return "已允许本次语音 · 等待手机送音"
        case .receiving:
            if voiceRequest?.route == .meter { return "正在收音 · 仅测电平" }
            return hasRendered ? "正在收音 · BlackHole 渲染有进度" : "正在收音 · 等待设备拉取"
        }
    }

    private var voiceEligible: Bool {
        stage == .watching && !demo && controlling && authenticatedPhone != nil && session?.hasControl == true
    }

    private func bindVoice(_ host: HostingSession) {
        host.onVoiceRequest = { [weak self, weak host] request in
            guard let self, let host, self.session === host else { return }
            guard self.voiceEligible, self.consoleReady(), self.voicePhase == .off else {
                host.endVoice(.declined)
                return
            }
            self.voiceMessage = ""
            self.voiceRequest = request
            self.voicePhase = .pending
            if request.route == .blackHole2ch {
                let state = VoiceDevice.find()?.readiness ?? .absent
                guard case .ready = state else {
                    host.endVoice(.unavailable)
                    return
                }
            }
            NSApp?.requestUserAttention(.informationalRequest)
        }
        host.onVoiceBlock = { [weak self, weak host] request, block in
            guard let self, let host, self.session === host, self.voiceEligible,
                  self.voiceRequest == request, self.voicePhase == .waiting || self.voicePhase == .receiving,
                  self.receivedBlocks < UInt32.max else { return false }
            switch request.route {
            case .probe:
                guard self.voiceOutput == nil, self.receivedBlocks < VoiceProbe.count else { return false }
            case .meter:
                guard self.voiceOutput == nil else { return false }
            case .blackHole2ch:
                guard self.voiceOutput?.write(block) == true else { return false }
            }
            self.receivedBlocks += 1
            let now = ProcessInfo.processInfo.systemUptime
            if request.route.usesMicrophone {
                guard let amplitude = VoicePCM.peak(block) else { return false }
                self.peak = max(self.peak, amplitude)
            }
            if self.voicePhase == .waiting || now - self.lastMeter >= 0.1 {
                if self.voicePhase != .receiving { self.voicePhase = .receiving }
                self.voiceLevel = self.peak
                self.peak = 0
                self.lastMeter = now
                self.voiceMetrics = self.metricSummary(request.route)
            }
            return true
        }
        host.onVoiceEnd = { [weak self, weak host] reason in
            guard let self, let host, self.session === host else { return }
            let route = self.voiceRequest?.route
            let received = self.receivedBlocks
            let metrics = route.map { self.metricSummary($0) } ?? ""
            self.resetVoice()
            if route == .probe {
                if received == VoiceProbe.count {
                    self.voiceMessage = "已逐帧核对 150/150，请在手机核对回执。未开麦，未验证 Skydive。"
                } else {
                    self.voiceMessage = "自检未完成 · \(received)/150 · 未开麦。"
                }
                return
            }
            switch reason {
            case .declined: self.voiceMessage = "未允许本次语音。"
            case .unavailable:
                if route == .blackHole2ch {
                    let found = VoiceDevice.find()
                    let state = found?.readiness ?? .absent
                    if case .ready = state {
                        self.voiceMessage = "BlackHole 2ch 初始化、转换或渲染中断，语音已关。"
                    } else { self.voiceMessage = VoiceDevice.preflight(found) + "语音已关。" }
                } else { self.voiceMessage = "手机语音不可用，已停止。" }
            case .invalid: self.voiceMessage = "收到异常音频帧，语音已关。"
            case .timeout: self.voiceMessage = "语音请求或传输超时，语音已关。"
            case .interrupted: self.voiceMessage = "手机音频中断，语音已关。"
            case .stopped: self.voiceMessage = "手机语音已关。"
            }
            if received > 0 { self.voiceMessage += "\n停止前快照 · " + metrics }
        }
    }

    private func metricSummary(_ route: VoiceRoute) -> String {
        if route == .probe { return "已核对 \(receivedBlocks)/\(VoiceProbe.count) · 无音频输出" }
        var value = "收到 \(receivedBlocks) 帧 · 每帧 20 ms"
        if let sink = voiceOutput {
            let counters = sink.counters
            hasRendered = counters.consumed > 0
            value += "\n\(sink.sampleRate) Hz · 每声道已取 \(counters.consumed) / 缓冲 \(counters.queued) / 溢出丢弃 \(counters.dropped) 个采样"
        }
        return value
    }

    /// Deliberately absent from the wire protocol and from the menu shortcuts.
    /// Reject our own posted pointer/keyboard events as a further UI guard.
    func acceptVoice(_ request: VoiceRequest, sourcePID: Int64?) {
        guard let session, voiceRequest == request, voicePhase == .pending else { return }
        guard let sourcePID, sourcePID != Int64(ProcessInfo.processInfo.processIdentifier) else {
            voiceMessage = "请在 Mac 本机点击确认。"
            return
        }
        guard voiceEligible, consoleReady(), screenAccess.allowed(), access.status() == .ready else {
            session.endVoice(.declined)
            return
        }
        if request.route == .blackHole2ch {
            guard let device = VoiceDevice.find(), let sink = try? VoiceOutput.open(device) else {
                session.endVoice(.unavailable)
                return
            }
            voiceOutput = sink
        }
        voiceMessage = ""
        voicePhase = .waiting
        guard session.allowVoice(request) else {
            session.endVoice(.declined)
            resetVoice()
            return
        }
    }

    func stopVoice() {
        session?.endVoice(voicePhase == .pending ? .declined : .stopped)
        resetVoice()
    }

    private func resetVoice() {
        voiceOutput?.stop()
        voiceOutput = nil
        voicePhase = .off
        voiceRequest = nil
        voiceLevel = 0
        receivedBlocks = 0
        hasRendered = false
        voiceMetrics = ""
        peak = 0
        lastMeter = 0
    }

    func requestScreenAccess() {
        checkPermission()
        guard !screenAllowed, !hasActivity || stage == .pending else { return }
        screenRequested = true
        screenAccess.request()
        checkPermission()
    }

    // Only a local UI action (or this owner's one-time migration) can change
    // the policy. No field in a discovery record or network message sets it.
    func setDirect(_ allowed: Bool, for device: SavedDevice) {
        guard !busy, devices.contains(device) else { return }
        if allowed {
            checkPermission()
            guard remember, discoverable, permission == .ready, screenAllowed, consoleReady() else {
                notice = "请先检查本地发现、屏幕录制与鼠标权限。"
                return
            }
        }
        do {
            try updatePreference(allowed, for: device)
            notice = allowed ? "已允许这台手机直连。锁屏时暂停，解锁后可重新点选。" : "下次连接需要在 Mac 确认。"
        } catch {
            if !allowed { blockOnStorageFailure() }
            else { notice = "未能保存直连设置，请检查钥匙串。" }
        }
    }

    private func updatePreference(_ enabled: Bool, for device: SavedDevice) throws {
        devices = try book.setDirectControl(enabled, for: device)
        if enabled { log.notice("Direct preference enabled") }
        else { log.notice("Direct preference disabled") }
    }

    private func blockOnStorageFailure() {
        // If a user's revocation could not be committed, fail closed, including on restart.
        UserDefaults.standard.set(false, forKey: "NearDesk.discoverable")
        discoverable = false
        notice = "钥匙串未保存撤销操作，已关闭本地发现。请先关闭此设备的直连开关，再恢复发现。"
    }

    func keepDirect() {
        guard canKeepDirect, let device = devices.first(where: { $0.peer == authenticatedPhone }) else { return }
        do {
            try updatePreference(true, for: device)
            try armCurrentConnection()
            notice = "已记住这台手机的直连选择。"
        } catch { notice = "无法开启直连，请检查当前手机和授权。" }
    }

    /// This approval lives only for the authenticated connection. Each new tap
    /// creates new display choices and a new control token after the first ACK.
    private func armCurrentConnection() throws {
        guard let pin = authenticatedPhone, let device = devices.first(where: { $0.peer == pin }),
              device.permitsDirectControl, direct == nil, let selected, consoleReady(),
              screenAccess.allowed(), access.status() == .ready, remember, discoverable else {
            throw DeskError.closed
        }
        let identity = try book.identity()
        try book.verify(device, identity: identity)
        let layout = screenAccess.displays()
        guard DisplayOption.valid(layout.map(\.option)), Set(layout.map(\.id)).count == layout.count,
              source?.choice.map({ layout.contains($0) }) ?? true else { throw DeskError.closed }
        direct = DirectAccess(phone: pin, mac: identity.fingerprint, local: selected, displays: layout)
        monitorAccess()
    }

    /// The OS notifications in the app also stop existing streams on lock,
    /// sleep and user switching. Recheck the console when a new peer arrives.
    static func interactiveConsole() -> Bool {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return state[kCGSessionOnConsoleKey as String] as? Bool == true
            && state[kCGSessionLoginDoneKey as String] as? Bool == true
            && state["CGSSessionScreenIsLocked"] as? Bool != true
    }

    private func monitorAccess() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard consoleReady() else { finish("Mac 已锁定或切换用户。"); return }
            guard screenAccess.allowed() else { finish("屏幕录制权限已撤销。"); return }
            if let direct, !valid(direct) {
                finish("权限、屏幕或网络已变化，直连已结束。")
            } else if let offeredLayout, offeredLayout != screenAccess.displays() {
                finish("屏幕布局已变化，请在手机重新连接。")
            } else if source?.validGeometry == false {
                finish("所选屏幕已变化，请在手机重新连接。")
            }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func valid(_ approval: DirectAccess) -> Bool {
        consoleReady() && selected == approval.local && discoverable && remember && access.status() == .ready
            && screenAccess.allowed() && screenAccess.displays() == approval.displays
            && devices.contains { $0.peer == approval.phone && $0.permitsDirectControl }
    }

    private func disarm() {
        if direct != nil { log.notice("Direct access ended") }
        direct = nil
        if source == nil {
            watchdog?.invalidate()
            watchdog = nil
        }
    }

    private func verifyDirect(_ approval: DirectAccess) throws {
        let identity = try book.identity()
        guard let device = try book.list().first(where: { $0.peer == approval.phone }),
              device.permitsDirectControl, authenticatedPhone == approval.phone, approval.mac == identity.fingerprint,
              valid(approval) else { throw DeskError.identity }
        try book.verify(device, identity: identity)
    }

    private func handleRequest(from peer: Peer, recognized: SavedDevice?) {
        guard consoleReady(), let caller = peer.authenticatedPhone, caller == authenticatedPhone else {
            finish("Mac 当前不可用。")
            return
        }
        stage = .pending
        guard let recognized else {
            NSApp?.requestUserAttention(.informationalRequest)
            return
        }
        do {
            guard recognized.peer == caller, devices.contains(recognized) else { throw DeskError.identity }
            try book.verify(recognized, identity: book.identity())
            guard recognized.permitsDirectControl, remember, discoverable else {
                NSApp?.requestUserAttention(.informationalRequest)
                return
            }
            checkPermission()
            guard screenAllowed, permission == .ready else {
                notice = "系统权限未就绪，未启动直连。请在 Mac 检查授权。"
                NSApp?.requestUserAttention(.informationalRequest)
                return
            }
            try armCurrentConnection()
            guard let direct else { throw DeskError.closed }
            try verifyDirect(direct)
            log.notice("Direct authenticated request")
            chooseScreen(withControl: true)
        } catch { finish("设备身份或直连许可已变化，连接已结束。") }
    }

    private func startDisplay(_ stream: DisplaySource) throws {
        guard let session, stage == .choosing || stage == .pending, stream.validGeometry,
              let display = stream.choice else { throw DeskError.closed }
        let format = try VideoSize(fitting: display.bounds.size, framesPerSecond: frameRate)
        let target = newPointer(display)
        source = stream
        mouse = target
        size = "\(format.width) × \(format.height)"
        stage = .starting
        try session.approve(format: format, display: display.bounds, demo: false,
                            voiceBook: attempt?.requestsLeaf == true ? nil : book) { [weak self, target] event in
            if !target.post(event) { self?.finish("屏幕或控制权限已变化。") }
        }
        stream.onImage = { [weak session] image in session?.offer(image) }
        try stream.start(format)
    }

    private func measureRate() {
        guard let session else { return }
        stats?.invalidate()
        let start = ProcessInfo.processInfo.systemUptime
        var previous = start
        var total = session.decodedFrames
        var offered = session.offeredFrames
        var transmitted = session.transmittedFrames
        var intervals = 0
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self, weak session] timer in
            guard let self, let session else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now > previous else { return }
            let rate = Int((Double(session.decodedFrames &- total) / (now - previous)).rounded())
            let sourceRate = Int((Double(session.offeredFrames &- offered) / (now - previous)).rounded())
            let sentRate = Int((Double(session.transmittedFrames &- transmitted) / (now - previous)).rounded())
            offered = session.offeredFrames
            transmitted = session.transmittedFrames
            decodedRate = rate
            previous = now
            total = session.decodedFrames
            intervals += 1
            if intervals == 3 || intervals.isMultiple(of: 15) {
                log.notice("Video capture=\(sourceRate, privacy: .public) sent=\(sentRate, privacy: .public)")
                log.notice("Video target=\(self.frameRate, privacy: .public) decodedPerSecond=\(rate, privacy: .public)")
            }
        }
        stats = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    enum Stage { case idle, opening, inviting, authenticating, pending, choosing, starting, watching }
    @Published private(set) var stage = Stage.idle
    @Published var phoneKey = ""
    @Published var selected: LocalAddress?
    @Published var addresses: [LocalAddress] = []
    @Published var invite: Invitation?
    @Published var notice = ""
    @Published var controlling = false
    @Published var demo = false
    @Published var size = ""
    @Published var pairedPhone = ""
    @Published var devices: [SavedDevice] = []
    @Published var remember = true
    @Published private(set) var permission: ControlAccess.State = .needsPermission
    @Published private(set) var known = false
    @Published private(set) var permissionRequested = false
    private var requestedControl = false
    private var lastPermission: ControlAccess.State?
    private let access: ControlAccess
    private let book: DeviceBook
    private var pendingTrust: (SessionIdentity, Invitation)?
    private var selection: SavedDevice?
    private let log = Logger(subsystem: "local.neardesk.voicelab.host", category: "Session")
    private var window: PairingWindow?

    init(book: DeviceBook = DeviceBook(.mac), access: ControlAccess = ControlAccess(),
         screenAccess: ScreenAccess = ScreenAccess(),
         consoleReady: @escaping () -> Bool = HostModel.interactiveConsole,
         screen: @escaping () -> DisplaySource = { ScreenSource() },
         pointer: @escaping (ChosenDisplay) -> DisplayPointer = { LocalMouse(displayID: $0.id, bounds: $0.bounds) }) {
        self.consoleReady = consoleReady
        self.screenAccess = screenAccess
        self.newScreen = screen
        self.newPointer = pointer
        self.book = book
        self.access = access
    }

    func checkPermission() {
        let allowed = screenAccess.allowed()
        if screenAllowed != allowed {
            screenAllowed = allowed
            log.notice("Screen access ready=\(allowed, privacy: .public)")
        }
        if allowed { screenRequested = false }
        if !allowed && (direct != nil || offeredLayout != nil) {
            finish("屏幕录制权限已撤销。")
            return
        }
        let state = access.status()
        if permission != state { permission = state }
        if state == .ready {
            permissionRequested = false
        } else if controlling && !demo {
            disableControl()
            notice = "系统鼠标权限已撤销，继续只读观看。"
        }
        if lastPermission != state {
            lastPermission = state
            log.notice("Event access ready=\(state == .ready, privacy: .public) restartSuggested=\(state == .needsRestart, privacy: .public)")
        }
    }

    func requestPermission() {
        checkPermission()
        guard permission != .ready else { return }
        permissionRequested = true
        log.notice("Event access request by local user")
        access.ask()
        checkPermission()
    }

    func forget(_ device: SavedDevice) {
        guard !busy else { return }
        do {
            if direct?.phone == device.peer { disarm() }
            try book.forget(device)
            devices = try book.list()
            notice = "已移除这部手机。下次需要在本机重新确认配对。"
        } catch { notice = error.localizedDescription }
    }

    func waitFor(_ device: SavedDevice) {
        guard !hasActivity, devices.contains(device) else { return }
        remember = true
        if let previous = addresses.first(where: { $0.text == device.address }) { selected = previous }
        phoneKey = device.peer.value
        selection = device
        create()
        if !busy { selection = nil; phoneKey = "" }
    }

    func pasteAndCreate() {
        guard !busy else { return }
        guard let raw = NSPasteboard.general.string(forType: .string), let pin = Fingerprint(raw) else {
            notice = "请先在 iPhone 点「备用配对 · 复制指纹」，或在此手动输入完整指纹。"
            return
        }
        phoneKey = pin.value
        create()
    }
    private let discovery = NearbyService()
    private var serviceActive = false
    private var heartbeat: Timer?
    private var currentIdentity: SessionIdentity?
    private var attempt: Nearby?
    @Published private(set) var beacon: Nearby?
    @Published private(set) var incoming: Nearby?
    @Published private(set) var discoveryIssue = ""
    @Published private(set) var advertising = false
    // The lab supports a first, local-only route check before enabling Bonjour.
    @Published var discoverable = UserDefaults.standard.object(forKey: "NearDesk.discoverable") as? Bool ?? false
    var automaticPairing: Bool { attempt != nil }
    // A phone that forgot a Mac locally must still be able to compare the
    // full pair when the Mac has retained the old, independently saved key.
    var comparisonForPendingTLS: String? {
        guard let attempt, attempt.requestsLeaf, let beacon else { return nil }
        return "Mac\n\(beacon.pin.value)\n手机\n\(attempt.pin.value)"
    }

    #if NEARDESK_PERSONAL_UPGRADE
    /// Explicitly requested for this local upgrade. Normal builds only use
    /// the saved switch and never promote an existing device on their own.
    private func adoptPersonalDuo() {
        let key = "NearDesk.appliedPersonalDuoUpgrade.8"
        guard !UserDefaults.standard.bool(forKey: key), consoleReady(), screenAllowed,
              permission == .ready, discoverable, remember else { return }
        do {
            let adopted = try book.adoptSoleLegacyPhone()
            devices = try book.list()
            UserDefaults.standard.set(true, forKey: key)
            if adopted {
                log.notice("Personal Duo preference saved")
                notice = "已为原来配对的这台 Duo 保存直连设置，可在设备旁随时关闭。"
            } else if devices.count > 1 && !devices.contains(where: { $0.permitsDirectControl }) {
                log.notice("Multiple saved phones require selection")
                notice = "有多台已保存的手机，请只为你要使用的那台打开「直连控制」。"
            }
        } catch { notice = "无法确认原来的手机，请检查钥匙串。未自动开启直连。" }
    }
    #endif

    func resumeDiscovery() {
        serviceActive = true
        guard !busy else { return }
        refresh()
        #if NEARDESK_PERSONAL_UPGRADE
        adoptPersonalDuo()
        #endif
        if hasSavedDirect && consoleReady() { log.notice("Saved direct ready") }
        restartDiscovery()
    }

    func suspendDiscovery() {
        serviceActive = false
        endDiscovery()
        stop()
    }

    func endDiscovery() {
        heartbeat?.invalidate()
        heartbeat = nil
        discovery.stop()
        currentIdentity = nil
        incoming = nil
        beacon = nil
        advertising = false
    }

    func restartDiscovery() {
        guard !busy else { return }
        endDiscovery()
        discoveryIssue = ""
        guard discoverable, serviceActive, let selected else { return }
        do {
            let identity = try remember ? book.identity() : SessionIdentity(.mac)
            let offer = try Nearby.mac(on: selected, identity: identity)
            currentIdentity = identity
            beacon = offer
            discovery.onPublished = { [weak self] in
                guard let self, beacon == offer else { return }
                if attempt != nil { log.notice("Bonjour reply published"); return }
                advertising = true
                discoveryIssue = ""
                log.notice("Bonjour Mac available")
            }
            discovery.onProblem = { [weak self] in
                guard let self, beacon == offer else { return }
                discoveryIssue = "发现服务暂不可用，请检查本地网络访问权限或使用二维码。"
                log.notice("Bonjour discovery unavailable")
            }
            discovery.onChange = { [weak self] records in
                guard let self, !busy, beacon == offer else { return }
                let hits = records.filter { item in
                    offer.matches(item) && selected.reaches(item.address)
                }
                if let incoming, hits.contains(incoming) { return }
                incoming = hits.first
                guard let request = incoming else { return }
                log.notice("Bonjour request received")
                // Announcements are untrusted. A known pin can only initiate a
                // short TLS handshake with that exact identity. No sharing yet.
                let recognized = devices.first { $0.peer == request.pin }
                if let recognized, (try? book.verify(recognized, identity: identity)) != nil {
                    confirmNearby(request, saved: recognized)
                } else {
                    NSApp?.requestUserAttention(.informationalRequest)
                }
            }
            try discovery.publish(offer, on: selected)
            discovery.browse(.requests)
            heartbeat = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                guard !self.busy else { return }
                if self.incoming?.expired == true || identity.expires.timeIntervalSinceNow < 180 {
                    self.restartDiscovery()
                } else if !LocalAddress.available().contains(selected) {
                    self.resumeDiscovery()
                }
            }
        } catch {
            endDiscovery()
            discoveryIssue = error.localizedDescription
            log.notice("Cannot prepare local device identity or Bonjour")
        }
    }

    func confirmNearby(_ request: Nearby, saved: SavedDevice? = nil) {
        guard serviceActive, discoverable, !busy, request == incoming, let currentIdentity,
              let beacon, beacon.matches(request), currentIdentity.fingerprint == beacon.pin,
              let selected, selected.text == beacon.address else { return }
        if let saved {
            guard saved.peer == request.pin, (try? book.verify(saved, identity: currentIdentity)) != nil else { return }
        }
        attempt = request
        phoneKey = request.pin.value
        selection = saved
        create()
    }

    func declineNearby() {
        guard !busy, incoming != nil else { return }
        restartDiscovery()
        notice = "已忽略本次发现请求。"
    }

    private var session: HostingSession?
    private var source: DisplaySource?
    private var demoSource: DemoSource?
    private var mouse: DisplayPointer?
    private var check: Timer?
    private var stopping = false

    var needsAttention: Bool { (incoming != nil && !busy) || stage == .pending || voicePhase == .pending }
    var menuIcon: String {
        if needsAttention { return "exclamationmark.bubble.fill" }
        if voiceRequest?.route == .probe { return "waveform.path.ecg" }
        if voicePhase != .off { return "mic.fill" }
        if controlling { return "cursorarrow.click.2" }
        if stage == .watching || stage == .starting { return "rectangle.inset.filled.and.person.filled" }
        return hasActivity ? "rectangle.connected.to.line.below" : "display.2"
    }
    var busy: Bool { stage != .idle }
    var canCreate: Bool { !busy && Fingerprint(phoneKey) != nil && selected != nil }
    var status: String {
        switch stage {
        case .idle:
            if hasSavedDirect && incoming == nil && advertising { return "已配对的手机可直连 · 未采集" }
            return incoming != nil ? "等待核对手机" : (advertising ? "附近的手机可发现这台 Mac" : "未连接")
        case .opening: return "正在创建邀请"
        case .inviting: return automaticPairing ? "正在与手机建立加密连接" : "等待手机"
        case .authenticating: return "正在核对请求"
        case .pending: return "手机请求观看"
        case .choosing: return "等待手机 选屏 · 尚未采集"
        case .starting: return "等待手机 解码首帧"
        case .watching:
            if demo { return controlling ? "测试画面 · 模拟控制" : "测试画面 · 只读" }
            return controlling ? "屏幕共享中 · 允许控制" : "屏幕共享中 · 只读"
        }
    }

    func refresh() {
        guard !busy else { return }
        checkPermission()
        do { devices = try book.list() } catch { notice = error.localizedDescription }
        addresses = LocalAddress.available()
        if let selected, addresses.contains(selected) { return }
        selected = addresses.first
    }

    func create() {
        guard canCreate, let pin = Fingerprint(phoneKey), let selected else { return }
        do {
            let identity: SessionIdentity
            if let attempt, let currentIdentity {
                identity = attempt.requestsLeaf ? try currentIdentity.boundForTLS(to: selected) : currentIdentity
            } else {
                endDiscovery()
                identity = try remember ? book.identity() : SessionIdentity(.mac)
            }
            if let selection { try book.verify(selection, identity: identity) }
            known = selection != nil
            let pending = try PairingWindow(identity: identity, phone: pin, on: selected,
                                            preferredPort: attempt == nil ? selection?.port : nil)
            window = pending
            stage = .opening
            pairedPhone = pin.label
            notice = ""
            pending.onInvite = { [weak self] info in
                guard let self else { return }
                invite = info
                if remember { pendingTrust = (identity, info) }
                stage = .inviting
                if let attempt, let beacon {
                    do {
                        try discovery.respond(beacon.ready(for: attempt, invitation: info),
                                              leaf: attempt.requestsLeaf ? identity : nil)
                        log.notice("Bonjour pinned invitation ready")
                        let token = attempt.ticket
                        let wait = max(1, min(18, attempt.deadline?.timeIntervalSinceNow ?? 1))
                        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                            guard let self, self.stage == .inviting, self.attempt?.ticket == token else { return }
                            self.finish("手机未完成连接，请再次点选这台 Mac。")
                        }
                    } catch { finish(error.localizedDescription) }
                }
            }
            pending.onError = { [weak self] error in
                guard let self else { return }
                if error == .network, attempt == nil, let old = selection {
                    finish("")
                    phoneKey = old.peer.value
                    create()
                    if busy { notice = "上次的端口不可用，请用手机扫码更新地址。" }
                } else { finish(error.localizedDescription) }
            }
            let recognized = selection
            pending.onAccept = { [weak self, weak pending] peer in
                guard let self, let pending, window === pending, serviceActive, consoleReady() else {
                    peer.stop()
                    return
                }
                accepted(peer, recognized: recognized)
            }
            try pending.start()
        } catch { finish(error.localizedDescription) }
    }

    func accepted(_ peer: Peer, recognized: SavedDevice? = nil) {
        endDiscovery()
        window = nil
        invite = nil
        phoneKey = ""
        stage = .authenticating
        authenticatedPhone = peer.authenticatedPhone
        let host = HostingSession(accepted: peer)
        session = host
        bindVoice(host)
        host.onRequest = { [weak self, weak peer] in
            guard let self, let peer else { return }
            handleRequest(from: peer, recognized: recognized)
        }
        host.onClose = { [weak self] error in
            guard let self else { return }
            let resumable = error == .closed || error == .transport || error == .timeout
            finish(error.localizedDescription, keepDirect: resumable && [.choosing, .starting, .watching].contains(stage))
        }
        host.onFirstPicture = { [weak self] in
            guard let self, stage == .starting else { return }
            if let direct, (try? verifyDirect(direct)) == nil {
                finish("直连权限已失效。")
                return
            }
            stage = .watching
            measureRate()
            log.notice("First decoded frame, demo=\(self.demo, privacy: .public)")
            if let (identity, invite) = pendingTrust {
                pendingTrust = nil
                do {
                    try book.remember(invite, as: identity)
                    devices = try book.list()
                    log.notice("Saved verified device")
                } catch { notice = "本次连接正常，但未保存手机。\(error.localizedDescription)" }
            }
            if requestedControl && !demo {
                if let direct, !valid(direct) {
                    finish("直连许可已结束。")
                    return
                }
                requestedControl = false
                enableControl()
            }
        }
    }

    func reject() {
        guard stage == .pending else { return }
        stage = .authenticating
        session?.onClose = { [weak self] _ in self?.finish("已拒绝观看请求。") }
        session?.decline()
    }

    func approveDemo() {
        guard stage == .pending, let session else { return }
        demo = true
        stage = .starting
        let stream = DemoSource(framesPerSecond: frameRate)
        demoSource = stream
        size = "1280 × 800"
        do {
            try session.approve(format: stream.size, display: CGRect(origin: .zero, size: stream.size.size),
                                demo: true) { [weak stream] in stream?.receive($0) }
            stream.onImage = { [weak session] in session?.offer($0) }
            stream.start()
        } catch { finish(error.localizedDescription) }
    }

    func chooseScreen(withControl: Bool = false) {
        guard stage == .pending, let session, authenticatedPhone != nil, consoleReady() else { return }
        checkPermission()
        guard screenAllowed, !withControl || permission == .ready else {
            if direct != nil { finish("系统授权已变化，直连已结束。") }
            else { notice = "请先检查屏幕录制或控制权限。" }
            return
        }
        let layout = screenAccess.displays()
        let list = layout.map(\.option)
        guard DisplayOption.valid(list), Set(layout.map(\.id)).count == layout.count,
              direct.map({ $0.displays == layout }) ?? true else {
            finish("没有可用屏幕，或屏幕布局已变化。")
            return
        }
        requestedControl = withControl
        notice = ""
        offeredLayout = layout
        stage = .choosing
        monitorAccess()
        do {
            try session.presentDisplays(list) { [weak self, weak session] id in
                guard let self, let session, self.session === session, stage == .choosing else { return }
                guard let index = list.firstIndex(where: { $0.id == id }), layout == screenAccess.displays(),
                      consoleReady(), screenAccess.allowed(), !withControl || access.status() == .ready else {
                    finish("所选屏幕或系统权限已变化。")
                    return
                }
                if let direct {
                    do { try verifyDirect(direct) }
                    catch { finish("直连授权已失效。"); return }
                }
                let display = layout[index]
                let stream = newScreen()
                source = stream
                stream.onSelection = { [weak self, weak stream] in
                    guard let self, let stream, source === stream, stage == .choosing else { return }
                    guard consoleReady(), screenAccess.allowed(), screenAccess.displays() == layout, stream.choice == display,
                          !withControl || access.status() == .ready else {
                        finish("所选屏幕或系统权限已变化。")
                        return
                    }
                    do {
                        if let direct { try verifyDirect(direct) }
                        displaySummary = "屏幕 \(index + 1)" + (display.main ? " · 主屏幕" : "")
                        log.notice("Display selected by phone")
                        try startDisplay(stream)
                    } catch { finish("无法开始共享，请重新连接。") }
                }
                stream.onStop = { [weak self, weak stream] text in
                    guard let self, let stream, source === stream else { return }
                    finish(text)
                }
                stream.select(display)
            }
            log.notice("Display options sent")
        } catch { finish("无法向手机提供屏幕列表。") }
    }

    func enableControl() {
        guard stage == .watching, let session, !controlling, consoleReady() else { return }
        if !demo {
            guard let mouse else { return }
            checkPermission()
            guard permission == .ready else {
                if direct != nil { finish("鼠标事件权限已失效。"); return }
                requestPermission()
                if permission == .ready { notice = "系统已允许。请再确认本次控制。" }
                return
            }
            guard mouse.valid else { finish("所选屏幕已变化。"); return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                guard let self, controlling, mouse.valid == false else { return }
                checkPermission()
                if controlling { finish("所选屏幕已变化。") }
            }
            RunLoop.main.add(timer, forMode: .common)
            check = timer
        }
        notice = ""
        session.setControl(true)
        controlling = session.hasControl
        if controlling { log.notice("Control enabled by host") }
    }

    private func revokePreference() {
        guard let device = devices.first(where: { $0.peer == authenticatedPhone && $0.permitsDirectControl }) else { return }
        do { try updatePreference(false, for: device) }
        catch { blockOnStorageFailure() }
    }

    func revokeDirectAndStop() {
        guard direct != nil else { return }
        revokePreference()
        finish(discoverable ? "已关闭这台手机的直连并断开。" : notice)
    }

    func disableControl() {
        if !demo { revokePreference() }
        disarm()
        check?.invalidate()
        check = nil
        if controlling { log.notice("Control revoked by host") }
        session?.setControl(false)
        mouse?.resetClicks()
        controlling = false
    }

    func displayChanged() {
        let layout = direct?.displays ?? offeredLayout
        if source?.validGeometry == false || layout.map({ $0 != screenAccess.displays() }) == true {
            finish("屏幕布局已变化，请重新授权。")
        }
    }

    func stop() {
        guard hasActivity else { return }
        finish("本次连接已结束。")
    }

    private func finish(_ reason: String, keepDirect: Bool = false) {
        guard !stopping else { return }
        stopping = true
        endDiscovery()
        let resume = keepDirect && direct.map(valid) == true
        disarm()
        watchdog?.invalidate()
        watchdog = nil
        displaySummary = ""
        offeredLayout = nil
        stats?.invalidate()
        stats = nil
        decodedRate = nil
        authenticatedPhone = nil
        attempt = nil
        check?.invalidate()
        check = nil
        window?.cancel()
        window = nil
        session?.onClose = { _ in }
        session?.stop()
        resetVoice()
        voiceMessage = ""
        session = nil
        mouse = nil
        source?.stop()
        source = nil
        demoSource?.stop()
        demoSource = nil
        invite = nil
        pairedPhone = ""
        phoneKey = ""
        pendingTrust = nil
        requestedControl = false
        selection = nil
        known = false
        controlling = false
        demo = false
        size = ""
        stage = .idle
        notice = resume ? "手机已断开，画面采集已停止。再次点选即可连接。" : reason
        stopping = false
        if serviceActive { refresh(); restartDiscovery() }
    }
}
