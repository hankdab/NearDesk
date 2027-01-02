import SwiftUI
import CoreImage.CIFilterBuiltins
import NearDeskKit

private extension VoiceRoute {
    var explanation: String {
        switch self {
        case .probe: return "核对 150 帧合成数据。不开麦，不播放，不转送。"
        case .meter: return "仅在这里显示接收电平，不播放、不转送。"
        case .blackHole2ch: return "转送至 BlackHole 2ch，其他使用它的应用也能听到。设备拉取不代表 Skydive 取音。"
        }
    }
}

struct HostView: View {
    @ObservedObject var model: HostModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmControl = false
    @State private var confirmRestart = false
    @State private var manual = false
    @State private var showInfo = false
    @State private var fallback = false
    @State private var forgetting: SavedDevice?
    @Environment(\.scenePhase) private var phase
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: model.voicePhase == .off ? "display.2" : model.menuIcon)
                    .font(.system(size: 36, weight: .medium)).frame(width: 54)
                    .foregroundStyle(model.voicePhase == .off ? Color.teal : Color.orange)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.voicePhase)
                VStack(alignment: .leading, spacing: 5) {
                    Text("NearDesk").font(.title.bold())
                    Text(model.status)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.status)
                        .foregroundStyle(model.controlling ? Color.orange : Color.secondary)
                        .accessibilityIdentifier("hostStatus")
                }
                Spacer()
                if !model.hasActivity {
                    Button { showInfo = true } label: {
                        Image(systemName: "info.circle").font(.title2)
                    }.buttonStyle(.plain).help("使用帮助、隐私与许可")
                    .accessibilityLabel("使用帮助、隐私与许可")
                }
                if model.hasActivity {
                    Button("断开", role: .destructive) { model.stop() }
                        .accessibilityIdentifier("stop")
                }
            }
            Divider()
            switch model.stage {
            case .idle:
                ScrollView { setup.padding(.trailing, 4) }
            case .inviting:
                if model.automaticPairing {
                    HStack { ProgressView().controlSize(.small); Text("正在验证双向 TLS 身份，请保持手机在前台。") }
                    if let comparison = model.comparisonForPendingTLS {
                        Text(comparison).font(.caption.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else { invitation }
            case .pending: ScrollView { decision.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4) }
            case .watching: ScrollView { active.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4) }
            default:
                HStack(spacing: 14) { ProgressView().controlSize(.small); Text(model.status) }
            }
            if !model.notice.isEmpty {
                Text(model.notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("hostNotice")
            }
            Spacer(minLength: 0)
            Divider()
            Label(model.direct != nil ? "直连控制已保存。关窗后继续运行，锁屏时停止共享。" :
                  (model.busy ? "双向 TLS 1.3   ·   本次邀请仅供一部手机使用" : "关闭窗口后常驻菜单栏。可从菜单栏重新打开或退出。"),
                  systemImage: model.busy ? "lock.shield.fill" : "lock")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(minWidth: 530, minHeight: 545, alignment: .topLeading)
        .sheet(isPresented: $showInfo) { NearDeskInfo() }
        .onChange(of: model.frameRate) { _, rate in UserDefaults.standard.set(rate, forKey: "NearDesk.frameRate") }
        .onChange(of: model.discoverable) { _, enabled in
            UserDefaults.standard.set(enabled, forKey: "NearDesk.discoverable")
            model.restartDiscovery()
        }
        .onChange(of: model.selected) { old, _ in
            if old != nil { model.restartDiscovery() }
        }
        .onChange(of: model.remember) { _, _ in model.restartDiscovery() }
        .onChange(of: phase) { _, state in
            if state == .active { model.checkPermission() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkPermission()
        }
        .alert("重新打开 NearDesk？", isPresented: $confirmRestart) {
            Button("取消", role: .cancel) {}
            Button("停止并重开") { model.stop(); ControlAccess.relaunch() }
        } message: {
            Text("将结束当前会话，保留已保存设备。重开后可再次检查鼠标权限。")
        }
        .alert("移除这部手机？", isPresented: Binding(get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }), presenting: forgetting) { device in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { model.forget(device) }
        } message: { _ in Text("移除后必须在 Mac 上重新配对才能连接。") }
        .onChange(of: model.stage) { _, stage in
            if stage != .watching { confirmControl = false }
            if stage != .idle { showInfo = false }
            if stage == .idle { copied = false }
        }
        .alert("允许这部手机操控 Mac？", isPresented: $confirmControl) {
            Button("仍然只读", role: .cancel) {}
            Button("允许本次控制") { model.enableControl() }
        } message: {
            Text("手机 \(model.pairedPhone) 可操作鼠标和键盘。双方已保存配对时，手机也可主动发送语音。可从菜单栏停止。")
        }
    }

    @ViewBuilder private var nearbyPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            Toggle("允许附近设备发现", isOn: $model.discoverable)
                .toggleStyle(.switch).font(.headline).accessibilityIdentifier("discoverable")
            if model.discoverable {
                if let offer = model.beacon {
                    if let request = model.incoming {
                        Text(request.requestsLeaf ? "新手机请求连接" : "新 iPhone 请求连接").font(.title3.bold())
                        Text("请比对手机上显示的两行指纹。两行都一致时再确认。")
                            .font(.callout).foregroundStyle(.secondary)
                        if request.requestsLeaf {
                            Text("Mac\n\(offer.pin.value)\n手机\n\(request.pin.value)")
                                .font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Mac     \(offer.pin.label)\niPhone  \(request.pin.label)")
                                .font(.body.monospaced()).textSelection(.enabled)
                        }
                        HStack(spacing: 12) {
                            Button("一致，配对") { model.confirmNearby(request) }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                                .accessibilityIdentifier("confirmNearby")
                            Button("忽略", role: .destructive) { model.declineNearby() }
                        }
                    } else {
                        Label(offer.title, systemImage: model.advertising ? "dot.radiowaves.left.and.right" : "network")
                            .foregroundStyle(.teal).font(.title3.weight(.medium))
                        Text("在手机上点这台 Mac。首次连接需核对身份。")
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                } else if model.selected == nil {
                    Text("未找到可用的局域网地址。请连接 Wi-Fi 或以太网。").font(.callout)
                }
                if !model.discoveryIssue.isEmpty {
                    Text(model.discoveryIssue).foregroundStyle(.orange).font(.callout)
                    Button("重新开启发现") { model.restartDiscovery() }
                }
            }
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.advertising)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.incoming?.ticket)
        .background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            nearbyPanel
            Picker("串流帧率", selection: $model.frameRate) {
                Text("60 帧 · 流畅").tag(60)
                Text("30 帧 · 省电").tag(30)
            }.pickerStyle(.segmented).accessibilityIdentifier("frameRate")
            if model.screenAllowed && model.permission == .ready {
                HStack {
                    Label("屏幕和控制权限已就绪", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.secondary).accessibilityIdentifier("controlAccess")
                    Spacer()
                    Button { model.checkPermission() } label: {
                        Image(systemName: "arrow.clockwise")
                    }.buttonStyle(.plain).help("重新检查权限").accessibilityLabel("重新检查权限")
                }
            } else {
                capturePermission
                permission
            }
            Toggle("配对后记住手机", isOn: $model.remember)
            if !model.devices.isEmpty {
                Text("已保存的设备").font(.headline)
                ForEach(model.devices) { device in
                    HStack(spacing: 14) {
                        Image(systemName: "iphone").font(.title2).foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("已配对手机").font(.headline)
                            Text(device.peer.label).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("直连控制", isOn: Binding(
                            get: { device.permitsDirectControl },
                            set: { model.setDirect($0, for: device) }))
                            .toggleStyle(.switch)
                            .disabled(!device.permitsDirectControl && !model.availableForDirect)
                            .help("记住此手机的选择。在此 Mac 解锁且 NearDesk 打开时，允许直接选屏和控制。")
                            .accessibilityIdentifier("directPreference")
                        Button("等待连接") { model.waitFor(device) }
                            .disabled(model.selected == nil)
                            .help("附近发现不可用时，从这台手机上手动重连。")
                            .accessibilityIdentifier("waitForSavedPhone")
                        Button { forgetting = device } label: { Image(systemName: "trash") }
                            .help("移除已保存的手机")
                    }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                }
                Text("直连设置会保留。Mac 解锁且 NearDesk 运行时，获准的手机可选屏、控制和主动发送语音。关闭开关可恢复逐次确认。")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            DisclosureGroup("备用方式 · 二维码或手动输入", isExpanded: $fallback) {
            VStack(alignment: .leading, spacing: 10) {
            Text("在 iPhone 点「备用配对」复制指纹，随后在这里生成二维码。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("粘贴指纹并生成二维码") { model.pasteAndCreate() }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.selected == nil)
                Button(manual ? "收起" : "手动输入") { manual.toggle() }
            }
            if manual {
            TextField("粘贴 64 位手机指纹", text: $model.phoneKey)
                .font(.body.monospaced()).textFieldStyle(.roundedBorder).controlSize(.large)
                .accessibilityIdentifier("phoneFingerprint")
            if let pin = Fingerprint(model.phoneKey) {
                Label(pin.label, systemImage: "checkmark.circle").foregroundStyle(.teal).font(.body.monospaced())
            } else if !model.phoneKey.isEmpty {
                Text("需要完整的 64 个十六进制字符。").foregroundStyle(.orange)
            }
            Button("创建本次邀请") { model.create() }
                .disabled(!model.canCreate).accessibilityIdentifier("createInvite")
            }
            }.padding(.vertical, 8)
            }
            if model.addresses.count > 1 || model.selected == nil || fallback {
                HStack {
                    Picker("本机地址", selection: $model.selected) {
                        if model.addresses.isEmpty { Text("无可用的私有地址").tag(Optional<LocalAddress>.none) }
                        ForEach(model.addresses, id: \.self) { item in Text(item.text).tag(Optional(item)) }
                    }.frame(maxWidth: 325)
                    Button { model.resumeDiscovery() } label: { Image(systemName: "arrow.clockwise") }.help("刷新网络地址")
                }
            }
            DisclosureGroup("语音诊断") { VoiceDiagnostics(destination: nil) }
            Text("仅限当前私有子网。手机找不到 Mac 时，可点「等待连接」。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        }
    }

    @ViewBuilder private var capturePermission: some View {
        if !model.screenAllowed {
            VStack(alignment: .leading, spacing: 9) {
                Label("允许在手机上选屏", systemImage: "rectangle.on.rectangle")
                    .font(.headline)
                Text("请在 Mac 允许 NearDesk 录制屏幕。手机选定前不采集，只共享一块屏幕，不含音频。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !model.screenRequested {
                        Button("允许屏幕录制") { model.requestScreenAccess() }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("requestScreenAccess")
                    }
                    Button("系统设置") { ScreenAccess.settings() }
                        .help("进入「隐私与安全性」，查找屏幕录制并核对 NearDesk。")
                    Button("重新检查") { model.checkPermission() }
                    if model.screenRequested { Button("重新打开") { confirmRestart = true } }
                }
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        } else {
            Label("屏幕录制已允许 · 在手机选屏", systemImage: "rectangle.on.rectangle")
                .font(.callout).foregroundStyle(.teal)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(model.permission.text, systemImage: model.permission == .ready ? "checkmark.shield.fill" : "cursorarrow.click")
                    .font(.headline).foregroundStyle(model.permission == .ready ? Color.teal : Color.primary)
                    .accessibilityIdentifier("controlAccess")
                Spacer()
                Button("重新检查") { model.checkPermission() }
            }
            if model.permission != .ready {
                if model.permission == .needsRestart {
                    Text("请先重开 NearDesk 刷新系统授权。若仍无效，请核对设置列表里的应用版本。")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if model.permissionRequested {
                    Text("请按系统提示允许此版本发送事件。若已授权，请重开 NearDesk 再检查。无需输入监控。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("只读观看不需要鼠标权限。要控制时，先由你在系统设置中允许这份应用。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                        .resizable().frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("NearDeskHost.app  ·  拖到系统权限列表").font(.callout.bold())
                        Text(ControlAccess.settingsTitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(7).background(.background, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(Rectangle())
                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("hostPermissionFile")
                .help("也可点「显示应用」，从 Finder 添加当前版本。")
                HStack(spacing: 8) {
                    if !model.permissionRequested && model.permission == .needsPermission {
                        Button("申请控制权限") { model.requestPermission() }.accessibilityIdentifier("requestEventAccess")
                    }
                    Button("系统设置") { ControlAccess.settings() }
                        .help("打开系统设置后，按上方路径核对 NearDesk 的发送事件权限。")
                    Button("显示应用") { ControlAccess.showHost() }
                    Button("重新打开") { confirmRestart = true }
                }
            }
        }
        .padding(13).background(.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var invitation: some View {
        if let invite = model.invite {
            HStack(alignment: .center, spacing: 20) {
                if let image = Self.qr(invite.text) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable().scaledToFit().frame(width: 202, height: 202)
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.known ? "用已保存的 Mac 连接" : "请用这台 iPhone 扫码").font(.headline)
                    Text("手机  \(model.pairedPhone)").font(.callout.monospaced())
                    Text("Mac   \(invite.mac.label)").font(.callout.monospaced())
                    Text("\(invite.address) · \(invite.port)").font(.caption.monospaced())
                    Text(invite.deadline, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    Button(copied ? "已复制邀请" : "复制邀请") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(invite.text, forType: .string)
                    }
                }
            }
            Text(model.known ? "在手机上点已保存的 Mac 即可连接。如果地址变化，请重新扫码更新。" : "请用 NearDesk 扫码，核对两端身份后在本机选择共享方式。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var decision: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("已验证手机  \(model.pairedPhone)", systemImage: "checkmark.shield.fill").font(.headline)
            Text("允许后，这台手机可从当前显示器中任选一块，看到该屏幕上的所有窗口和通知。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            capturePermission
            if model.permission == .ready && model.screenAllowed {
                Button("允许选屏和控制") { model.chooseScreen(withControl: true) }
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("chooseWithControl")
                Text("本次允许鼠标和键盘。双方已保存配对后，手机也可主动发送语音。可随时停止。")
                    .font(.callout).foregroundStyle(.secondary)
            } else if model.permission != .ready { permission }
            if model.screenAllowed {
                Button("仅允许选屏观看") { model.chooseScreen() }
                    .controlSize(.large).accessibilityIdentifier("chooseScreen")
            }
            Button("共享测试画面") { model.approveDemo() }.controlSize(.large).accessibilityIdentifier("approveDemo")
            Text("测试画面只包含合成便签和列表，所有操作都留在测试桌面内。")
                .font(.callout).foregroundStyle(.secondary)
            Button("拒绝请求", role: .destructive) { model.reject() }.accessibilityIdentifier("reject")
        }
    }

    @ViewBuilder private var voicePanel: some View {
        if model.voicePhase != .off || !model.voiceMessage.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let request = model.voiceRequest {
                    HStack(spacing: 12) {
                        Label(model.voiceStatus, systemImage: request.route == .probe ? "waveform.path.ecg" : "mic.fill")
                            .font(.headline).foregroundStyle(.orange)
                            .accessibilityIdentifier("hostVoiceStatus")
                        Spacer()
                        Button(model.voiceStopTitle, role: .destructive) {
                            model.stopVoice()
                        }.accessibilityIdentifier("hostVoiceStop")
                    }
                    Text(request.route.explanation)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if model.voicePhase == .receiving && request.route.usesMicrophone {
                        ProgressView(value: Double(model.voiceLevel), total: 1)
                            .tint(.teal).accessibilityLabel("手机音量峰值")
                            .accessibilityIdentifier("hostVoiceLevel")
                    }
                }
                if !model.voiceMetrics.isEmpty {
                    Text(model.voiceMetrics).font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("voiceCounters")
                }
                if !model.voiceMessage.isEmpty {
                    Text(model.voiceMessage).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var active: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("手机  \(model.pairedPhone)", systemImage: "iphone").font(.headline)
            voicePanel
                .transition(reduceMotion ? .identity : .opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.voicePhase)
            DisclosureGroup("语音诊断") { VoiceDiagnostics(destination: model.voiceDestination) }
            Text("\(model.size)   ·   H.264   ·   目标 \(model.frameRate) 帧/秒").font(.body.monospacedDigit())
            if let rate = model.decodedRate {
                Text("手机解码 \(rate) 帧/秒  ·  画面静止时帧率会降低")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).accessibilityIdentifier("decodedRate")
            }
            if !model.displaySummary.isEmpty {
                Label(model.displaySummary, systemImage: "display")
            }
            if model.direct != nil {
                HStack {
                    Label("这台手机可直连控制", systemImage: "checkmark.shield").foregroundStyle(.teal)
                    Spacer()
                    Button("关闭直连并断开", role: .destructive) { model.revokeDirectAndStop() }
                        .accessibilityIdentifier("revokeDirect")
                }
            } else if model.canKeepDirect {
                Button("为此手机开启直连") { model.keepDirect() }
                    .controlSize(.large).accessibilityIdentifier("keepDirect")
                Text("以后在手机点这台 Mac 即可。锁屏时暂停，解锁后可重新连接。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.controlling {
                Button(model.direct == nil ? "撤销控制" : "关闭直连，改为只读") { model.disableControl() }
                    .controlSize(.large).buttonStyle(.borderedProminent).accessibilityIdentifier("revoke")
            } else if !model.demo && model.permission != .ready {
                permission
            } else {
                Button(model.demo ? "允许模拟控制" : "允许控制…") {
                    if model.demo { model.enableControl() } else { confirmControl = true }
                }.controlSize(.large).buttonStyle(.borderedProminent).accessibilityIdentifier("allow")
            }
            Text(model.demo ? "只会操作测试桌面，切换到真实共享需要重新连接。" : "关闭窗口后仍在菜单栏共享。可从菜单栏停止，锁屏、休眠或断线时自动结束。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func qr(_ text: String) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(text.utf8)
        generator.correctionLevel = "M"
        guard let image = generator.outputImage?.transformed(by: .init(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

struct VoiceDiagnostics: View {
    let destination: UInt32?
    @State private var snapshot = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                guard HostLocalAction.sourcePID() != nil else {
                    snapshot = "请在 Mac 本机点击检查。"
                    return
                }
                snapshot = SkydiveRoute.snapshot(boundTo: destination)
            } label: {
                Label("检查 Skydive 输入", systemImage: "waveform.path.ecg")
            }.accessibilityIdentifier("inspectSkydiveInput")
            Text(snapshot.isEmpty ? "仅读取设备及活动输入状态。不会打开麦克风或启动 Skydive。共享时手机可见结果。" : snapshot)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("skydiveInputSnapshot")
        }
        .onChange(of: destination) { _, _ in snapshot = "" }
        .onDisappear { snapshot = "" }
    }
}
