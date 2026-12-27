import SwiftUI
import NearDeskKit

@main
struct NearDeskApp: App {
    var body: some Scene { WindowGroup {
        #if targetEnvironment(simulator) && DEBUG
        if let port = UInt16(ProcessInfo.processInfo.environment["NEARDESK_PORT"] ?? ""), port > 0 {
            Viewer(port: port)
        } else if ProcessInfo.processInfo.arguments.contains("-offline") { Workspace() }
        else { ConnectView() }
        #else
        ConnectView()
        #endif
    } }
}

struct Workspace: View {
    var onExit: (() -> Void)? = nil
    @State private var desktop = Desktop()
    @State private var noteText = ""

    // Offline typing never leaves the sample note or outlives this workspace.
    private func editNote(_ input: KeyboardInput) {
        switch input {
        case .text(let value): noteText = String((noteText + value).suffix(60))
        case .backspace: if !noteText.isEmpty { noteText.removeLast() }
        case .enter: noteText = ""
        }
    }

    var body: some View {
        DeskConsole(session: SessionInfo(title: "NearDesk", detail: "离线演示", connected: false, action: onExit, offline: true,
                                         keyboard: editNote),
                    cursor: desktop.cursor, scroll: Int(desktop.offset), acceptsInput: true,
                    send: { desktop.apply($0) }) {
            GeometryReader { geometry in
                Screen(d: desktop, noteText: noteText)
                    .frame(width: Viewport.size.width, height: Viewport.size.height)
                    .clipped()
                    .scaleEffect(Viewport(geometry.size).scale)
                    .position(x: geometry.size.width/2, y: geometry.size.height/2)
            }
        }
    }
}

struct Screen: View {
    let d: Desktop
    let noteText: String
    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo, .cyan, .mint], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.white.opacity(0.13)).frame(width: 510).position(x: 100, y: 370)
            VStack(spacing: 0) {
                HStack {
                    Label("NearDesk", systemImage: "display").bold()
                    Spacer()
                    Text("合成桌面   ·   640 × 360   ·   离线")
                }.padding(.horizontal, 16).frame(height: 30).background(.black.opacity(0.36))
                Spacer()
                HStack {
                    Text(d.status).bold()
                    Spacer()
                    Text("X \(Int(d.cursor.x))    Y \(Int(d.cursor.y))    滚动 \(Int(d.offset))").monospacedDigit()
                }.padding(.horizontal, 16).frame(height: 32).background(.black.opacity(0.60))
            }.font(.system(size: 13)).foregroundStyle(.white)
            VStack(spacing: 0) {
                Label("双指上下滚动", systemImage: "hand.draw").font(.headline).frame(height: 42)
                VStack(spacing: 0) {
                    ForEach(1...14, id: \.self) { i in
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(.blue)
                            Text("项目 \(i)").font(.callout)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(.horizontal).frame(height: 40).overlay(alignment: .top) { Divider() }
                    }
                }.offset(y: -d.offset).frame(height: 200, alignment: .top).clipped()
            }
            .frame(width: 216).background(.white, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6).position(x: 465, y: 178)
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 6) {
                    ForEach([Color.red, .orange, .green], id: \.self) { c in
                        Circle().fill(c).frame(width: 10)
                    }
                }
                Text("拖动这张便签").font(.headline)
                Text(noteText.isEmpty ? "点键盘试着输入" : noteText)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head).frame(maxWidth: 168, alignment: .leading)
                    .accessibilityIdentifier("offlineNote")
            }
            .frame(width: 198, height: 116)
            .background(Color(red: 1, green: 0.94, blue: 0.68), in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 12, y: 6).position(d.note)
            Circle().fill(.black.opacity(0.6)).stroke(.white, lineWidth: 2)
                .frame(width: 16, height: 16).position(d.cursor)
        }.foregroundStyle(.black).environment(\.colorScheme, .light).dynamicTypeSize(.medium)
    }
}
