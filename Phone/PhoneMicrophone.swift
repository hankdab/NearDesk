import AVFAudio
import AudioToolbox
import Foundation
import NearDeskKit
import UIKit

/// One capture per explicit, accepted request. Never hold a queue across
/// reconnects or interruptions. The audio callback never accesses the peer.
final class PhoneMicrophone {
    private let audio = AVAudioSession.sharedInstance()
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var input: AudioQueueRef?
    private var observers: [NSObjectProtocol] = []
    private var active = false
    private let callbacks = DispatchQueue(label: "NearDesk.Microphone")
    private let slots = DispatchSemaphore(value: 2)
    var onFrame: (Data) -> Void = { _ in }
    var onFailure: () -> Void = {}

    private var internalMic: Bool {
        let inputs = audio.currentRoute.inputs
        return inputs.count == 1 && inputs[0].portType == .builtInMic
    }

    func start() throws {
        guard !active, previous == nil, AVAudioApplication.shared.recordPermission == .granted
        else { throw DeskError.closed }
        previous = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            guard internalMic else { throw DeskError.closed }
            var format = AudioStreamBasicDescription(
                mSampleRate: Float64(VoicePCM.rate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
                mBitsPerChannel: 16, mReserved: 0)
            var queue: AudioQueueRef?
            let framer = MicrophoneFramer()
            let result = AudioQueueNewInputWithDispatchQueue(&queue, &format, 0, callbacks) {
                [weak self, slots] queue, buffer, _, _, _ in
                let count = Int(buffer.pointee.mAudioDataByteSize)
                let valid = count <= VoicePCM.bytes && count.isMultiple(of: 2)
                    && count <= Int(buffer.pointee.mAudioDataBytesCapacity)
                let time = ProcessInfo.processInfo.systemUptime
                let frame = valid ? framer.push(buffer.pointee.mAudioData, count: count, now: time) : nil
                let ok = valid && AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr
                let room = ok && frame != nil && slots.wait(timeout: .now()) == .success
                guard !ok || room else { return }
                DispatchQueue.main.async { [weak self] in
                    defer { if room { slots.signal() } }
                    guard let self, self.active else { return }
                    guard ok, self.internalMic, AVAudioApplication.shared.recordPermission == .granted else {
                        self.onFailure()
                        return
                    }
                    if let frame, ProcessInfo.processInfo.systemUptime - time < 0.1 {
                        self.onFrame(frame)
                    }
                }
            }
            guard result == noErr, let queue else { throw DeskError.codec }
            input = queue
            var actual = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioQueueGetProperty(queue, kAudioQueueProperty_StreamDescription, &actual, &size) == noErr,
                  actual.mFormatID == format.mFormatID, actual.mSampleRate == format.mSampleRate,
                  actual.mChannelsPerFrame == 1, actual.mBitsPerChannel == 16, actual.mBytesPerFrame == 2,
                  actual.mFormatFlags & kLinearPCMFormatFlagIsSignedInteger != 0,
                  actual.mFormatFlags & (kLinearPCMFormatFlagIsBigEndian | kLinearPCMFormatFlagIsFloat) == 0
            else { throw DeskError.codec }
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                guard AudioQueueAllocateBuffer(queue, UInt32(VoicePCM.bytes), &buffer) == noErr,
                      let buffer, AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr else {
                    throw DeskError.codec
                }
            }

            let center = NotificationCenter.default
            let events = [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                          AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification,
                          UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification]
            observers = events.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let self, self.active else { return }
                    // Activation can deliver our own category-change notification late.
                    if note.name == AVAudioSession.routeChangeNotification,
                       let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                       raw == AVAudioSession.RouteChangeReason.categoryChange.rawValue,
                       self.audio.category == .record, self.internalMic { return }
                    self.onFailure()
                }
            }
            active = true
            guard internalMic, AudioQueueStart(queue, nil) == noErr else { throw DeskError.codec }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        active = false
        onFrame = { _ in }
        onFailure = {}
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let input {
            self.input = nil
            AudioQueueStop(input, true)
            AudioQueueDispose(input, true)
        }
        if let previous {
            self.previous = nil
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(previous.0, mode: previous.1, options: previous.2)
        }
    }

    deinit { stop() }
}
