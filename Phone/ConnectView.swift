import SwiftUI
import NearDeskKit
import VisionKit
import AVFoundation

struct ConnectView: View {
    @StateObject private var phone = PhoneSession()
    @State private var offline = false
    @State private var scan = false
    @State private var copied = false
    @State private var showInfo = false
    @State private var forgetting: SavedDevice?
    @State private var naming: SavedDevice?
    @State private var draft = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if offline {
                Workspace(onExit: { offline = false })
            } else if let image = phone.image {
                let mode = phone.controlling ? "可控制 Mac" : "只读观看"
                let title = phone.demo ? (phone.controlling ? "模拟控制" : "测试画面")
                    : phone.connectedAlias.map { (phone.controlling ? "控制 · " : "只读 · ") + $0 } ?? mode
                let rate = phone.decodedRate.map { "\($0) fps" } ?? "目标 \(phone.targetRate)"
                let detail = "\(rate) · \(Int(phone.size.width))×\(Int(phone.size.height))"
                DeskConsole(session: SessionInfo(title: title, detail: detail, connected: true, action: phone.disconnect,
                                                 supportsRightClick: phone.supportsRightClick, keyboard: phone.keyboardSender,
                                                 voice: phone.voiceAction),
                    source: phone.size, cursor: phone.cursor, scroll: phone.scroll, acceptsInput: phone.controlling,
                    send: phone.handle) {
                        VideoSurface(buffer: image)
                            .allowsHitTesting(false)
                    }
            } else if !phone.displayOptions.isEmpty {
                displayPicker
            } else if phone.busy {
                VStack(spacing: 20) {
                    ProgressView()
                    Text(phone.status).font(.headline).multilineTextAlignment(.center).padding(.horizontal)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: phone.status)
                        .accessibilityIdentifier("connecting")
                    if !phone.checking.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(phone.checking, id: \.self) { Text($0) }
                        }.font(.body.monospaced()).padding()
                            .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityIdentifier("checkPins")
                    }
                    Button("断开", role: .destructive, action: phone.disconnect)
                        .buttonStyle(.bordered)
                }
            } else {
                setup
            }
        }
        .onAppear { if !offline { phone.browse() } }
        .onChange(of: phase) { _, new in
            if new == .inactive { phone.pauseVoice() }
            if new == .background { phone.suspend() }
            if new == .active && !offline { phone.browse() }
        }
        .onChange(of: offline) { _, active in
            if active { phone.suspend() } else if phase == .active { phone.browse() }
        }
        .alert("语音输入", isPresented: Binding(get: { phone.voiceNotice != nil },
             set: { if !$0 { phone.voiceNotice = nil } })) {
            Button("知道了") { phone.voiceNotice = nil }
        } message: { Text(phone.voiceNotice ?? "") }
        .alert("Mac 备注名", isPresented: Binding(get: { naming != nil },
            set: { if !$0 { naming = nil } }), presenting: naming) { device in
            TextField("例如 Mac mini", text: $draft).autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("保存") { phone.rename(device, to: draft) }
                .disabled(!SavedDevice.validAlias(draft))
        } message: { device in
            Text("\(device.peer.label)\n仅在这部手机显示，最多 28 字。留空恢复默认名称。")
        }
        .alert("移除这台 Mac？", isPresented: Binding(get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }), presenting: forgetting) { device in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { phone.forget(device) }
        } message: { device in Text("\(device.displayName) · \(device.peer.label)\n仅移除此手机上的记录。要撤销直连，请同时在这台 Mac 移除手机。") }
        .sheet(isPresented: $showInfo) { NearDeskInfo() }
        .sheet(isPresented: $scan) {
            NavigationStack {
                InvitationCamera { text in
                    scan = false
                    if let text {
                        phone.text = text
                        phone.message = ""
                        phone.connect()
                    } else { phone.message = "无法扫码，请粘贴 Mac 邀请。" }
                }
                .navigationTitle("扫描 Mac 上的邀请")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { scan = false } }
            }
        }
    }

    private var displayPicker: some View {
        GeometryReader { geometry in
            let layout = geometry.panels(preferPad: false, swapped: false, source: Viewport.size)
            let region = layout.divided ? layout.display : layout.display.union(layout.controls)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("选择 Mac 屏幕").font(.title.bold())
                        .accessibilityIdentifier("displayPicker")
                    Text("选择一块屏幕开始共享。断开后可以重新选择。")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(Array(phone.displayOptions.enumerated()), id: \.element.id) { index, display in
                        Button { phone.selectDisplay(display) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: display.builtIn ? "laptopcomputer" : "display")
                                    .font(.title).frame(width: 46).foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(display.builtIn ? "内建屏幕" : "显示器 \(index + 1)").font(.headline)
                                    Text("\(display.width) × \(display.height)" + (display.main ? "  ·  主屏幕" : ""))
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.body.bold()).foregroundStyle(.teal)
                            }.padding(16).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityIdentifier("displayChoice\(index)")
                    }
                    Button("取消连接", role: .cancel, action: phone.disconnect)
                        .frame(maxWidth: .infinity).buttonStyle(.bordered)
                        .accessibilityIdentifier("cancelDisplay")
                }
                .frame(maxWidth: 490, alignment: .leading).padding(22)
                .frame(minHeight: region.height).frame(maxWidth: .infinity)
            }
            .frame(width: region.width, height: region.height)
            .position(x: region.midX, y: region.midY)
            if layout.divided {
                Label("选定后可在此处使用触控板", systemImage: "hand.draw")
                    .foregroundStyle(.secondary).padding()
                    .frame(width: layout.controls.width, height: layout.controls.height)
                    .position(x: layout.controls.midX, y: layout.controls.midY)
            }
        }.background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private var setup: some View {
        GeometryReader { geometry in
            let layout = geometry.panels(preferPad: false, swapped: false, source: Viewport.size)
            let region = layout.divided ? layout.display : layout.display.union(layout.controls)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 12) {
                        Image(systemName: "display.2").font(.largeTitle).foregroundStyle(.mint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("NearDesk").font(.largeTitle.bold()).minimumScaleFactor(0.7)
                            Text("点选同一局域网内的 Mac").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button { showInfo = true } label: {
                            Image(systemName: "info.circle").font(.title2).frame(width: 44, height: 44)
                        }.accessibilityLabel("使用帮助、隐私与许可").accessibilityIdentifier("aboutNearDesk")
                    }
                    if !phone.message.isEmpty {
                        Text(phone.message).font(.callout).foregroundStyle(.orange)
                            .accessibilityIdentifier("pairingNotice")
                    }
                    if let id = phone.identity {
                        identityPanel(id)
                        invitePanel
                    } else {
                        nearbyPanel
                        Divider()
                        Button {
                            phone.prepare()
                            if let identity = phone.identity { copy(identity) }
                        } label: {
                            Label("备用配对", systemImage: "qrcode").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered).controlSize(.large).accessibilityIdentifier("prepare")
                        Toggle("保存配对", isOn: $phone.remember).font(.callout)
                        Toggle("单屏直接进入", isOn: $phone.automaticSingle)
                            .font(.callout).accessibilityIdentifier("autoSingle")
                    }
                    if !layout.divided { demoButton }
                }
                .frame(maxWidth: 490, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 24)
                .frame(minHeight: region.height, alignment: .center)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(width: region.width, height: region.height)
            .position(x: region.midX, y: region.midY)
            if layout.divided {
                VStack(spacing: 14) {
                    Image(systemName: "hand.draw").font(.largeTitle).foregroundStyle(.mint)
                    Text("折叠触控板").font(.headline)
                    Text("Duo 横向半折超过 90° 可用笔记本模式，上屏看画面，下屏操作。双指滚动或轻点右键，三指拖动。点选 Mac 输入框后，点键盘打字。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    demoButton
                }
                .padding()
                .frame(width: layout.controls.width, height: layout.controls.height)
                .position(x: layout.controls.midX, y: layout.controls.midY)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private var nearbyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(phone.devices.isEmpty ? "附近的 Mac" : "我的 Mac",
                      systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline).accessibilityIdentifier("nearbyHeader")
                Spacer()
                Button { phone.browse(refresh: true) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重新查找 Mac").accessibilityIdentifier("refreshNearby")
            }
            ForEach(phone.devices) { device in
                savedMac(device, online: phone.nearby.contains { $0.pin == device.peer })
            }
            if !phone.scanNotice.isEmpty {
                Text(phone.scanNotice).foregroundStyle(.orange).font(.callout)
            } else if phone.nearby.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(phone.devices.isEmpty ? "正在查找… 请在 Mac 打开 NearDesk 并允许发现。" :
                         "正在查找… 也可在 Mac 点「等待连接」，再点上方设备。")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            if !phone.devices.isEmpty && !phone.newMacs.isEmpty {
                Text("附近的新 Mac").font(.headline).padding(.top, 6)
            }
            ForEach(phone.newMacs, id: \.pin) { mac in
                Button { phone.request(mac) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mac.title).font(.headline.monospacedDigit())
                            Text("首次连接，在 Mac 核对配对信息").font(.caption)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent).tint(.teal)
                .accessibilityIdentifier("nearbyMac")
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: phone.nearby.map(\.pin))
    }

    private func savedMac(_ device: SavedDevice, online: Bool) -> some View {
        HStack(spacing: 4) {
            Button { phone.reconnect(device) } label: {
                HStack(spacing: 12) {
                    Image(systemName: online ? "desktopcomputer" : "display")
                        .font(.title2).frame(width: 32)
                        .foregroundStyle(online ? Color.teal : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(device.displayName).font(.headline).lineLimit(2)
                        Text(device.peer.label).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                    Text(online ? "在线" : "查找").font(.caption.weight(.semibold))
                        .foregroundStyle(online ? Color.teal : Color.secondary)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }
                .padding(.leading, 12).padding(.vertical, 14).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier(online ? "nearbyMac" : "reconnect")
            .accessibilityHint("连接这台 Mac")
            Menu {
                Button { draft = device.alias ?? ""; naming = device } label: {
                    Label("修改备注名", systemImage: "pencil")
                }
                Button(role: .destructive) { forgetting = device } label: {
                    Label("移除 Mac", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
            }
            .accessibilityLabel("管理 " + device.displayName).accessibilityIdentifier("manageMac")
        }
        .padding(.trailing, 4)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.teal.opacity(online ? 0.32 : 0), lineWidth: 1))
    }

    private var demoButton: some View {
        Button { offline = true } label: {
            Label("试用离线桌面", systemImage: "hand.tap").frame(maxWidth: .infinity)
        }.accessibilityIdentifier("offline")
    }

    private func copy(_ id: SessionIdentity) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": id.fingerprint.value]],
            options: [.expirationDate: Date().addingTimeInterval(120)])
        copied = true
    }

    private func identityPanel(_ identity: SessionIdentity) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在 Mac 点「粘贴指纹并生成二维码」").font(.headline)
            Text(identity.fingerprint.value).font(.system(.footnote, design: .monospaced))
                .accessibilityIdentifier("phonePin").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    copy(identity)
                } label: {
                    Label(copied ? "已复制" : "复制指纹", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(.bordered)
                Spacer()
                Button("返回") { phone.cancelPairing(); copied = false }
            }
            Text("可使用通用剪贴板。请只扫眼前这台 Mac 的二维码，并在 Mac 核对手机指纹。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var invitePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("接收 Mac 邀请").font(.headline)
            if DataScannerViewController.isSupported {
                Button {
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                            scan = true
                        } else { phone.message = "无法使用相机，请粘贴邀请。" }
                    }
                } label: {
                    Label("扫码并请求观看", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            TextField("粘贴 Mac 邀请", text: $phone.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("invite")
                .onChange(of: phone.text) { _, _ in phone.message = "" }
            if let invite = phone.invitation {
                Text("\(invite.address)   ·   \(invite.mac.label)").font(.caption.monospaced())
            } else if !phone.text.isEmpty {
                Text("请检查邀请是否完整、过期或来自另一台手机。").font(.footnote).foregroundStyle(.orange)
            }
            Button(action: phone.connect) {
                Label("请求观看", systemImage: "display").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(phone.invitation == nil).accessibilityIdentifier("connect")
        }
    }
}
