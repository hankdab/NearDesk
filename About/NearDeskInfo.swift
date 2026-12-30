import SwiftUI

/// Read the bundled policy offline. Only a deliberate tap on the support link opens GitHub.
struct NearDeskInfo: View {
    @Environment(\.dismiss) private var dismiss
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    @State private var showingLicenses = false
    @State private var readingPrivacy = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if readingPrivacy {
                    Button { readingPrivacy = false } label: {
                        Label("返回", systemImage: "chevron.backward")
                    }.accessibilityIdentifier("backFromPrivacy")
                    Text("隐私政策").font(.headline)
                } else {
                    Label("NearDesk", systemImage: "display.2").font(.title2.bold())
                    Text("\(version ?? "") (\(build ?? ""))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
            Divider()
            if readingPrivacy {
                policyPage
            } else {
                helpPage
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 510)
        #endif
    }

    private var helpPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button { readingPrivacy = true } label: {
                    Label("查看完整隐私政策", systemImage: "doc.text")
                }
                .accessibilityIdentifier("readPrivacyPolicy")
                section("连接 Mac", "desktopcomputer",
                        "两端连同一局域网。在 Mac 菜单栏打开 NearDesk，允许附近设备发现。手机点选 Mac，首次配对请核对双方显示的两行指纹。")
                section("切换电脑", "arrow.left.arrow.right",
                        "断开后点「我的 Mac」里的另一台电脑。点设备旁的更多按钮可以改名或移除。要撤销直连，请在对应 Mac 关掉这部手机的「直连控制」。")
                section("触控板与键盘", "hand.draw",
                        "单指轻点、移动，双指轻点右键或滚动，三指拖动。点画面中的输入位置，再点键盘。文字会发往 Mac 当前输入焦点。")
                section("手机语音", "mic",
                        "双方保存配对且允许控制后，手机点麦克风选择用途，再点关闭。首次授权后还需手动开启。转送时，使用 BlackHole 2ch 的其他应用也能听到。请先征得在场人员同意。")
                section("隐私", "lock.shield",
                        "局域网发现会公开设备公钥等连接信息。桌面、操作和可选语音通过双向 TLS 在两台设备间传输。NearDesk 不录制这些内容，也不上传给开发者。配对和备注存在本地钥匙串。其他应用如何使用收到的输入取决于其自身设置和隐私政策。")
                section("停止共享", "stop.circle",
                        "手机退到后台、Mac 锁屏或连接中断会结束共享并停麦。关闭 Mac 窗口后应用仍在菜单栏运行，可以在那里停止语音、断开或退出。重新连接不会自动开麦。")
                DisclosureGroup("许可与第三方声明", isExpanded: $showingLicenses) {
                    if showingLicenses {
                        Text(verbatim: notices).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
        }
    }

    private var policyPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(policyParagraphs.enumerated()), id: \.offset) { _, line in
                    if line.hasPrefix("#") {
                        Text(String(line.drop(while: { $0 == "#" || $0 == " " })))
                            .font(.headline).accessibilityAddTraits(.isHeader)
                    } else if let formatted = try? AttributedString(markdown: line,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(formatted)
                    } else {
                        Text(verbatim: line)
                    }
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .accessibilityIdentifier("privacyPolicy")
    }

    private var policyParagraphs: [String] {
        guard let file = Bundle.main.url(forResource: "PRIVACY", withExtension: "md"),
              let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty else {
            return ["隐私政策文件不可用，请查阅本版本源码中的 PRIVACY.md。"]
        }
        return text.split(separator: "\n").map(String.init)
    }

    private var notices: String {
        guard let file = Bundle.main.url(forResource: "Notices", withExtension: "txt"),
              let text = try? String(contentsOf: file, encoding: .utf8) else {
            return "请查阅项目中的 LICENSE 和 About/Notices.txt。"
        }
        return text
    }

    private func section(_ title: String, _ icon: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon).font(.headline)
            Text(detail).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
