import SwiftUI

/// The menu bar and the optional window share one application-owned service.
@main
struct NearDeskHostApp: App {
    @NSApplicationDelegateAdaptor(HostDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(true)) {
            HostMenu(model: delegate.model)
        } label: {
            HostMenuIcon(model: delegate.model)
        }
        .menuBarExtraStyle(.menu)

        Window("NearDesk Voice Lab", id: "host") {
            HostView(model: delegate.model)
                .onAppear { delegate.model.checkPermission() }
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .defaultSize(width: 608, height: 700)
        .windowResizability(.contentMinSize)
    }
}

private struct HostMenuIcon: View {
    @ObservedObject var model: HostModel
    var body: some View {
        let title = "NearDesk Voice Lab · " + model.status + (model.voicePhase == .off ? "" : " · " + model.voiceStatus)
        Label(title, systemImage: model.menuIcon)
            .accessibilityLabel(title)
            .help(title)
    }
}

private struct HostMenu: View {
    @ObservedObject var model: HostModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("NearDesk Voice Lab")
        Text(model.status)
        if model.voicePhase != .off {
            Text(model.voiceStatus)
            Button(model.voiceStopTitle, role: .destructive) {
                model.stopVoice()
            }
        }
        Divider()
        Button(model.needsAttention ? "打开并核对请求…" : "打开 NearDesk Voice Lab…") {
            openWindow(id: "host")
            NSApp.activate()
        }
        if model.incoming != nil && !model.hasActivity {
            Button("忽略本次请求") { model.declineNearby() }
        }
        if model.hasActivity {
            Button("停止共享并断开本次", role: .destructive) { model.stop() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            if model.direct != nil {
                Button("关闭直连并断开", role: .destructive) { model.revokeDirectAndStop() }
            }
        }
        Divider()
        Button("退出 NearDesk Voice Lab") {
            model.suspendDiscovery()
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
