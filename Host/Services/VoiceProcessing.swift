import AVFAudio
import Foundation
import os
#if !NEARDESK_OFFLINE_VOICE
import NearDeskKit
#endif

/// At most 100 ms of in-memory, already resampled mono PCM. The render
/// thread never waits, allocates a new buffer, or calls through to the UI.
final class VoiceRing {
    private struct State {
        var samples: [Float]
        var head = 0
        var count = 0
        var running = true
        var primed = false
        var underruns: UInt64 = 0
        var drains: UInt64 = 0
        var consumed: UInt64 = 0
        var dropped: UInt64 = 0
    }
    private let storage: OSAllocatedUnfairLock<State>

    private let prefill: Int

    init(capacity: Int, prefill: Int = 1) {
        precondition((1...capacity).contains(prefill))
        self.prefill = prefill
        storage = OSAllocatedUnfairLock(initialState: State(samples: Array(repeating: 0, count: capacity)))
    }

    func push(_ data: UnsafePointer<Float>, count: Int) {
        storage.withLockUnchecked { state in
            let capacity = state.samples.count
            guard state.running, count > 0, count <= capacity else { return }
            let excess = max(0, state.count + count - capacity)
            state.head = (state.head + excess) % capacity
            state.count -= excess
            state.dropped &+= UInt64(excess)
            let start = (state.head + state.count) % capacity
            let first = min(count, capacity - start)
            state.samples.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                (base + start).update(from: data, count: first)
                if count > first { base.update(from: data + first, count: count - first) }
            }
            state.count += count
        }
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        left.update(repeating: 0, count: frames)
        right.update(repeating: 0, count: frames)
        _ = storage.withLockIfAvailableUnchecked { state in
            guard state.running, frames > 0 else { return }
            if !state.primed {
                guard state.count >= prefill else { return }
                state.primed = true
            }
            let amount = min(state.count, frames)
            if amount < frames {
                state.primed = false
                state.underruns &+= 1
            }
            guard amount > 0 else { return }
            let capacity = state.samples.count
            let first = min(amount, capacity - state.head)
            state.samples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                left.update(from: base + state.head, count: first)
                if amount > first { (left + first).update(from: base, count: amount - first) }
            }
            right.update(from: left, count: amount)
            state.head = (state.head + amount) % capacity
            state.count -= amount
            state.drains &+= 1
            state.consumed &+= UInt64(amount)
        }
    }

    var drains: UInt64 { storage.withLock { $0.drains } }
    var underruns: UInt64 { storage.withLock { $0.underruns } }

    struct Counters: Equatable {
        let consumed: UInt64
        let dropped: UInt64
        let queued: Int
    }

    // Count per-channel sample frames taken from the ring, excluding
    // silence inserted on underflow. A render pull is not a device readback.
    var counters: Counters {
        storage.withLock { Counters(consumed: $0.consumed, dropped: $0.dropped, queued: $0.count) }
    }

    func close() {
        storage.withLock { state in
            state.running = false
            state.count = 0
            state.samples.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
    }
}

/// The live path and the offline tests share exactly this conversion. No
/// AudioUnit or device is touched here. Buffers are owned by one grant only.
final class VoiceResampler {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let converted: AVAudioPCMBuffer

    init(rate: Double) throws {
        guard rate == 44_100 || rate == 48_000 else { throw DeskError.codec }
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: Double(VoicePCM.rate), channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let converter = AVAudioConverter(from: mono, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(VoicePCM.samples)),
              let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 2048)
        else { throw DeskError.codec }
        self.converter = converter
        self.input = input
        self.converted = converted
        converter.primeMethod = .none
    }

    /// The consumer must copy samples before it returns. No pointer escapes.
    func convert(_ data: Data, consume: (UnsafePointer<Float>, Int) -> Bool) -> Bool {
        guard data.count == VoicePCM.bytes, let samples = input.floatChannelData?[0],
              let output = converted.floatChannelData?[0] else { return false }
        input.frameLength = AVAudioFrameCount(VoicePCM.samples)
        data.withUnsafeBytes { raw in
            for i in 0..<VoicePCM.samples {
                let value = raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                samples[i] = Float(Int16(littleEndian: value)) / 32768
            }
        }
        var supplied = false
        var failure: NSError?
        converted.frameLength = 0
        let status = converter.convert(to: converted, error: &failure) { [input] _, result in
            if supplied { result.pointee = .noDataNow; return nil }
            supplied = true
            result.pointee = .haveData
            return input
        }
        guard status == .haveData || status == .inputRanDry, failure == nil,
              converted.frameLength > 0, converted.frameLength <= converted.frameCapacity else { return false }
        return consume(output, Int(converted.frameLength))
    }

    func clear() {
        input.floatChannelData?[0].update(repeating: 0, count: Int(input.frameCapacity))
        converted.floatChannelData?[0].update(repeating: 0, count: Int(converted.frameCapacity))
        converter.reset()
    }
}
