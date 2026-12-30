import CoreAudio
import Foundation

/// A single explicit destination. Never open the default device, an aggregate
/// device or an unrelated remote-control application's audio driver.
struct VoiceDevice: Equatable {
    let id: AudioDeviceID
    static let uid = "BlackHole2ch_UID"

    /// File presence and HAL availability are independent. Do not load the
    /// bundle, assume it is trusted, change the driver or use it as a fallback.
    static func missingDeviceHint(driverFolderVisible: Bool) -> String {
        driverFolderVisible
            ? "标准路径可见 2ch 驱动目录，系统未返回合格设备。请先核对设备列表，勿重复安装。"
            : "标准路径未见 2ch 驱动目录，系统也未返回合格设备。"
    }

    static func preflight(_ device: VoiceDevice?) -> String {
        guard let device else {
            let path = "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver"
            var folder: ObjCBool = false
            let visible = FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
            return missingDeviceHint(driverFolderVisible: visible)
        }
        return device.readiness.message
    }

    static func find() -> VoiceDevice? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        var key = uid as CFString
        let result = withUnsafePointer(to: &key) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &id)
        }
        guard result == noErr, size == MemoryLayout<AudioDeviceID>.size, id != kAudioObjectUnknown else { return nil }
        let device = VoiceDevice(id: id)
        return device.matches ? device : nil
    }

    /// This is a read-only preflight; it is repeated at approval and during
    /// streaming. Reject an ambiguous route and never change system settings.
    enum Readiness: Equatable {
        case absent, format, unknown, conflict, ready(Int)

        var message: String {
            switch self {
            case .absent: return "未检测到符合条件的 BlackHole 2ch。"
            case .format: return "本实验仅接受 44.1 或 48 kHz 的 BlackHole 2ch。"
            case .unknown: return "无法确认设备或系统输出，已禁用转送。"
            case .conflict: return "系统音频或提示音正指向 BlackHole 2ch，已禁用转送以免混入其他声音。"
            case .ready(let rate): return "BlackHole 2ch · \(rate) Hz · 设备检查通过，实际收音待验。"
            }
        }
    }

    static func check(target: AudioDeviceID?, rate: Double?, output: AudioDeviceID?,
                      effects: AudioDeviceID?) -> Readiness {
        guard let target, target != kAudioObjectUnknown else { return .absent }
        guard let rate, let output, let effects, output != kAudioObjectUnknown,
              effects != kAudioObjectUnknown else { return .unknown }
        guard target != output, target != effects else { return .conflict }
        guard rate == 44_100 || rate == 48_000 else { return .format }
        return .ready(Int(rate))
    }

    var readiness: Readiness {
        guard matches else { return .absent }
        let system = AudioHardwareSystem.shared
        return Self.check(target: id, rate: try? AudioHardwareDevice(id: id).nominalSampleRate,
                          output: try? system.defaultOutputDevice?.id, effects: try? system.defaultSoundEffectsDevice?.id)
    }

    private func number(_ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return size == MemoryLayout<UInt32>.size ? value : nil
    }

    private func string(_ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private func stereo(_ scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size, size <= 4096 else { return false }
        let capacity = size
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, memory) == noErr,
              size >= MemoryLayout<AudioBufferList>.size, size <= capacity else { return false }
        let list = memory.assumingMemoryBound(to: AudioBufferList.self)
        let count = Int(list.pointee.mNumberBuffers)
        guard (1...2).contains(count), size >= MemoryLayout<AudioBufferList>.size + (count - 1) * MemoryLayout<AudioBuffer>.size
        else { return false }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) } == 2
    }

    var alive: Bool { number(kAudioDevicePropertyDeviceIsAlive) == 1 }

    var matches: Bool {
        alive && number(kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeVirtual
            && string(kAudioDevicePropertyDeviceUID) == Self.uid
            && string(kAudioObjectPropertyName) == "BlackHole 2ch"
            && stereo(kAudioObjectPropertyScopeInput) && stereo(kAudioObjectPropertyScopeOutput)
    }
}
