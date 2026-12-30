import SwiftUI
import NearDeskKit
import VisionKit
import AVFoundation

struct ConnectView: View {
    @StateObject private var phone = PhoneSession()
    @State private var offline = false
    @State private var scan = false
    @State private var copied = false
    @State private var forgetting: SavedDevice?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if offline {
                Workspace(onExit: { offline = false })
            } else if let image = phone.image {
                let title = phone.demo ? (phone.controlling ? "模拟控制" : "测试画面") : (phone.controlling ? "可控制 Mac" : "只读观看")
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
                    Text(phone.status).font(.headline).multilineTextAlignment(.center).padding(.horizontal).accessibilityIdentifier("connecting")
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
        .alert("移除这台 Mac？", isPresented: Binding(get: { forgetting != nil },
            set: { if !$0 { forgetting = nil } }), presenting: forgetting) { device in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { phone.forget(device) }
        } message: { _ in Text("需要重新配对才能连接。") }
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
                            Text("NearDesk Voice Lab").font(.largeTitle.bold()).minimumScaleFactor(0.7)
                            Text("iPhone Duo  ·  同一局域网").foregroundStyle(.secondary)
                        }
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
                        if !phone.offlineDevices.isEmpty {
                            Text("已保存的 Mac").font(.headline)
                            ForEach(phone.offlineDevices) { device in
                                HStack(spacing: 10) {
                                    Button { phone.reconnect(device) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "desktopcomputer").font(.title2)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("Mac").font(.headline)
                                                Text(device.peer.label).font(.caption.monospaced())
                                            }
                                            Spacer()
                                            Text("连接").font(.headline)
                                            Image(systemName: "chevron.right")
                                        }.padding(14)
                                    }
                                    .buttonStyle(.plain).foregroundStyle(.primary)
                                    .background(.teal.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
                                    .accessibilityIdentifier("reconnect")
                                    Button { forgetting = device } label: {
                                        Image(systemName: "trash").frame(width: 44,height: 44)
                                    }.accessibilityLabel("移除 Mac")
                                }
                            }
                            Text("附近设备可直接点选。若网络屏蔽发现，请在 Mac 点「等待连接」再连接。")
                                .foregroundStyle(.secondary).font(.callout)
                            Divider()
                        }
                        Button {
                            phone.prepare()
                            if let identity = phone.identity { copy(identity) }
                        } label: {
                            Label("备用配对 · 复制指纹", systemImage: "qrcode").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered).controlSize(.large).accessibilityIdentifier("prepare")
                        Toggle("保存已验证的 Mac", isOn: $phone.remember).font(.callout)
                        Toggle("只有一块屏幕时直接进入", isOn: $phone.automaticSingle)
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
                Label("附近的 Mac", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline).accessibilityIdentifier("nearbyHeader")
                Spacer()
                Button { phone.browse(refresh: true) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重新查找 Mac").accessibilityIdentifier("refreshNearby")
            }
            if !phone.scanNotice.isEmpty {
                Text(phone.scanNotice).foregroundStyle(.orange).font(.callout)
            } else if phone.nearby.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在查找… 请在同一 Wi-Fi 的 Mac 打开 NearDesk 并允许发现。")
                        .foregroundStyle(.secondary).font(.callout)
                }
            } else {
                ForEach(phone.nearby) { mac in
                    let saved = phone.devices.first { $0.peer == mac.pin }
                    HStack(spacing: 8) {
                    Button { phone.request(mac) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "desktopcomputer").font(.title)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mac.title).font(.headline.monospacedDigit())
                                Text(saved != nil ? "已保存 · 在线" : "首次连接，在 Mac 上确认")
                                    .font(.caption)
                            }
                            Spacer()
                            Text("连接").font(.headline)
                            Image(systemName: "chevron.right")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(.teal)
                    .accessibilityIdentifier("nearbyMac")
                    if let saved {
                        Button { forgetting = saved } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }.accessibilityLabel("移除 Mac")
                    }
                    }
                }
            }
        }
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
