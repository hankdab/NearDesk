import Foundation

/// Compile only with VoiceDevice.swift and SkydiveRoute.swift. This executable
/// has no entry point into the Host service, remote control, a microphone,
/// a process tap, the network, the Keychain or a settings-changing API.
@main
struct RouteCheck {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 1 else {
            print("此检查不接受设备、进程或文件参数。")
            return
        }
        print(SkydiveRoute.snapshot(boundTo: nil))
        print("已完成单次只读检查。进程退出成功只表示检查结束，不表示语音控制通过。")
    }
}
