import AppKit
import CoreGraphics
import OSLog

/// Check the capability used by CGEvent.post. A general Accessibility entry
/// alone is insufficient. No preflight sends input or opens a permission alert.
struct ControlAccess {
    enum State: Equatable {
        case needsPermission, needsRestart, ready
        var text: String {
            switch self {
            case .ready: return "鼠标控制权限已就绪"
            case .needsPermission: return "尚未获准发送鼠标事件"
            case .needsRestart: return "辅助功能已开，系统仍未允许发送鼠标事件"
            }
        }
    }

    let canPost: () -> Bool
    let accessibility: () -> Bool
    let ask: () -> Void

    init(canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
         accessibility: @escaping () -> Bool = { false },
         ask: @escaping () -> Void = { _ = CGRequestPostEventAccess() }) {
        self.canPost = canPost
        self.accessibility = accessibility
        self.ask = ask
    }

    func status() -> State {
        if canPost() { return .ready }
        return accessibility() ? .needsRestart : .needsPermission
    }

    static var settingsTitle: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        if os.majorVersion == 27 && os.minorVersion < 3 {
            return "隐私与安全性 → 设备控制和数据访问"
        }
        if os.majorVersion >= 27 { return "隐私与安全性 → 按系统提示选择事件权限" }
        return "隐私与安全性 → 辅助功能"
    }

    static func settings() {
        // Open the public application entry point. Privacy pane URLs vary by OS.
        let workspace = NSWorkspace.shared
        if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.openApplication(at: settings, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func showHost() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, error in
            if app != nil, error == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
}
