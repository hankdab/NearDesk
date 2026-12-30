import AudioToolbox
import AVFAudio
import CoreAudio
import Foundation
import NearDeskKit

/// Use a process-local, output-only AUHAL bound to one specific device.
/// There is no system-default setter and no playback fallback.
final class VoiceOutput {
    private let device: VoiceDevice
    private let ring: VoiceRing
    private let rate: Double
    private let resampler: VoiceResampler
    private var unit: AudioUnit?
    private var lastDrains: UInt64 = 0
    private var lastProgress: TimeInterval?
    private var lastValidation: TimeInterval = 0

    var destination: AudioDeviceID { device.id }
    var sampleRate: Int { Int(rate) }
    var counters: VoiceRing.Counters { ring.counters }
    var underruns: UInt64 { ring.underruns }

    static func open(_ device: VoiceDevice) throws -> VoiceOutput {
        guard case .ready = device.readiness else { throw DeskError.closed }
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentInstanceNew(component, &instance) == noErr, let instance else { throw DeskError.codec }
        var owned = false
        defer { if !owned { AudioComponentInstanceDispose(instance) } }
        var disabled: UInt32 = 0, enabled: UInt32 = 1
        var id = device.id
        let word = UInt32(MemoryLayout<UInt32>.size)
        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: hardware))
        guard AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO,
                                   kAudioUnitScope_Input, 1, &disabled, word) == noErr,
              AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO,
                                   kAudioUnitScope_Output, 0, &enabled, word) == noErr,
              AudioUnitSetProperty(instance, kAudioOutputUnitProperty_CurrentDevice,
                                   kAudioUnitScope_Global, 0, &id, word) == noErr,
              AudioUnitGetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                   0, &hardware, &size) == noErr,
              hardware.mChannelsPerFrame == 2, [44_100.0, 48_000.0].contains(hardware.mSampleRate)
        else { throw DeskError.codec }
        let sink = try VoiceOutput(device: device, rate: hardware.mSampleRate)
        sink.unit = instance
        owned = true
        do {
            try sink.start(instance)
            return sink
        } catch {
            sink.stop()
            throw error
        }
    }

    private init(device: VoiceDevice, rate: Double) throws {
        self.device = device
        self.rate = rate
        self.resampler = try VoiceResampler(rate: rate)
        // Two 20 ms blocks absorb short arrival gaps. Re-prime only after
        // underflow. The 100 ms cap and stop-time wipe are unchanged.
        self.ring = VoiceRing(capacity: Int(rate / 10), prefill: Int(rate / 25))
    }

    private func start(_ instance: AudioUnit) throws {
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw DeskError.codec
        }
        var format = stereo.streamDescription.pointee
        var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, frames, io in
            guard let io else { return kAudio_ParamError }
            let list = UnsafeMutableAudioBufferListPointer(io)
            let bytes = Int(frames) * MemoryLayout<Float>.size
            guard list.count == 2, list[0].mNumberChannels == 1, list[1].mNumberChannels == 1,
                  Int(list[0].mDataByteSize) >= bytes, Int(list[1].mDataByteSize) >= bytes,
                  let left = list[0].mData, let right = list[1].mData else { return kAudio_ParamError }
            let ring = Unmanaged<VoiceRing>.fromOpaque(context).takeUnretainedValue()
            ring.render(left: left.assumingMemoryBound(to: Float.self),
                        right: right.assumingMemoryBound(to: Float.self), frames: Int(frames))
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(ring).toOpaque())
        guard AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                   &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr,
              AudioUnitSetProperty(instance, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                   &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
              AudioUnitInitialize(instance) == noErr, bound(instance), device.readiness == .ready(sampleRate),
              AudioOutputUnitStart(instance) == noErr, bound(instance) else { throw DeskError.codec }
    }

    private func bound(_ instance: AudioUnit) -> Bool {
        var actual = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: actual))
        return AudioUnitGetProperty(instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                    0, &actual, &size) == noErr && actual == device.id
    }

    func write(_ data: Data) -> Bool {
        guard let unit, data.count == VoicePCM.bytes, bound(unit), device.alive else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let drains = ring.drains
        if now - lastValidation > 0.5 {
            guard device.readiness == .ready(sampleRate) else { return false }
            lastValidation = now
        }
        if drains != lastDrains || lastProgress == nil {
            lastDrains = drains
            lastProgress = now
        } else if let lastProgress, now - lastProgress >= 0.5 {
            // The AU may still exist while the render callback is stalled.
            return false
        }
        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: hardware))
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                   0, &hardware, &size) == noErr, hardware.mSampleRate == rate else { return false }
        return resampler.convert(data) { samples, count in
            guard bound(unit) else { return false }
            ring.push(samples, count: count)
            return true
        }
    }

    func stop() {
        ring.close()
        resampler.clear()
        guard let unit else { return }
        self.unit = nil
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    deinit { stop() }
}
