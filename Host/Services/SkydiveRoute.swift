import AppKit
import CoreAudio
import Foundation

/// A local, manually refreshed snapshot. No taps, audio input unit, settings
/// setters, launch requests, process inventory, log sink or protocol extension.
enum SkydiveRoute {
    enum Role: String, CaseIterable {
        case main = "com.openai.sky.dive"
        case helper = "com.openai.sky.dive.agent"
    }

    enum Activity: Equatable {
        case unknown, idle, active(Set<AudioDeviceID>)
    }

    struct Observation {
        let role: Role
        let activity: Activity
    }

    enum Result: Equatable {
        case absent, unknown, idle, ambiguous, helper, target, other, systemInput, unclassified

        var text: String {
            switch self {
            case .absent: return "未发现已知的 Skydive 主程序或助手。"
            case .unknown: return "进程或输入信息不完整，无法判断取音。"
            case .idle: return "采样时未观察到已知进程的活动输入。"
            case .ambiguous: return "检测到多个实例或活动输入，来源不唯一。"
            case .helper: return "仅助手进程有活动输入，主程序取音待确认。"
            case .target: return "Skydive 主进程活动输入与 BlackHole 2ch 匹配。"
            case .other: return "主进程活动输入与 BlackHole 2ch 不匹配。"
            case .systemInput: return "主进程活动输入与当前系统输入一致。"
            case .unclassified: return "主进程有活动输入，未匹配指定设备。"
            }
        }
    }

    static func classify(_ observations: [Observation], target: AudioDeviceID?,
                         system: AudioDeviceID?) -> Result {
        guard !observations.isEmpty else { return .absent }
        if Role.allCases.contains(where: { role in observations.filter { $0.role == role }.count > 1 }) {
            return .ambiguous
        }
        var sources = Set<AudioDeviceID>()
        var mainActive = false
        for item in observations {
            switch item.activity {
            case .unknown: return .unknown
            case .idle: continue
            case .active(let ids):
                guard !ids.isEmpty, !ids.contains(kAudioObjectUnknown) else { return .unknown }
                if item.role == .main { mainActive = true }
                sources.formUnion(ids)
            }
        }
        guard !sources.isEmpty else { return .idle }
        guard sources.count == 1, let source = sources.first else { return .ambiguous }
        guard mainActive else { return .helper }
        if let target, target != kAudioObjectUnknown {
            return source == target ? .target : .other
        }
        return source == system ? .systemInput : .unclassified
    }

    // kAudioProcessPropertyDevices has distinct input and output lists.
    // An output stream, an active app or a mic permission alone proves nothing.
    private static func inputIDs(_ process: AudioObjectID) -> Set<AudioDeviceID>? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        let stride = UInt32(MemoryLayout<AudioDeviceID>.stride)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(process, &address, 0, nil, &size) == noErr,
              size > 0, size <= 32 * stride, size.isMultiple(of: stride) else { return nil }
        let expected = size
        var ids = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: Int(size / stride))
        let result = ids.withUnsafeMutableBytes { storage in
            AudioObjectGetPropertyData(process, &address, 0, nil, &size, storage.baseAddress!)
        }
        guard result == noErr, size == expected, !ids.contains(kAudioObjectUnknown) else { return nil }
        return Set(ids)
    }

    private static func inspect(_ app: NSRunningApplication, role: Role) -> Activity {
        do {
            let pid = app.processIdentifier
            guard pid > 0, !app.isTerminated, app.bundleIdentifier == role.rawValue,
                  let process = try AudioHardwareSystem.shared.process(for: pid),
                  try process.pid == pid, try process.bundleID == role.rawValue else { return .unknown }
            guard try process.isRunningInput else { return .idle }
            guard let ids = inputIDs(process.id), try process.isRunningInput,
                  inputIDs(process.id) == ids, try process.pid == pid, !app.isTerminated else { return .unknown }
            return .active(ids)
        } catch { return .unknown }
    }

    private static func kind(_ device: AudioHardwareDevice?, target: AudioDeviceID?) -> String {
        guard let device, device.id != kAudioObjectUnknown else { return "未知" }
        if device.id == target { return "BlackHole 2ch" }
        switch try? device.transportType {
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBuiltIn: return "内建"
        case kAudioDeviceTransportTypeVirtual: return "其他虚拟设备"
        default: return "其他或未知"
        }
    }

    /// Preserve useful partial evidence when the UI helper has no observable
    /// audio object. Do not turn one role's result into an overall match.
    static func describe(_ role: Role, in observations: [Observation], target: AudioDeviceID?,
                         system: AudioDeviceID?) -> String {
        let inputs = observations.filter { $0.role == role }
        guard !inputs.isEmpty else { return "未发现" }
        guard inputs.count == 1 else { return "多个实例" }
        switch inputs[0].activity {
        case .unknown: return "未知"
        case .idle: return "无活动输入"
        case let .active(ids):
            guard !ids.contains(kAudioObjectUnknown), !ids.isEmpty else { return "未知" }
            guard ids.count == 1, let source = ids.first else { return "多个输入" }
            if source == target { return source == system ? "2ch（默认）" : "2ch" }
            return source == system ? "当前系统输入" : "其他输入"
        }
    }

    static func defaultMatch(_ observations: [Observation], system: AudioDeviceID?) -> String {
        guard let system, system != kAudioObjectUnknown else { return "默认输入未确认。" }
        switch classify(observations, target: system, system: nil) {
        case .target: return "与当前系统输入一致。"
        case .other: return "与当前系统输入不同。"
        default: return ""
        }
    }

    /// Labels describe routing at a single instant, never spoken content or
    /// whether the task was understood. Neither device IDs nor PIDs leave here.
    @MainActor static func snapshot(boundTo destination: AudioDeviceID?) -> String {
        let device = VoiceDevice.find()
        let input = try? AudioHardwareSystem.shared.defaultInputDevice
        let readiness = VoiceDevice.preflight(device)
        let result: Result
        let comparison: String
        let details: String
        var list: [Observation] = []
        for role in Role.allCases {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: role.rawValue)
            for app in apps {
                list.append(Observation(role: role, activity: inspect(app, role: role)))
            }
        }
        let finalInput = try? AudioHardwareSystem.shared.defaultInputDevice
        if (destination != nil && destination != device?.id) || device != VoiceDevice.find()
            || input?.id != finalInput?.id {
            result = .unknown
            comparison = ""
            details = "设备或绑定已变化，请重新检查。"
        } else {
            let main = describe(.main, in: list, target: device?.id, system: input?.id)
            let helper = describe(.helper, in: list, target: device?.id, system: input?.id)
            details = "活动输入 · 主程序 \(main) · 助手 \(helper)"
            result = classify(list, target: device?.id, system: input?.id)
            comparison = device == nil ? "" : defaultMatch(list, system: input?.id)
        }
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        let summary = "本机快照 \(stamp) · 系统输入 \(kind(input, target: device?.id))"
        let scope = destination == nil ? "当前未绑定转送。" : "转送设备已绑定。"
        return [summary, readiness, details, scope + result.text + comparison,
                "快照不能证明识别成功或跟随默认输入。切换后请刷新。"].joined(separator: "\n")
    }
}
